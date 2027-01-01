defmodule GroupherServer.CMS.DocTree.Publish.Lifecycle do
  @moduledoc """
  Applies Doc lifecycle transitions within an admitted Queue Release transaction.

    The caller holds the site lock and sorted Article locks and must roll back on error.

      QueueRelease -> Lifecycle -> Doc lifecycle transitions
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Article, ArticleBinding, ArticleLifecycle, Community}

  @doc "Locks and validates the lifecycle of every affected Doc in Article order."
  def lock(
        %Community{id: community_id, docs_collection_id: collection_id},
        published_ids,
        deleted_ids
      )
      when is_binary(collection_id) do
    ids = Enum.sort(Enum.uniq(published_ids ++ deleted_ids))

    rows =
      Repo.all(
        from(l in ArticleLifecycle,
          join: b in ArticleBinding,
          on: b.article_id == l.article_id and b.community_id == ^community_id,
          where: l.thread == :doc and l.article_id in ^ids,
          order_by: l.article_id,
          lock: "FOR UPDATE"
        )
      )

    by_article = Map.new(rows, &{&1.article_id, &1})

    cond do
      not MapSet.disjoint?(MapSet.new(published_ids), MapSet.new(deleted_ids)) ->
        {:error, :doc_lifecycle_conflicting_changes}

      length(rows) != length(ids) ->
        {:error, :invalid_doc_lifecycle}

      Enum.any?(published_ids, &(by_article[&1].state not in [:draft, :published])) ->
        {:error, :doc_lifecycle_not_publishable}

      Enum.any?(deleted_ids, &(by_article[&1].state != :published)) ->
        {:error, :doc_lifecycle_not_public}

      true ->
        {:ok, by_article}
    end
  end

  def lock(_, _, _), do: {:error, :invalid_docs_collection}

  @doc "在发布事务内复用受影响文章、绑定和生命周期，对全部受影响页面逐项鉴权。"
  def authorize_publish(community, actor, affected, lifecycles) do
    locked = Map.put(affected, :lifecycles, lifecycles)

    CMS.Gate.Access.Check.authorize_docs_in_transaction(
      actor,
      :publish,
      community,
      affected.article_ids,
      locked
    )
  end

  @doc "只推进实际选版的草稿，公开版本沿用原状态，数据库负责首次发布时间。"
  def batch_publish(lifecycles, ids, now) when is_map(lifecycles) and is_list(ids) do
    ids = Enum.sort(Enum.uniq(ids))
    states = Map.take(lifecycles, ids)

    with true <- Repo.in_transaction?(),
         true <- Enum.all?(ids, &publishable?(&1, states[&1])),
         drafts = Enum.filter(ids, &(states[&1].state == :draft)),
         {:ok, published} <- publish_drafts(drafts, states, now) do
      {:ok, Map.merge(states, published)}
    else
      false -> {:error, :doc_lifecycle_public_mismatch}
      {:error, _} = error -> error
    end
  end

  defp publishable?(id, %ArticleLifecycle{article_id: id, thread: :doc, state: :draft}), do: true

  defp publishable?(id, %ArticleLifecycle{article_id: id, thread: :doc, state: :published} = row) do
    not is_nil(row.first_published_at)
  end

  defp publishable?(_, _), do: false

  defp publish_drafts([], _, _), do: {:ok, %{}}

  defp publish_drafts(ids, states, now) do
    expected = Enum.map(ids, &%{article_id: &1, version: states[&1].version})

    query =
      from(l in ArticleLifecycle,
        join: version in values(expected, %{article_id: Ecto.UUID, version: :integer}),
        on: version.article_id == l.article_id and version.version == l.version,
        join: article in Article,
        on: article.id == l.article_id and article.thread == :doc,
        where: l.thread == :doc and l.state == :draft,
        update: [set: [state: :published, changed_at: ^now, updated_at: ^now], inc: [version: 1]],
        select: l
      )

    case Repo.update_all(query, []) do
      {count, rows} when count == length(ids) -> {:ok, Map.new(rows, &{&1.article_id, &1})}
      _ -> {:error, :doc_lifecycle_public_mismatch}
    end
  end

  @doc "Moves a first publication from draft to published and checks subsequent publications."
  def published(%ArticleLifecycle{state: :draft} = lifecycle, _first_publish?, _now) do
    CMS.Articles.Lifecycle.transition(lifecycle, :published)
  end

  def published(%ArticleLifecycle{state: :published} = lifecycle, false, _now) do
    {:ok, lifecycle}
  end

  def published(_, _, _), do: {:error, :doc_lifecycle_public_mismatch}

  @doc "Moves an existing public Doc to deleted when its removal is released."
  def deleted(%ArticleLifecycle{state: :published} = lifecycle, _now) do
    CMS.Articles.Lifecycle.transition(lifecycle, :deleted)
  end

  def deleted(_, _), do: {:error, :doc_lifecycle_not_public}
end
