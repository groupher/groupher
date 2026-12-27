defmodule GroupherServer.CMS.SearchArtiments.RevisionHistory do
  @moduledoc """
  按原逻辑实例读取完整键的当前修订或终局。仅供已授权来源事务使用。

      已证键 -> 文章与实例 -> 关闭边界内的资源修订
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Search}
  alias CMS.Model.{BindingInstance, SearchRevisionHead, SearchRevisionStep}

  @max 9_223_372_036_854_775_807
  @threads [:post, :blog, :doc, :changelog]

  @doc "历史读取不使用当前物理行，按输入顺序返回不可复活的原范围凭据。"
  def history_in_transaction(keys), do: read(keys, :closed)

  @doc "按关闭边界分批枚举已授权原实例的文章和评论键。"
  def scan_closed_in_transaction(
        %{scope_ref: ref, limit: size, after: cursor},
        %Search.Ctx{
          entry: :index,
          purpose: :index,
          actor: nil,
          communities: communities,
          index_scopes: authorized
        }
      )
      when ref in 1..@max and size in 1..100 and is_list(communities) and is_map(authorized) do
    with true <- Repo.in_transaction?(),
         {:ok, expected} <- Map.fetch(authorized, ref),
         {:ok, scopes} <- load_scopes([ref], :closed),
         scope = Map.fetch!(scopes, ref),
         true <- scope.community_ref in communities,
         true <-
           expected ==
             Map.take(scope, [:physical_binding_id, :community_ref, :article_id, :thread]),
         {:ok, first, after_id} <- scan_position(scope, cursor) do
      remaining = size - length(first)
      comments = scan_comments(scope, after_id, remaining)
      {:ok, first ++ comments}
    else
      false -> {:error, :invalid_scope}
      :error -> {:error, :invalid_scope}
      error -> error
    end
  end

  def scan_closed_in_transaction(_, _), do: {:error, :invalid_scope}

  defp scan_position(scope, nil) do
    {:ok, [{:article, scope.thread, scope.article_id, scope.scope_ref}], 0}
  end

  defp scan_position(scope, {:article, thread, id, ref})
       when scope.thread == thread and scope.article_id == id and scope.scope_ref == ref do
    {:ok, [], 0}
  end

  defp scan_position(scope, {:comment, thread, id, ref} = key)
       when scope.thread == thread and scope.scope_ref == ref do
    if valid?(key), do: {:ok, [], String.to_integer(id)}, else: {:error, :invalid_key}
  end

  defp scan_position(_, _), do: {:error, :invalid_key}

  defp scan_comments(_, _, 0), do: []

  defp scan_comments(scope, after_id, size) do
    comment_id =
      dynamic(
        [s],
        fragment("CASE WHEN ? = 'comment' THEN ?::bigint END", s.target_type, s.target_ref)
      )

    ids =
      Repo.all(
        from(s in SearchRevisionStep,
          where:
            s.target_type == :comment and s.article_id == ^scope.article_id and
              s.thread == ^scope.thread and s.scope_epoch < ^scope.closed_epoch,
          where: ^dynamic(^comment_id > ^after_id),
          select: ^comment_id,
          distinct: true,
          order_by: ^[asc: comment_id],
          limit: ^size
        )
      )

    Enum.map(ids, &{:comment, scope.thread, Integer.to_string(&1), scope.scope_ref})
  end

  @doc "当前读取禁止用已关闭范围确认在途工作。"
  def current_in_transaction(keys), do: read(keys, :active)

  @doc "持有来源锁时比较整个批次的三维修订与原实例，拒绝任何过期确认。"
  def confirm_current_in_transaction(keys, expected) do
    case current_in_transaction(keys) do
      {:ok, ^expected} -> {:ok, expected}
      {:ok, _} -> {:error, :stale_revision}
      error -> error
    end
  end

  @doc false
  def validate(keys) when is_list(keys) and length(keys) in 1..100 do
    with true <- Repo.in_transaction?(),
         true <- Enum.all?(keys, &valid?/1),
         true <- length(Enum.uniq(keys)) == length(keys) do
      {:ok, Enum.map(keys, &elem(&1, 3)) |> Enum.uniq()}
    else
      false -> {:error, :invalid_batch}
    end
  end

  def validate(_), do: {:error, :invalid_batch}

  defp read(keys, mode) do
    with {:ok, refs} <- validate(keys),
         {:ok, scopes} <- load_scopes(refs, mode),
         {:ok, revisions} <- resources(keys, scopes, mode) do
      results = Enum.map(keys, fn key -> evidence(key, scopes, revisions, mode) end)

      if Enum.all?(results, &is_map/1) do
        {:ok, results}
      else
        {:error, :missing_history}
      end
    end
  end

  defp valid?({:article, thread, id, scope})
       when thread in @threads and scope in 1..@max and is_binary(id) and byte_size(id) == 36 do
    Ecto.UUID.cast(id) == {:ok, id}
  end

  defp valid?({:comment, thread, value, scope})
       when thread in @threads and scope in 1..@max and is_binary(value) and
              byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..@max -> Integer.to_string(id) == value
      _ -> false
    end
  end

  defp valid?(_), do: false

  defp load_scopes(refs, mode) do
    scopes =
      from(h in SearchRevisionHead,
        join: i in BindingInstance,
        on:
          i.id == h.scope_ref and i.article_id == h.article_id and
            i.community_id == h.community_id and
            i.community_ref == h.community_ref and i.physical_binding_id == h.physical_binding_id,
        where: h.target_type == :binding and h.scope_ref in ^refs,
        order_by: h.scope_ref,
        select: h
      )

    query =
      case mode do
        :closed ->
          from([h, i] in scopes,
            join: s in SearchRevisionStep,
            on:
              s.target_type == h.target_type and s.target_ref == h.target_ref and
                s.revision == h.revision and s.operation_ref == h.close_operation_ref and
                s.article_id == h.article_id and s.thread == h.thread and
                s.scope_epoch == h.closed_epoch and
                s.closed_article_revision == h.closed_article_revision and
                s.close_reason == h.close_reason and s.action == :close and s.state == :deleted,
            where:
              h.state == :deleted and not is_nil(i.closed_at) and
                h.close_operation_ref == i.close_operation_ref and
                h.close_reason == i.close_reason
          )

        :active ->
          from([h, i] in scopes, where: h.state != :deleted and is_nil(i.closed_at))
      end

    rows = Repo.all(query)

    if length(rows) == length(refs) do
      {:ok, Map.new(rows, &{&1.scope_ref, &1})}
    else
      {:error, :scope_mismatch}
    end
  end

  defp resources(keys, _scopes, :closed) do
    pairs = for {:comment, _, id, ref} <- keys, do: {id, ref}

    condition =
      Enum.reduce(pairs, dynamic(false), fn {id, ref}, prev ->
        dynamic([s, h], ^prev or (s.target_ref == ^id and h.scope_ref == ^ref))
      end)

    rows =
      Repo.all(
        from(s in SearchRevisionStep,
          join: h in SearchRevisionHead,
          on: h.article_id == s.article_id and h.thread == s.thread,
          where: s.target_type == :comment and s.scope_epoch < h.closed_epoch,
          where: ^condition,
          group_by: [s.target_ref, h.scope_ref],
          select: {{s.target_ref, h.scope_ref}, max(s.revision)}
        )
      )

    {:ok, Map.new(rows)}
  end

  defp resources(keys, scopes, :active) do
    articles = scopes |> Map.values() |> Enum.map(& &1.article_id) |> Enum.uniq()
    comments = for {:comment, _, id, _} <- keys, do: id

    parents =
      Repo.all(
        from(h in SearchRevisionHead,
          where: h.target_type == :article and h.article_id in ^articles and h.state != :deleted,
          order_by: h.article_id,
          lock: "FOR SHARE"
        )
      )

    refs = Map.keys(scopes)

    Repo.all(
      from(h in SearchRevisionHead,
        where: h.target_type == :binding and h.scope_ref in ^refs,
        order_by: h.target_ref,
        lock: "FOR SHARE",
        select: h.scope_ref
      )
    )

    with {:ok, ^scopes} <- load_scopes(refs, :active) do
      children =
        Repo.all(
          from(h in SearchRevisionHead,
            where:
              h.target_type == :comment and h.target_ref in ^comments and
                h.article_id in ^articles,
            order_by: h.target_ref,
            lock: "FOR SHARE"
          )
        )

      {:ok, Map.new(parents ++ children, &{{&1.target_type, &1.target_ref}, &1})}
    else
      _ -> {:error, :scope_mismatch}
    end
  end

  defp evidence({type, thread, resource, ref}, scopes, revisions, mode) do
    scope = Map.fetch!(scopes, ref)

    with true <- scope.thread == thread,
         true <- type == :comment or resource == scope.article_id,
         {:ok, article_revision, resource_revision} <-
           versions(mode, type, resource, scope, revisions) do
      %{
        type: type,
        thread: thread,
        resource_ref: resource,
        scope_ref: ref,
        article_id: scope.article_id,
        community_ref: scope.community_ref,
        article_revision: article_revision,
        binding_revision: scope.revision,
        resource_revision: resource_revision,
        close_operation_ref: scope.close_operation_ref,
        close_reason: scope.close_reason
      }
    else
      _ -> nil
    end
  end

  defp versions(:closed, :article, _, scope, _) do
    {:ok, scope.closed_article_revision, scope.closed_article_revision}
  end

  defp versions(:closed, :comment, ref, scope, revisions) do
    case Map.get(revisions, {ref, scope.scope_ref}) do
      nil -> {:error, :missing_history}
      revision -> {:ok, scope.closed_article_revision, revision}
    end
  end

  defp versions(:active, type, ref, scope, revisions) do
    with %{revision: parent} <- revisions[{:article, scope.article_id}],
         %{article_id: id, thread: thread, revision: resource} <- revisions[{type, ref}],
         true <- id == scope.article_id and thread == scope.thread do
      {:ok, parent, resource}
    else
      _ -> {:error, :missing_history}
    end
  end
end
