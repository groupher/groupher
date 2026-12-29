defmodule InteractionA0.Retirement do
  @moduledoc """
  F15 隔离实验：只回收已超过恢复窗口且 Stats/Preview 均已确认的 G4 来源。
  不清除 Receipt、发布凭证、累计失败或去重身份之外的正式业务数据。
  未接入消费者的交接和保留期不在本原型证明范围内，不能用于正式清理。
  """
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo

  def capture(target) do
    Repo.all(progress(target)) |> Map.new(&{&1.consumer, &1.generation})
  end

  def retire(target, generations, watermark, recover_before, opts \\ []) do
    Repo.transaction(fn ->
      # 固定 consumer 排序；重投只取其中一行，不再反向锁定来源。
      rows = Repo.all(from(p in progress(target), order_by: p.consumer, lock: "FOR UPDATE"))

      cond do
        Map.new(rows, &{&1.consumer, &1.generation}) != generations ->
          Repo.rollback(:stale_generation)

        length(rows) != 2 or Enum.any?(rows, &(&1.failed or &1.attempts > 0)) ->
          Repo.rollback(:unresolved_consumer)

        true ->
          :ok
      end

      # 与发布/重建保持 fence 在 source/todo 之前；Preview 只向前取自己的模型锁。
      fence =
        Repo.one(
          from(p in "a0_boundary_publications",
            where: p.article_id == type(^target, Ecto.UUID),
            select: p.revision,
            lock: "FOR UPDATE"
          )
        )

      preview =
        Repo.one(
          from(p in "a0_boundary_previews",
            where: p.article_id == type(^target, Ecto.UUID),
            select: %{requested: p.requested, applied: p.applied},
            lock: "FOR UPDATE"
          )
        )

      if is_nil(fence) or is_nil(preview) or preview.requested != preview.applied,
        do: Repo.rollback(:unresolved_consumer)

      source =
        from(e in "a0_boundary_events",
          where:
            e.article_id == type(^target, Ecto.UUID) and e.experiment_group == "g4" and
              e.id <= ^watermark
        )

      events =
        Repo.all(
          from(e in source,
            order_by: e.id,
            select: %{id: e.id, dispatched: e.dispatched, occurred_at: e.occurred_at},
            lock: "FOR UPDATE"
          )
        )

      ids = Enum.map(events, & &1.id)

      todos =
        Repo.all(
          from(t in "a0_boundary_todos",
            where: t.event_id in ^ids,
            order_by: t.id,
            select: %{id: t.id, done: t.done},
            lock: "FOR UPDATE"
          )
        )

      if length(todos) != length(events) or Enum.any?(todos, &(not &1.done)) or
           Enum.any?(events, &(not &1.dispatched)),
         do: Repo.rollback(:unresolved_consumer)

      if Enum.any?(events, &(DateTime.compare(&1.occurred_at, recover_before) != :lt)),
        do: Repo.rollback(:within_recovery_window)

      if hook = opts[:locked], do: hook.()

      {todo_count, _} =
        Repo.delete_all(from(t in "a0_boundary_todos", where: t.event_id in ^ids))

      {source_count, _} = Repo.delete_all(from(e in source, where: e.id in ^ids))
      %{source: source_count, todos: todo_count}
    end)
  end

  defp progress(target) do
    from(p in "a0_boundary_consumer_progress",
      where: p.article_id == type(^target, Ecto.UUID) and p.consumer in ["preview", "stats"],
      select: %{
        consumer: p.consumer,
        generation: p.generation,
        failed: p.failed,
        attempts: p.attempts
      }
    )
  end
end
