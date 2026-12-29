defmodule GroupherServer.Search.Documents do
  @moduledoc """
  隔离存储的文档写入。调用方提供已选版、已验证的完整键和权威修订。

      批量校验 -> 按键插入缺项 -> 锁定并比较 -> 整批提交或回滚
  """

  import Ecto.Query
  alias GroupherServer.{Repo, Search}
  alias Search.Model.{Document, IndexState}

  @max_batch 100

  @doc "有界批次原子写入，按完整键顺序返回每项结果。"
  def persist(inputs) when is_list(inputs) and length(inputs) in 1..@max_batch do
    with {:ok, rows} <- prepare(inputs) do
      Repo.transact_result(fn ->
        with {:ok, _} <- Search.IndexOwnership.admit_projection(),
             {:ok, _} <- ready(),
             {:ok, outcomes} <- write(rows) do
          {:ok, outcomes}
        end
      end)
    end
  end

  def persist(_), do: {:error, :invalid_batch}

  @doc false
  def restore_in_transaction(inputs) when length(inputs) in 1..@max_batch do
    with true <- Repo.in_transaction?(),
         %IndexState{state: :rebuilding} <- Repo.get(IndexState, "artiments"),
         {:ok, rows} <- prepare(inputs),
         {:ok, _} <- write(rows),
         {:ok, current} <- locked(rows),
         true <-
           Enum.all?(
             rows,
             &(Document.compare(Map.fetch!(current, key(&1)), &1) == {:ok, :unchanged})
           ) do
      {:ok, Enum.count(rows, &(&1.state == :active))}
    else
      {:error, _} = error -> error
      _ -> {:error, :rebuild_verification_failed}
    end
  end

  @doc "内部核对同一社区的有效键，按规范 UUID 和评论数值排序。"
  def active_keys(community, size) when is_binary(community) and size in 1..@max_batch do
    Repo.transact_result(fn ->
      with {:ok, _} <- ready() do
        query =
          from(d in Document,
            where: d.state == :active and d.community_ref == ^community,
            order_by: [
              d.type,
              d.thread,
              fragment("CASE WHEN ? = 'comment' THEN ?::bigint END", d.type, d.resource_ref),
              fragment("? COLLATE \"C\"", d.resource_ref),
              d.scope_ref
            ],
            select: {d.type, d.thread, d.resource_ref, d.scope_ref},
            limit: ^size
          )

        {:ok, Repo.all(query)}
      end
    end)
  end

  def active_keys(_, _), do: {:error, :invalid_batch}

  defp prepare(inputs) do
    now = DateTime.utc_now(:second)

    Enum.reduce_while(inputs, {:ok, %{}}, fn input, {:ok, acc} ->
      with {:ok, row} <- Document.prepare(input),
           key = key(row),
           false <- Map.has_key?(acc, key) do
        row = Map.merge(row, %{inserted_at: now, updated_at: now})
        {:cont, {:ok, Map.put(acc, key, row)}}
      else
        true -> {:halt, {:error, :duplicate_key}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.sort_by(Map.values(rows), &key/1)}
      error -> error
    end
  end

  defp key(row), do: {row.type, row.thread, row.resource_ref, row.scope_ref}

  defp ready do
    case Repo.one(
           from(s in IndexState,
             where: s.index_name == "artiments",
             lock: "FOR SHARE SKIP LOCKED"
           )
         ) do
      %IndexState{state: :ready} = state -> {:ok, state}
      _ -> {:error, :index_unavailable}
    end
  end

  defp write(rows) do
    with {:ok, inserted} <- insert_missing(rows),
         {:ok, current} <- locked(rows),
         {:ok, changes, outcomes} <- classify(rows, current, inserted),
         {:ok, _} <- replace(changes) do
      {:ok, outcomes}
    end
  end

  defp insert_missing(rows) do
    {_, inserted} =
      Repo.insert_all(Document, rows,
        conflict_target: Document.key_fields(),
        on_conflict: :nothing,
        returning: Document.key_fields()
      )

    {:ok, MapSet.new(inserted, &key/1)}
  end

  defp locked(rows) do
    condition =
      Enum.reduce(rows, dynamic(false), fn row, acc ->
        dynamic(
          [d],
          ^acc or
            (d.type == ^row.type and d.thread == ^row.thread and
               d.resource_ref == ^row.resource_ref and d.scope_ref == ^row.scope_ref)
        )
      end)

    query =
      from(d in Document, where: ^condition, order_by: ^Document.key_fields(), lock: "FOR UPDATE")

    found = Repo.all(query)

    if length(found) == length(rows) do
      {:ok, Map.new(found, &{key(&1), &1})}
    else
      {:error, :incomplete_batch}
    end
  end

  defp classify(rows, current, inserted) do
    Enum.reduce_while(rows, {:ok, [], %{}}, fn row, {:ok, changes, outcomes} ->
      key = key(row)

      case Document.compare(Map.fetch!(current, key), row) do
        {:ok, :unchanged} ->
          outcome = if MapSet.member?(inserted, key), do: :inserted, else: :unchanged
          {:cont, {:ok, changes, Map.put(outcomes, key, outcome)}}

        {:ok, :replace} ->
          {:cont, {:ok, [row | changes], Map.put(outcomes, key, :replaced)}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  defp replace([]), do: {:ok, 0}

  defp replace(changes) do
    {count, _} =
      Repo.insert_all(Document, Enum.reverse(changes),
        conflict_target: Document.key_fields(),
        on_conflict: {:replace, Document.mutable_fields()}
      )

    if count == length(changes), do: {:ok, count}, else: {:error, :incomplete_batch}
  end
end
