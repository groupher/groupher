defmodule GroupherServer.CMS.Logs.BatchEvents do
  @moduledoc """
  在投影确认事务内保存批次事件和逐条输入快照。

      Ticket 确认事务 -> 批次事件 -> 输入关联 -> 删除意图
  """
  alias GroupherServer.{CMS, Repo}
  alias CMS.Logs.Model.Input

  @doc "保存一次实际处理的批次阶段；关联失败使确认事务回滚。"
  def record(community_id, changes, context, phase, duration_ms) do
    with {:ok, event} <-
           CMS.Logs.record(%{
             event_id: Ecto.UUID.generate(),
             community_id: community_id,
             component: "ticket_projection",
             event: "ticket_projection." <> phase,
             level: if(context[:outcome] == "failed", do: "error", else: "info"),
             outcome: context[:outcome] || "completed",
             phase: phase,
             error_code: if(context[:outcome] == "failed", do: "projection_failed", else: nil),
             duration_ms: duration_ms,
             job_id: context[:job_id],
             attempt: context[:attempt]
           }) do
      rows =
        for change <- changes, ticket_id <- change.ticket_ids do
          %{
            event_id: event.event_id,
            community_id: community_id,
            change_id: change.id,
            ticket_id: ticket_id,
            operation_ref: change.operation_ref,
            initiator_key: change.initiator_key
          }
        end

      rows
      |> Enum.chunk_every(1000)
      |> Enum.each(&Repo.insert_all(Input, &1, on_conflict: :nothing))

      {:ok, event}
    end
  end
end
