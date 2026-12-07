defmodule GroupherServer.CMS.Logs do
  @moduledoc """
  社区诊断日志的能力入口。

      CMS -> Logs -> Store
  """

  @doc """
  按社区授权读取日志列表、统计或详情。

  ## Examples

      read(community, actor, :list, filter, scope)
  """
  defdelegate read(community, actor, action, filter, scope),
    to: GroupherServer.CMS.Logs.Workflow,
    as: :read

  @doc """
  保存事件，重投沿用原事件 ID。

  ## Examples

      record(event)
  """
  defdelegate record(attrs), to: __MODULE__.Store

  @doc "在确认事务内保存 Ticket 批次与输入关联。"
  defdelegate record_batch(community_id, changes, context, phase, duration_ms),
    to: __MODULE__.BatchEvents,
    as: :record

  @doc """
  分批清理过期事件与审计。

  ## Examples

      prune(cutoff, 1000)
  """
  defdelegate prune(cutoff, limit), to: __MODULE__.Store
end
