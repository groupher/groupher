defmodule GroupherServer.CMS.SearchArtiments.RevisionSource do
  @moduledoc """
  已准入来源的最终快照，仅在命令持有来源锁时调用。

      操作身份 -> 当前选版及原范围 -> 版本证据
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias GroupherServer.Activity.Model.DocLog

  alias CMS.Model.{
    ArticleEvent,
    ArticleLifecycle,
    ArticlePublic,
    ArticlePublicBody,
    BindingInstance,
    Comment,
    CommentBody,
    CommentLifecycle
  }

  @max 9_223_372_036_854_775_807
  @threads [:post, :blog, :changelog, :doc]

  @doc "同一操作只能提交每个目标的一次最终状态。"
  def read(operation, changes) when is_list(changes) and length(changes) in 1..100 do
    with true <- Repo.in_transaction?(),
         {:ok, ^operation} <- Ecto.UUID.cast(operation),
         {:ok, targets} <- targets(changes),
         {:ok, sources} <- sources(targets, operation) do
      {:ok, sources}
    else
      false -> {:error, :transaction_required}
      :error -> {:error, :invalid_operation}
      error -> error
    end
  end

  def read(_, _), do: {:error, :invalid_batch}

  defp targets(changes) do
    Enum.reduce_while(changes, {:ok, %{}}, fn change, {:ok, acc} ->
      with {:ok, target} <- target(change),
           key = {target.target_type, target.target_ref},
           false <- Map.has_key?(acc, key) do
        {:cont, {:ok, Map.put(acc, key, target)}}
      else
        true -> {:halt, {:error, :duplicate_target}}
        error -> {:halt, error}
      end
    end)
  end

  defp target(%{target_type: type, article_id: id, thread: thread, action: action} = change)
       when thread in @threads and is_binary(id) and byte_size(id) == 36 do
    with {:ok, ^id} <- Ecto.UUID.cast(id),
         {:ok, ref} <- resource(type, action, change) do
      {:ok, %{article_id: id, thread: thread, target_type: type, target_ref: ref, action: action}}
    else
      _ -> {:error, :invalid_target}
    end
  end

  defp target(_), do: {:error, :invalid_target}

  defp resource(:article, action, %{article_id: id})
       when action in [:create, :publish, :edit, :review, :withdraw, :restore, :destroy] do
    {:ok, id}
  end

  defp resource(:binding, action, %{scope_ref: id})
       when id in 1..@max and action in [:open, :review, :withdraw, :restore, :close] do
    {:ok, Integer.to_string(id)}
  end

  defp resource(:comment, action, %{comment_id: id})
       when id in 1..@max and action in [:create, :edit, :review, :delete, :destroy] do
    {:ok, Integer.to_string(id)}
  end

  defp resource(_, _, _), do: {:error, :invalid_target}

  defp sources(targets, operation) do
    ids = Enum.group_by(Map.keys(targets), &elem(&1, 0), &elem(&1, 1))
    articles = articles(Map.get(ids, :article, []), targets, operation)
    bindings = bindings(Map.get(ids, :binding, []))
    comments = comments(Map.get(ids, :comment, []))
    facts = Map.merge(articles, bindings) |> Map.merge(comments)

    Enum.reduce_while(targets, {:ok, []}, fn {key, target}, {:ok, acc} ->
      case evidence(target, facts[key], operation) do
        {:ok, values} -> {:cont, {:ok, [Map.merge(target, values) | acc]}}
        error -> {:halt, error}
      end
    end)
  end

  defp articles([], _, _), do: %{}

  defp articles(ids, targets, operation) do
    {docs, ordinary} =
      Enum.split_with(ids, fn id -> Map.fetch!(targets, {:article, id}).thread == :doc end)

    events = article_events(ordinary, operation)
    doc_creations = doc_creations(docs, operation)
    doc_publications = doc_publications(docs, operation)

    Repo.all(
      from(l in ArticleLifecycle,
        left_join: p in ArticlePublic,
        on: p.article_id == l.article_id,
        left_join: b in ArticlePublicBody,
        on: b.article_id == l.article_id and b.snapshot_id == p.snapshot_id,
        where: l.article_id in ^ids,
        select: {l.article_id, l.thread, l.state, b.snapshot_id}
      )
    )
    |> Map.new(fn {id, thread, state, snapshot} ->
      {{:article, id},
       %{
         article_id: id,
         thread: thread,
         state: state,
         snapshot_id: snapshot,
         events: Map.get(events, id, []),
         doc_created: MapSet.member?(doc_creations, id),
         doc_publications: Map.get(doc_publications, id, [])
       }}
    end)
  end

  defp article_events([], _), do: %{}

  defp article_events(ids, operation) do
    Repo.all(
      from(e in ArticleEvent,
        where: e.article_id in ^ids and e.operation_ref == ^operation,
        select: {e.article_id, e.type, e.after_snapshot_id}
      )
    )
    |> Enum.group_by(&elem(&1, 0), fn {_, type, snapshot} -> {type, snapshot} end)
  end

  defp doc_creations([], _), do: MapSet.new()

  defp doc_creations(ids, operation) do
    Repo.all(
      from(i in BindingInstance,
        where:
          i.article_id in ^ids and i.open_operation_ref == ^operation and is_nil(i.closed_at),
        select: i.article_id
      )
    )
    |> MapSet.new()
  end

  defp doc_publications([], _), do: %{}

  defp doc_publications(ids, operation) do
    Repo.all(
      from(d in DocLog,
        where: d.article_id in ^ids and d.operation_ref == ^operation and d.action == :published,
        select: {d.article_id, d.metadata["snapshot_id"]}
      )
    )
    |> Enum.group_by(&elem(&1, 0), &{:publish, elem(&1, 1)})
  end

  defp bindings([]), do: %{}

  defp bindings(ids) do
    ids = Enum.map(ids, &String.to_integer/1)

    Repo.all(from(i in BindingInstance, where: i.id in ^ids))
    |> Map.new(fn row -> {{:binding, Integer.to_string(row.id)}, row} end)
  end

  defp comments([]), do: %{}

  defp comments(ids) do
    ids = Enum.map(ids, &String.to_integer/1)

    Repo.all(
      from(c in Comment,
        join: l in CommentLifecycle,
        on: l.comment_id == c.id,
        left_join: b in CommentBody,
        on: b.comment_id == c.id,
        where: c.id in ^ids,
        select: {c.id, c.article_id, c.thread, l.state, b.version, b.body_hash}
      )
    )
    |> Map.new(fn {id, article, thread, state, version, hash} ->
      {{:comment, Integer.to_string(id)},
       %{
         article_id: article,
         thread: thread,
         state: state,
         body_version: version,
         body_hash: hash
       }}
    end)
  end

  defp evidence(
         %{target_type: :article, article_id: id, thread: thread, action: action},
         %{article_id: id, thread: thread, state: state, snapshot_id: snapshot, events: events} =
           source,
         _
       ) do
    cond do
      thread == :doc and action == :create and
          (not source.doc_created or state != :draft) ->
        {:error, :missing_creation}

      thread == :doc and action == :publish and
          source.doc_publications != [{:publish, snapshot}] ->
        {:error, :snapshot_mismatch}

      thread != :doc and action == :create and not Enum.any?(events, &(elem(&1, 0) == :create)) ->
        {:error, :missing_creation}

      thread != :doc and action in [:create, :publish] and state in [:published, :archived] and
          {:publish, snapshot} not in events ->
        {:error, :snapshot_mismatch}

      state == :destroy and action == :destroy ->
        {:ok, %{state: :deleted}}

      state == :draft and action == :restore ->
        {:ok, %{state: :withdrawn}}

      state in [:draft, :deleted] and action in [:withdraw, :create, :review] ->
        {:ok, %{state: :withdrawn}}

      state in [:published, :archived] and is_binary(snapshot) and
          action in [:publish, :edit, :create, :restore, :review] ->
        {:ok, %{state: :live, snapshot_id: snapshot}}

      true ->
        {:error, :invalid_source}
    end
  end

  defp evidence(
         %{target_type: :binding, article_id: id, action: action},
         %BindingInstance{article_id: id} = row,
         operation
       ) do
    identity = %{
      scope_ref: row.id,
      community_ref: row.community_ref,
      community_id: row.community_id,
      physical_binding_id: row.physical_binding_id
    }

    cond do
      action == :close and row.close_operation_ref == operation and not is_nil(row.closed_at) ->
        {:ok, Map.merge(identity, %{state: :deleted, close_reason: row.close_reason})}

      is_nil(row.closed_at) and action == :open and operation == row.open_operation_ref ->
        {:ok, Map.put(identity, :state, :live)}

      is_nil(row.closed_at) and action in [:withdraw, :restore, :review] ->
        {:ok, Map.put(identity, :state, if(action == :withdraw, do: :withdrawn, else: :live))}

      true ->
        {:error, :invalid_binding_source}
    end
  end

  defp evidence(
         %{target_type: :comment, article_id: id, thread: thread, action: action},
         %{article_id: id, thread: thread, state: state, body_version: version, body_hash: hash},
         _
       ) do
    cond do
      state == :destroy and action == :destroy ->
        {:ok, %{state: :deleted}}

      state in [:deleted, :destroy] and action == :delete ->
        {:ok, %{state: :deleted}}

      state == :visible and version in 1..@max and is_binary(hash) and
          action in [:create, :edit, :review] ->
        {:ok, %{state: :live, body_version: version, body_hash: hash}}

      true ->
        {:error, :invalid_source}
    end
  end

  defp evidence(_, _, _), do: {:error, :missing_source}
end
