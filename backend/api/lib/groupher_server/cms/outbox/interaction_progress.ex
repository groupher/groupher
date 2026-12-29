defmodule GroupherServer.CMS.Outbox.InteractionProgress do
  @moduledoc """
  可合并消费者的请求代次、租约、确认与失败管理。

      requested -> claim_generation / captured requested -> applied
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.ConsumerProgress

  @lease_seconds 30
  @max_attempts 8

  @doc "按已发布版本登记意图，Search 的合并请求代次独立于统计版本。"
  def request([], _now), do: {:ok, :registered}

  def request(rows, now) do
    rows =
      Enum.map(rows, fn row ->
        source_revision = row.requested
        requested = if row.consumer == "search", do: 1, else: source_revision
        Map.merge(row, %{requested: requested, source_revision: source_revision})
      end)

    update =
      from(p in ConsumerProgress,
        update: [
          set: [
            requested:
              fragment(
                "CASE WHEN ? = 'search' THEN ? + CASE WHEN EXCLUDED.source_revision > ? THEN 1 ELSE 0 END ELSE GREATEST(?, EXCLUDED.requested) END",
                p.consumer,
                p.requested,
                p.source_revision,
                p.requested
              ),
            source_revision: fragment("GREATEST(?, EXCLUDED.source_revision)", p.source_revision),
            oldest_pending_at:
              fragment(
                "CASE WHEN ? = ? AND CASE WHEN ? = 'search' THEN EXCLUDED.source_revision > ? ELSE EXCLUDED.requested > ? END THEN EXCLUDED.oldest_pending_at ELSE ? END",
                p.requested,
                p.applied,
                p.consumer,
                p.source_revision,
                p.applied,
                p.oldest_pending_at
              ),
            updated_at: ^now
          ]
        ]
      )

    case Repo.insert_all(ConsumerProgress, rows,
           conflict_target: [:consumer, :target_type, :target_ref, :type, :emotion, :scope_ref],
           on_conflict: update
         ) do
      {count, _} when count == length(rows) -> {:ok, :registered}
      _ -> {:error, :interaction_progress_registration_incomplete}
    end
  end

  @doc "预览 pending 与发布分别推进同一缓存意图的有序代次。"
  def request_preview_cache(previews, phase, now) do
    rows =
      for preview <- previews, preview.status != :terminated do
        Map.merge(Map.take(preview, [:target_type, :target_ref, :type, :emotion]), %{
          consumer: "cache",
          scope_ref: "preview",
          requested: preview.requested * 2 - if(phase == :pending, do: 1, else: 0),
          oldest_pending_at: now,
          available_at: now,
          inserted_at: now,
          updated_at: now
        })
      end

    request(rows, now)
  end

  @doc "按最老未完成目标领取有限份额，捕获消费代次。"
  def claim(consumer, limit \\ 25) when is_integer(limit) and limit > 0 and limit <= 25 do
    claim_query(consumer, limit, nil)
  end

  if Application.compile_env(:groupher_server, :env) == :test do
    @doc "只领取指定文章的本次搜索发布进度，保留原可用时间与领取代次保护。"
    def claim_search_target(target_ref) when is_binary(target_ref) do
      claim_query("search", 1, {"article", target_ref})
    end

    @doc "仅领取测试夹具的缓存或预览任务。"
    def claim_preview_target(consumer, target_type, target_ref)
        when consumer in ["cache", "preview"] do
      claim_query(consumer, 1, {target_type, target_ref})
    end
  end

  defp claim_query(consumer, limit, target) do
    now = DateTime.utc_now(:second)
    expires = DateTime.add(now, @lease_seconds, :second)

    selected =
      from(t in ConsumerProgress,
        where:
          t.consumer == ^consumer and t.status == :pending and t.requested > t.applied and
            t.available_at <= ^now,
        order_by: [asc: t.oldest_pending_at, asc: t.id],
        select: %{id: t.id},
        limit: ^limit,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    selected =
      if target do
        {target_type, target_ref} = target
        scope = if consumer == "cache", do: "preview", else: "stable"

        from(t in selected,
          where:
            t.target_type == ^target_type and t.target_ref == ^target_ref and t.type == "upvote" and
              t.scope_ref == ^scope
        )
      else
        selected
      end

    query =
      from(t in ConsumerProgress, join: s in "selected_claims", on: t.id == s.id, select: t)
      |> with_cte("selected_claims", as: ^selected, materialized: true)

    {_count, claimed} =
      Repo.update_all(query,
        set: [status: :claimed, lease_until: expires, updated_at: now],
        inc: [claim_generation: 1]
      )

    {:ok, claimed}
  end

  @doc "领域事务开始时锁当前有效领取。"
  def lock(%ConsumerProgress{} = claim) do
    now = DateTime.utc_now(:second)

    case Repo.one(
           from(p in ConsumerProgress,
             where:
               p.id == ^claim.id and p.status == :claimed and
                 p.claim_generation == ^claim.claim_generation and p.lease_until > ^now,
             lock: "FOR UPDATE"
           )
         ) do
      nil -> {:error, :stale_interaction_progress}
      current -> {:ok, current}
    end
  end

  @doc "确认实际覆盖的 captured requested，保留后续新增代次。"
  def confirm(%ConsumerProgress{} = claim, covered_generation) do
    now = DateTime.utc_now(:second)

    query =
      from(p in ConsumerProgress,
        where:
          p.id == ^claim.id and p.status == :claimed and
            p.claim_generation == ^claim.claim_generation and p.lease_until > ^now,
        where: p.applied <= ^covered_generation and p.requested >= ^covered_generation,
        update: [
          set: [
            oldest_pending_at:
              fragment(
                "CASE WHEN ? = ? THEN NULL ELSE ? END",
                p.requested,
                ^covered_generation,
                p.oldest_pending_at
              )
          ]
        ]
      )

    case Repo.update_all(query,
           set: [
             applied: covered_generation,
             status: :pending,
             attempts: 0,
             failure_reason: nil,
             updated_at: now,
             lease_until: nil
           ]
         ) do
      {1, _} ->
        {:ok, :confirmed}

      {0, _} ->
        case lock(claim) do
          {:ok, _} -> {:error, :interaction_coverage_invalid}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @doc "保存有限退避和失败代次，不让新请求重置失败状态。"
  def fail(%ConsumerProgress{} = claim, code) when is_atom(code) do
    Repo.transact_result(fn ->
      with {:ok, current} <- lock(claim) do
        now = DateTime.utc_now(:second)
        attempts = current.attempts + 1
        status = if attempts >= @max_attempts, do: :failed, else: :pending
        delay = min(Integer.pow(2, min(attempts - 1, 6)), 60)

        attrs = [
          status: status,
          attempts: attempts,
          failure_reason: Atom.to_string(code),
          available_at: DateTime.add(now, delay, :second),
          lease_until: nil,
          updated_at: now
        ]

        case Repo.update_all(from(p in ConsumerProgress, where: p.id == ^current.id),
               set: attrs,
               inc: [failure_generation: 1]
             ) do
          {1, _} -> {:ok, status}
          _ -> {:error, :interaction_progress_failure_missing}
        end
      end
    end)
  end

  @doc "恢复到期租约，旧任务不能继续确认。"
  def recover(consumer, limit \\ 25) when is_integer(limit) and limit > 0 and limit <= 25 do
    now = DateTime.utc_now(:second)

    selected =
      from(t in ConsumerProgress,
        where: t.consumer == ^consumer and t.status == :claimed and t.lease_until <= ^now,
        order_by: [asc: t.lease_until, asc: t.id],
        select: %{id: t.id},
        limit: ^limit,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    query =
      from(t in ConsumerProgress, join: s in "selected_expired", on: t.id == s.id)
      |> with_cte("selected_expired", as: ^selected, materialized: true)

    {count, _} =
      Repo.update_all(query,
        set: [status: :pending, lease_until: nil, updated_at: now],
        inc: [claim_generation: 1]
      )

    {:ok, count}
  end

  @doc "按失败代次重新开放一个合并消费者，后续领取使用新令牌。"
  def retry_failed(id, expected_generation) do
    now = DateTime.utc_now(:second)

    query =
      from(p in ConsumerProgress,
        where:
          p.id == ^id and p.status == :failed and p.failure_generation == ^expected_generation
      )

    case Repo.update_all(query,
           set: [status: :pending, available_at: now, lease_until: nil, updated_at: now],
           inc: [claim_generation: 1]
         ) do
      {1, _} -> {:ok, :retried}
      _ -> {:error, :stale_interaction_claim}
    end
  end
end
