defmodule GroupherServer.CMS.Articles.WorkingCopy.Deleter do
  @moduledoc """
  Deletes an eligible WorkingCopy and its own tag, asset, and CoverEdit rows in the caller transaction.

      locked Article / WorkingCopy -> dependent owner rows -> WorkingCopy delete -> typed result
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}

  alias CMS.Model.{
    Article,
    ArticleAssetRef,
    ArticlePublic,
    ArticleWorkingCopy,
    ArticleWorkingCopyBlog,
    ArticleWorkingCopyChangelog,
    ArticleWorkingCopyDoc,
    ArticleWorkingCopyPost,
    ArticleWorkingCopyTag,
    CoverEditWorkingCopy,
    DocsQueueArticle
  }

  @doc "Deletes a locked Article-owned WorkingCopy, returning `work_in_use` for an external FK."
  def delete_in_transaction(%Article{} = article, %ArticleWorkingCopy{} = work) do
    with true <- Repo.in_transaction?(),
         true <- work.article_id == article.id,
         {:ok, public} <- public_head(article.id),
         {:ok, :pass} <- protect_last_unpublished(article.id, public),
         {:ok, :pass} <- delete_asset_refs(work.id),
         {:ok, :pass} <- delete_tag_rows(work.id),
         {:ok, :pass} <- delete_typed_row(article.thread, work.id),
         {:ok, cover_id} <- delete_work_parent(work),
         {:ok, :pass} <- delete_cover(cover_id) do
      {:ok, :deleted}
    else
      false -> {:error, :snapshot_owner_mismatch}
      {:error, _reason} = error -> error
    end
  end

  def delete_in_transaction(_article, _work), do: {:error, :invalid_working_copy}

  @doc "在调用方持有文章和副本锁时批量删除 Doc 副本，每篇至多删除一份。"
  def delete_docs_batch_in_transaction([]), do: {:ok, :deleted}

  def delete_docs_batch_in_transaction(pairs) when is_list(pairs) do
    valid =
      Enum.all?(pairs, fn
        {%Article{id: id, thread: :doc}, %ArticleWorkingCopy{article_id: id}} -> true
        _ -> false
      end)

    if Repo.in_transaction?() and valid do
      articles = Enum.map(pairs, fn {article, _} -> article.id end)
      works = Enum.map(pairs, &elem(&1, 1))
      ids = Enum.map(works, & &1.id)
      covers = Enum.reject(Enum.map(works, & &1.cover_edit_working_copy_id), &is_nil/1)

      with true <- length(articles) == length(Enum.uniq(articles)),
           {:ok, :pass} <- protect_unpublished_batch(articles),
           {:ok, :pass} <-
             safe_delete_all(from(r in ArticleAssetRef, where: r.working_copy_id in ^ids)),
           {:ok, :pass} <-
             safe_delete_all(from(t in ArticleWorkingCopyTag, where: t.working_copy_id in ^ids)),
           {:ok, :pass} <-
             safe_delete_all(from(d in ArticleWorkingCopyDoc, where: d.working_copy_id in ^ids)),
           {:ok, :pass} <- delete_parents(ids),
           {:ok, :pass} <- delete_covers(covers) do
        {:ok, :deleted}
      else
        false -> {:error, :invalid_working_copy}
        {:error, _} = error -> error
      end
    else
      {:error, :snapshot_owner_mismatch}
    end
  end

  defp protect_unpublished_batch(ids) do
    published =
      Repo.all(from(p in ArticlePublic, where: p.article_id in ^ids, select: p.article_id))

    missing = ids -- published

    if missing != [] and
         Repo.exists?(
           from(w in ArticleWorkingCopy,
             where: w.article_id in ^missing,
             group_by: w.article_id,
             having: count(w.id) == 1
           )
         ) do
      {:error, :last_unpublished_work}
    else
      {:ok, :pass}
    end
  end

  defp delete_parents(ids) do
    case Repo.delete_all(from(w in ArticleWorkingCopy, where: w.id in ^ids)) do
      {count, _} when count == length(ids) -> {:ok, :pass}
      _ -> {:error, :working_copy_delete_failed}
    end
  rescue
    error in [Postgrex.Error, Ecto.ConstraintError] -> Repo.rollback(parent_delete_error(error))
  end

  defp delete_covers([]), do: {:ok, :pass}

  defp delete_covers(ids) do
    case Repo.delete_all(from(c in CoverEditWorkingCopy, where: c.id in ^ids)) do
      {count, _} when count == length(ids) -> {:ok, :pass}
      _ -> {:error, :cover_edit_delete_failed}
    end
  rescue
    _error in [Postgrex.Error, Ecto.ConstraintError] -> {:error, :cover_edit_delete_failed}
  end

  @doc "Deletes a Doc's last default copy only after its owning Trash aggregate has been dismantled."
  def delete_docs_aggregate_in_transaction(
        %Article{thread: :doc} = article,
        %ArticleWorkingCopy{} = work
      ) do
    with true <- Repo.in_transaction?(),
         true <-
           work.article_id == article.id and work.scope_type == :default and
             work.scope_id == article.id,
         false <- Repo.exists?(from(p in ArticlePublic, where: p.article_id == ^article.id)),
         false <- Repo.exists?(from(m in DocsQueueArticle, where: m.article_id == ^article.id)),
         1 <-
           Repo.aggregate(
             from(w in ArticleWorkingCopy, where: w.article_id == ^article.id),
             :count
           ),
         {:ok, :pass} <- delete_asset_refs(work.id),
         {:ok, :pass} <- delete_tag_rows(work.id),
         {:ok, :pass} <- delete_typed_row(:doc, work.id),
         {:ok, cover_id} <- delete_work_parent(work),
         {:ok, :pass} <- delete_cover(cover_id) do
      {:ok, :deleted}
    else
      {:error, _} = error -> error
      _ -> {:error, :work_in_use}
    end
  end

  def delete_docs_aggregate_in_transaction(_, _), do: {:error, :invalid_working_copy}

  defp public_head(article_id) do
    {:ok, Repo.get(ArticlePublic, article_id)}
  end

  defp protect_last_unpublished(_article_id, %ArticlePublic{}), do: {:ok, :pass}

  defp protect_last_unpublished(article_id, nil) do
    case Repo.aggregate(
           from(work in ArticleWorkingCopy, where: work.article_id == ^article_id),
           :count,
           :id
         ) do
      1 -> {:error, :last_unpublished_work}
      _ -> {:ok, :pass}
    end
  end

  defp delete_asset_refs(working_copy_id) do
    safe_delete_all(from(ref in ArticleAssetRef, where: ref.working_copy_id == ^working_copy_id))
  end

  defp delete_tag_rows(working_copy_id) do
    safe_delete_all(
      from(tag in ArticleWorkingCopyTag, where: tag.working_copy_id == ^working_copy_id)
    )
  end

  defp delete_typed_row(:post, id), do: delete_one(ArticleWorkingCopyPost, id)
  defp delete_typed_row(:blog, id), do: delete_one(ArticleWorkingCopyBlog, id)
  defp delete_typed_row(:changelog, id), do: delete_one(ArticleWorkingCopyChangelog, id)
  defp delete_typed_row(:doc, id), do: delete_one(ArticleWorkingCopyDoc, id)
  defp delete_typed_row(_thread, _id), do: {:ok, :pass}

  defp delete_one(model, id) do
    safe_delete_all(from(row in model, where: row.working_copy_id == ^id))
  end

  defp delete_work_parent(work) do
    cover_id = work.cover_edit_working_copy_id

    try do
      case Repo.delete(work) do
        {:ok, _deleted} -> {:ok, cover_id}
        {:error, _changeset} -> {:error, :working_copy_delete_failed}
      end
    rescue
      error in Postgrex.Error ->
        Repo.rollback(parent_delete_error(error))

      error in Ecto.ConstraintError ->
        Repo.rollback(parent_delete_error(error))
    end
  end

  defp delete_cover(nil), do: {:ok, :pass}

  defp delete_cover(id) do
    try do
      case Repo.delete(Repo.get!(CoverEditWorkingCopy, id)) do
        {:ok, _cover} -> {:ok, :pass}
        {:error, _changeset} -> {:error, :cover_edit_delete_failed}
      end
    rescue
      error in [Postgrex.Error, Ecto.ConstraintError] ->
        _ = error
        {:error, :cover_edit_delete_failed}
    end
  end

  defp safe_delete_all(query) do
    Repo.delete_all(query)
    {:ok, :pass}
  rescue
    error in [Postgrex.Error, Ecto.ConstraintError] ->
      _ = error
      {:error, :working_copy_children_delete_failed}
  end

  defp parent_delete_error(%Postgrex.Error{postgres: %{code: :foreign_key_violation}}) do
    :work_in_use
  end

  defp parent_delete_error(%Ecto.ConstraintError{type: :foreign_key}), do: :work_in_use
  defp parent_delete_error(_error), do: :working_copy_delete_failed
end
