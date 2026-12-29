defmodule InteractionA0.P42R.Handoff do
  @moduledoc "隔离批量入账，稳定进度锁和集合内容复核；遇到冲突整批回滚。"
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: Repo
  alias InteractionA0.Analysis, as: A

  def append_batch(events, mapping, opts \\ []) do
    Repo.transaction(fn ->
      rows =
        Enum.map(events, fn e ->
          delta =
            case e.action do
              "add" -> 1
              "remove" -> -1
              _ -> Repo.rollback(:unsupported_action)
            end

          %{
            event_id: Ecto.UUID.dump!(e.event),
            target_id: Map.fetch!(mapping, e.article),
            hour: A.hour(e.at),
            delta: delta,
            consumed: false
          }
        end)

      ids = Enum.map(rows, & &1.event_id)
      rows = Enum.uniq(rows)
      if length(Enum.uniq(ids)) != length(rows), do: Repo.rollback(:event_conflict)
      targets = rows |> Enum.map(& &1.target_id) |> Enum.uniq() |> Enum.sort()

      anchors =
        Repo.all(
          from(p in "a0_analysis_progress",
            where: p.target_id in ^targets,
            order_by: p.target_id,
            lock: "FOR UPDATE",
            select: {p.target_id, p.anchor_hour}
          )
        )
        |> Map.new()

      if map_size(anchors) != length(targets) or
           Enum.any?(rows, fn row -> row.hour < Map.fetch!(anchors, row.target_id) end),
         do: Repo.rollback(:outside_coverage)

      {count, _} =
        Repo.insert_all("a0_analysis_events", rows,
          on_conflict: :nothing,
          conflict_target: [:event_id]
        )

      stored =
        Repo.all(
          from(e in "a0_analysis_events",
            where: e.event_id in ^ids,
            select: {e.event_id, e.target_id, e.hour, e.delta}
          )
        )
        |> MapSet.new()

      expected = MapSet.new(rows, &{&1.event_id, &1.target_id, &1.hour, &1.delta})
      if stored != expected, do: Repo.rollback(:event_conflict)
      if hook = opts[:before_commit], do: hook.()
      count
    end)
  end
end
