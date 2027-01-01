defmodule GroupherServer.EventHub.Progress do
  @moduledoc """
  合并目标的请求、领取快照和覆盖确认。

      原子递增 requested -> 领取 captured_requested -> 确认 applied
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Lease, Model}

  @doc "来源锁内为同一目标新增一代，不重置既有失败、租约和退避。"
  def request(listener_key, target_key, now) do
    key = {listener_key, target_key}

    with {:ok, requested} <- batch_request(%{key => 1}, now) do
      {:ok, %{"target" => target_key, "requested" => Map.fetch!(requested, key)}}
    end
  end

  @doc false
  def batch_request(counts, _) when map_size(counts) == 0, do: {:ok, %{}}

  def batch_request(counts, now) do
    rows =
      for {{listener, target}, count} <- Enum.sort(counts) do
        %{
          id: Ecto.UUID.generate(),
          listener_key: listener,
          target_key: target,
          requested: count,
          oldest_pending_at: now,
          available_at: now,
          inserted_at: now,
          updated_at: now
        }
      end

    update =
      from(p in Model.Progress,
        where: p.requested <= fragment("9223372036854775807 - EXCLUDED.requested"),
        update: [
          set: [
            requested: fragment("? + EXCLUDED.requested", p.requested),
            oldest_pending_at:
              fragment("coalesce(?, EXCLUDED.oldest_pending_at)", p.oldest_pending_at),
            updated_at: ^now
          ]
        ]
      )

    case Repo.insert_all(Model.Progress, rows,
           conflict_target: [:listener_key, :target_key],
           on_conflict: update,
           returning: [:listener_key, :target_key, :requested]
         ) do
      {count, returned} when count == map_size(counts) ->
        requests = Map.new(returned, &{{&1.listener_key, &1.target_key}, &1.requested})

        if Enum.sort(Map.keys(requests)) == Enum.sort(Map.keys(counts)) do
          {:ok, requests}
        else
          {:error, :incomplete_registration}
        end

      _ ->
        {:error, :incomplete_registration}
    end
  end

  @doc "同一目标只领取一个进度行，部分推进后按最近进展让出调度位置。"
  def claim_batch(listener, limit), do: take_batch(listener, limit, :lease)

  @doc false
  def lock_group(listener, limit), do: take_batch(listener, limit, :short)

  defp take_batch(listener, limit, strategy)
       when is_binary(listener) and byte_size(listener) in 1..128 do
    query =
      from(p in Model.Progress,
        where: p.listener_key == ^listener and p.requested > p.applied,
        order_by: [
          fragment("greatest(?, ?)", p.oldest_pending_at, p.last_applied_at),
          asc_nulls_first: p.last_applied_at,
          asc: p.oldest_pending_at,
          asc: p.id
        ],
        update: [set: [captured_requested: p.requested]]
      )

    case strategy do
      :lease -> Lease.claim_batch(query, limit)
      :short -> Lease.lock_group(query, limit)
    end
  end

  defp take_batch(_, _, _), do: {:error, :invalid_queue}

  @doc "领取时以数据库当前请求代次为确认上限。"
  def claim(id) do
    query =
      from(p in Model.Progress,
        where: p.requested > p.applied,
        update: [set: [captured_requested: p.requested]]
      )

    Lease.claim(query, id)
  end

  @doc "只确认领取快照内的进度。未追平时保留最早等待。"
  def confirm(id, generation, covered)
      when is_integer(covered) and covered in 1..9_223_372_036_854_775_807 do
    query =
      from(p in Model.Progress,
        where:
          p.applied < ^covered and p.captured_requested >= ^covered and p.requested >= ^covered,
        update: [
          set: [
            oldest_pending_at:
              fragment(
                "CASE WHEN ? = ? THEN NULL ELSE ? END",
                p.requested,
                ^covered,
                p.oldest_pending_at
              ),
            last_applied_at: fragment("date_trunc('second', clock_timestamp())")
          ]
        ]
      )

    Lease.finish(query, id, generation,
      set: [
        status: :pending,
        applied: covered,
        captured_requested: nil,
        attempts: 0,
        last_error_code: nil
      ]
    )
  end

  def confirm(_, _, _), do: {:error, :invalid_coverage}

  @doc "保留目标欠账和首次等待，让过期领取无法覆盖新结果。"
  def fail(id, generation, reason, delay) do
    query = from(p in Model.Progress, update: [set: [captured_requested: nil]])
    Lease.fail(query, id, generation, reason, delay)
  end
end
