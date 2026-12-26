defmodule GroupherServer.CMS.Review.Target do
  @moduledoc """
  Locks the CMS target and its Lifecycle before a review result or report is applied.

      CMS target key
        -> Community admission -> parent Article lock
        -> resource Lifecycle lock
        -> CMS review request or report write
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.{MutationLock, PostPublicationJoint}
  alias CMS.Review.SnapshotVersion

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    ArticleSnapshot,
    Comment,
    CommentBody,
    CommentLifecycle
  }

  @doc """
  Loads and locks one canonical review target in the caller-owned transaction.

  ## Examples

      CMS.Review.target_for_update("comment:42", "community:7")
      #=> {:ok, %{type: :comment, target: comment, lifecycle: lifecycle}} | {:error, reason}
  """
  @spec target_for_update(String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def target_for_update(target_key, scope_key), do: target_for_update(target_key, scope_key, nil)

  @doc "为可能解除审核阻断的命令取得目标和隔离首发锁计划。"
  def target_for_review_transition(target_key, scope_key) do
    case parse_target(target_key) do
      {:ok, {:article, article_id}} ->
        with true <- Repo.in_transaction?(),
             {:ok, entries} <- scope_entries(scope_key),
             {:ok, publication} <- PostPublicationJoint.prepare_review(article_id, entries),
             {:ok, context} <- target_for_update(target_key, scope_key) do
          {:ok, Map.put(context, :publication, publication)}
        else
          false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
          {:error, _} = error -> error
        end

      _ ->
        target_for_update(target_key, scope_key)
    end
  end

  defp target_for_update(target_key, scope_key, report)
       when is_binary(target_key) and is_binary(scope_key) do
    with true <- Repo.in_transaction?(),
         {:ok, target} <- parse_target(target_key),
         {:ok, locked} <- lock_target(target, scope_key, report) do
      {:ok, locked}
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp target_for_update(_target_key, _scope_key, _report) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  @doc "Checks the reported public version and returns the target locked in this transaction."
  def validate_report_target_in_transaction(
        %{
          owner: :cms,
          target_type: type,
          target_id: id,
          community_id: community_id,
          observed_version: version
        } = report
      )
      when type in [:article, :comment] and is_binary(id) and is_integer(version) and
             version > 0 do
    scope_key = if is_nil(community_id), do: "platform", else: "community:#{community_id}"

    with {:ok, context} <- target_for_update("#{type}:#{id}", scope_key, report),
         true <- current_public_version(context) == version do
      {:ok, Map.put(context, :reported_target_id, id)}
    else
      false -> {:error, CMS.ErrorCat.review_content_changed()}
      {:error, _reason} = error -> error
    end
  end

  def validate_report_target_in_transaction(_target) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp current_public_version(%{
         type: :article,
         target: article,
         lifecycle: %{state: state}
       })
       when state in [:published, :archived] do
    case Repo.get(ArticlePublic, article.id) do
      %ArticlePublic{snapshot_id: snapshot_id} ->
        case Repo.get(ArticleSnapshot, snapshot_id) do
          %ArticleSnapshot{} -> SnapshotVersion.from_id(snapshot_id)
          nil -> nil
        end

      nil ->
        nil
    end
  end

  defp current_public_version(%{
         type: :comment,
         body_version: version,
         lifecycle: %{state: :visible}
       }) do
    version
  end

  defp current_public_version(_context), do: nil

  defp parse_target("article:" <> id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, {:article, id}}
      :error -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp parse_target("comment:" <> id) do
    case Integer.parse(id) do
      {id, ""} when id > 0 -> {:ok, {:comment, id}}
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp parse_target(_target_key), do: {:error, CMS.ErrorCat.invalid_review_block()}

  defp lock_target({:article, article_id}, scope_key, _report) do
    with {:ok, entries} <- scope_entries(scope_key),
         {:ok, :pass} <- admit_article(article_id, entries),
         {:ok, article} <- load_article(article_id),
         {:ok, :pass} <- lock_article_scope(article, scope_key),
         %ArticleLifecycle{} = lifecycle <- lock_article_lifecycle(article_id) do
      {:ok,
       %{
         type: :article,
         target: article,
         lifecycle: lifecycle,
         target_key: "article:#{article.id}",
         scope_key: scope_key
       }}
    else
      nil -> {:error, CMS.ErrorCat.lifecycle_not_found()}
      {:error, _reason} = error -> error
    end
  end

  defp lock_target({:comment, comment_id}, scope_key, report) do
    with {:ok, entries} <- scope_entries(scope_key),
         parent_id when is_binary(parent_id) <- comment_parent_id(comment_id, report),
         {:ok, :pass} <- admit_article(parent_id, entries),
         {:ok, :pass} <- MutationLock.lock_comment(comment_id, :exclusive),
         {%Article{} = article, %Comment{} = comment, %CommentLifecycle{} = lifecycle,
          body_version} <-
           lock_comment_target(comment_id, parent_id, report),
         {:ok, :pass} <- lock_comment_scope(comment, scope_key) do
      {:ok,
       %{
         type: :comment,
         target: comment,
         parent: article,
         lifecycle: lifecycle,
         body_version: body_version,
         target_key: "comment:#{comment.id}",
         scope_key: scope_key
       }}
    else
      nil -> {:error, CMS.ErrorCat.lifecycle_not_found()}
      {:error, _reason} = error -> error
    end
  end

  defp comment_parent_id(_comment_id, %{parent_article_id: id}) when is_binary(id), do: id

  defp comment_parent_id(comment_id, _report) do
    Repo.one(
      from(comment in Comment, where: comment.id == ^comment_id, select: comment.article_id)
    )
  end

  defp scope_entries("platform"), do: {:ok, []}

  defp scope_entries("community:" <> value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 -> {:ok, [id]}
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp scope_entries(_scope), do: {:error, CMS.ErrorCat.invalid_review_block()}

  defp admit_article(id, entries) do
    case MutationLock.lock_review_admission(id, entries) do
      {:error, :community_admission_missing} -> {:error, CMS.ErrorCat.invalid_review_block()}
      result -> result
    end
  end

  defp load_article(id) do
    case Repo.get(Article, id) do
      %Article{} = article -> {:ok, article}
      nil -> {:error, CMS.ErrorCat.lifecycle_not_found()}
    end
  end

  defp lock_article_lifecycle(article_id) do
    Repo.one(
      from(lifecycle in ArticleLifecycle,
        where: lifecycle.article_id == ^article_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_comment_target(comment_id, parent_id, report) do
    query =
      from(comment in Comment,
        join: parent in Article,
        on: parent.id == comment.article_id,
        join: lifecycle in CommentLifecycle,
        on: lifecycle.comment_id == comment.id,
        where: comment.id == ^comment_id and parent.id == ^parent_id,
        lock: fragment("FOR UPDATE OF ?, ?", comment, lifecycle)
      )

    query
    |> select_comment_target(report)
    |> Repo.one()
  end

  defp select_comment_target(query, nil) do
    from([comment, parent, lifecycle] in query, select: {parent, comment, lifecycle, nil})
  end

  defp select_comment_target(query, _report) do
    from([comment, parent, lifecycle] in query,
      left_join: body in CommentBody,
      on: body.comment_id == comment.id,
      select: {parent, comment, lifecycle, body.version}
    )
  end

  defp lock_article_scope(_article, "platform"), do: {:ok, :pass}

  defp lock_article_scope(%Article{id: article_id}, "community:" <> community_id) do
    with {community_id, ""} <- Integer.parse(community_id),
         %ArticleBinding{} <-
           Repo.one(
             from(binding in ArticleBinding,
               where: binding.article_id == ^article_id and binding.community_id == ^community_id,
               lock: "FOR UPDATE"
             )
           ) do
      {:ok, :pass}
    else
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp lock_article_scope(_article, _scope_key) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp lock_comment_scope(_comment, "platform"), do: {:ok, :pass}

  defp lock_comment_scope(
         %Comment{article_id: article_id, thread: :doc},
         "community:" <> value
       ) do
    with {community_id, ""} when community_id > 0 <- Integer.parse(value),
         true <-
           Repo.exists?(
             from(binding in ArticleBinding,
               where: binding.article_id == ^article_id and binding.community_id == ^community_id
             )
           ) do
      {:ok, :pass}
    else
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  defp lock_comment_scope(_comment, _scope_key), do: {:error, CMS.ErrorCat.invalid_review_block()}
end
