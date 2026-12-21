defmodule InteractionA0.AnalysisSource do
  @moduledoc """
  A0 真实 GraphQL 来源到独立 Analysis 原型的最小交接实验。
  输入是隔离 G4 事件，不改正式 Outbox；调用方固定 article 与 Analysis target 映射。
  完整度同时检查源载荷、唯一入账内容与 Analysis 自身进度。
  """
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: Repo
  alias InteractionA0.Analysis, as: A

  def dispatch(article, target, limit \\ 500, opts \\ []) do
    Repo.transaction(fn ->
      selected =
        Repo.all(
          from(e in unhanded(article, target),
            order_by: e.id,
            limit: ^limit,
            select: %{
              event_id: type(e.event_id, Ecto.UUID),
              action: e.action,
              occurred_at: type(e.occurred_at, :utc_datetime)
            },
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      for source <- selected do
        delta =
          case source.action do
            "add" -> 1
            "remove" -> -1
            _ -> Repo.rollback(:unsupported_action)
          end

        case A.append(target, A.hour(source.occurred_at), delta, source.event_id) do
          {:ok, _} -> :ok
          {:error, reason} -> Repo.rollback(reason)
        end
      end

      if hook = opts[:before_commit], do: hook.()
      length(selected)
    end)
  end

  def pending(article, target, cutoff \\ nil) do
    query = unhanded(article, target)

    query =
      if is_integer(cutoff) do
        before = DateTime.from_unix!(cutoff * 3600)
        from(e in query, where: e.occurred_at < ^before)
      else
        query
      end

    Repo.aggregate(query, :count)
  end

  def read(article, target, cutoff) do
    Repo.transaction(fn ->
      # A.read 的进度 SHARE 锁持至外层提交，入账/重算不能在完整度复核中越过它。
      {:ok, result} = A.read(target, cutoff)
      source_pending = pending(article, target, cutoff)

      if source_pending > 0 do
        %{
          status: :partial,
          value: nil,
          source_pending: source_pending,
          reason: :source_not_handed_off
        }
      else
        Map.put(result, :source_pending, 0)
      end
    end)
  end

  defp unhanded(article, target) do
    from(e in "a0_boundary_events",
      as: :source,
      where: e.article_id == type(^article, Ecto.UUID) and e.experiment_group == "g4",
      where:
        e.action not in ["add", "remove"] or
          not exists(
            from(a in "a0_analysis_events",
              where:
                a.event_id == parent_as(:source).event_id and a.target_id == ^target and
                  a.hour ==
                    fragment(
                      "floor(extract(epoch from ?) / 3600)::bigint",
                      parent_as(:source).occurred_at
                    ) and
                  a.delta ==
                    fragment(
                      "CASE WHEN ? = 'add' THEN 1 WHEN ? = 'remove' THEN -1 ELSE 0 END",
                      parent_as(:source).action,
                      parent_as(:source).action
                    ),
              select: 1
            )
          )
    )
  end
end
