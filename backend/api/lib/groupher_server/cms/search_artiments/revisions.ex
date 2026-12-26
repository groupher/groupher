defmodule GroupherServer.CMS.SearchArtiments.Revisions do
  @moduledoc """
  在来源事务内推进文章、绑定和评论的独立修订。

      当前来源 -> 稳定锁序 -> 不可变操作 -> 版本头
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{SearchRevisionHead, SearchRevisionStep}
  alias CMS.SearchArtiments.RevisionSource

  @max 9_223_372_036_854_775_807
  @identity [:target_type, :target_ref, :article_id, :thread]
  @binding [:scope_ref, :community_ref, :community_id, :physical_binding_id]
  @evidence @identity ++
              [
                :action,
                :state,
                :scope_ref,
                :close_reason,
                :snapshot_id,
                :body_version,
                :body_hash
              ]
  @updates [
    :revision,
    :last_operation_ref,
    :state,
    :scope_epoch,
    :closed_epoch,
    :close_reason,
    :closed_article_revision,
    :close_operation_ref,
    :updated_at
  ]

  @doc "同一命令在最终状态下登记，调用方负责外层事务回滚。"
  def record_in_transaction(operation, changes) do
    with {:ok, facts} <- RevisionSource.read(operation, changes),
         {:ok, heads} <- lock_heads(facts),
         {:ok, previous} <- recorded(operation, facts),
         {:ok, rows, steps, result} <- apply_facts(facts, heads, previous, operation),
         {:ok, _} <- persist(rows, steps) do
      {:ok, result}
    end
  end

  defp lock_heads(facts) do
    articles = Enum.map(facts, & &1.article_id) |> Enum.uniq()
    exclusive? = Enum.any?(facts, &(&1.target_type == :article or &1.action in [:open, :close]))

    parents =
      from(h in SearchRevisionHead,
        where: h.target_type == :article and h.article_id in ^articles,
        order_by: h.article_id
      )

    parents =
      if exclusive? do
        from(h in parents, lock: "FOR UPDATE")
      else
        from(h in parents, lock: "FOR SHARE")
      end

    rows = Repo.all(parents)

    children = Enum.reject(facts, &(&1.target_type == :article))

    condition =
      Enum.reduce(children, dynamic(false), fn fact, previous ->
        dynamic(
          [h],
          ^previous or (h.target_type == ^fact.target_type and h.target_ref == ^fact.target_ref)
        )
      end)

    locked =
      Repo.all(
        from(h in SearchRevisionHead,
          where: ^condition,
          order_by: [h.target_type, h.target_ref],
          lock: "FOR UPDATE"
        )
      )

    {:ok, Map.new(rows ++ locked, &{key(&1), &1})}
  end

  defp recorded(operation, facts) do
    ids = Enum.map(facts, & &1.article_id) |> Enum.uniq()

    rows =
      Repo.all(
        from(s in SearchRevisionStep,
          where: s.operation_ref == ^operation and s.article_id in ^ids
        )
      )

    {:ok, Map.new(rows, &{key(&1), &1})}
  end

  defp key(row), do: {row.target_type, row.target_ref}

  defp apply_facts(facts, heads, previous, operation) do
    now = DateTime.utc_now(:second)
    ordered = Enum.sort_by(facts, &{&1.article_id, &1.target_type, &1.target_ref})
    initial = %{heads: heads, changes: %{}, steps: [], result: %{}}

    Enum.reduce_while(ordered, {:ok, initial}, fn fact, {:ok, acc} ->
      case advance(fact, acc, previous[key(fact)], operation, now) do
        {:ok, next} -> {:cont, {:ok, next}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Map.values(acc.changes), Enum.reverse(acc.steps), acc.result}
      error -> error
    end
  end

  defp advance(fact, acc, %SearchRevisionStep{} = previous, _, _) do
    if Map.take(previous, @evidence) == fill(fact, @evidence) do
      {:ok, %{acc | result: Map.put(acc.result, key(fact), previous.revision)}}
    else
      {:error, :operation_conflict}
    end
  end

  defp advance(fact, acc, nil, operation, now) do
    current = acc.heads[key(fact)]
    parent = acc.heads[{:article, fact.article_id}]

    with {:ok, revision} <- next_revision(fact, current),
         {:ok, epoch, acc} <- epoch(fact, parent, acc, now) do
      row = head(fact, current, parent, revision, epoch, operation, now)

      step =
        Map.merge(fill(fact, @evidence), %{
          revision: revision,
          operation_ref: operation,
          scope_epoch: epoch,
          occurred_at: now,
          closed_article_revision: row.closed_article_revision,
          inserted_at: now,
          updated_at: now
        })

      acc = save(acc, row)
      {:ok, %{acc | steps: [step | acc.steps], result: Map.put(acc.result, key(fact), revision)}}
    end
  end

  defp next_revision(%{action: action}, nil) when action in [:create, :open], do: {:ok, 1}
  defp next_revision(_, nil), do: {:error, :missing_revision}

  defp next_revision(%{action: action}, _) when action in [:create, :open] do
    {:error, :already_registered}
  end

  defp next_revision(fact, current) do
    fields = if fact.target_type == :binding, do: @identity ++ @binding, else: @identity

    cond do
      terminal_deleted?(fact, current) -> {:error, :terminal_deleted}
      current.revision == @max -> {:error, :revision_exhausted}
      Map.take(fact, fields) != Map.take(current, fields) -> {:error, :identity_conflict}
      true -> {:ok, current.revision + 1}
    end
  end

  # 删除与销毁均保留墓碑，只有先前的删除步骤可以再推进到销毁。
  defp terminal_deleted?(
         %{target_type: :comment, action: :destroy, state: :deleted},
         %{state: :deleted, target_ref: ref, revision: revision}
       ) do
    not Repo.exists?(
      from(s in SearchRevisionStep,
        where:
          s.target_type == :comment and s.target_ref == ^ref and s.revision == ^revision and
            s.action == :delete
      )
    )
  end

  defp terminal_deleted?(_, current), do: current.state == :deleted

  defp epoch(%{target_type: :article}, nil, acc, _), do: {:ok, 0, acc}
  defp epoch(_, nil, _, _), do: {:error, :missing_article_revision}

  defp epoch(%{thread: thread, action: action}, %{thread: thread} = parent, acc, now) do
    cond do
      parent.state == :deleted and action != :close ->
        {:error, :terminal_deleted}

      action in [:open, :close] and parent.scope_epoch == @max ->
        {:error, :scope_epoch_exhausted}

      action in [:open, :close] ->
        row = %{parent | scope_epoch: parent.scope_epoch + 1, updated_at: now}
        {:ok, row.scope_epoch, save(acc, row)}

      true ->
        {:ok, parent.scope_epoch, acc}
    end
  end

  defp epoch(_, _, _, _), do: {:error, :identity_conflict}

  defp head(fact, current, parent, revision, epoch, operation, now) do
    fields = @identity ++ @binding ++ [:state, :close_reason]

    row =
      Map.merge(fill(fact, fields), %{
        revision: revision,
        scope_epoch: epoch,
        last_operation_ref: operation,
        updated_at: now,
        inserted_at: if(current, do: current.inserted_at, else: now),
        opened_epoch: if(current, do: current.opened_epoch, else: nil),
        closed_epoch: nil,
        closed_article_revision: nil,
        close_operation_ref: nil
      })

    case fact.action do
      :open ->
        %{row | opened_epoch: epoch}

      :close ->
        %{
          row
          | closed_epoch: epoch,
            closed_article_revision: parent.revision,
            close_operation_ref: operation
        }

      _ ->
        row
    end
  end

  defp fill(source, fields), do: Map.new(fields, &{&1, Map.get(source, &1)})

  defp save(acc, row) do
    stored = if is_struct(row), do: Map.drop(Map.from_struct(row), [:__meta__]), else: row

    %{
      acc
      | heads: Map.put(acc.heads, key(row), stored),
        changes: Map.put(acc.changes, key(row), stored)
    }
  end

  defp persist([], []), do: {:ok, 0}

  defp persist(rows, steps) do
    ordered = Enum.sort_by(rows, &key/1)

    {count, _} =
      Repo.insert_all(SearchRevisionHead, ordered,
        conflict_target: [:target_type, :target_ref],
        on_conflict: {:replace, @updates}
      )

    {written, _} = Repo.insert_all(SearchRevisionStep, steps)

    if count == length(rows) and written == length(steps) do
      {:ok, written}
    else
      {:error, :incomplete_revision}
    end
  end
end
