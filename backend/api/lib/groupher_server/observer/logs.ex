defmodule GroupherServer.Observer.Logs do
  @moduledoc """
  聚合诊断事件、投影输入及诊断读取审计的存储接口。

      Observer -> diagnostics workflow or store -> PostgreSQL
  """

  alias __MODULE__.{Persist, Workflow}
  alias GroupherServer.Observer
  alias Observer.Gate

  @doc "保存一条诊断事件。"
  defdelegate record(attrs), to: Persist

  @doc "保存一次真实投影尝试及其输入。"
  defdelegate record_ticket_projection(attrs, inputs), to: Persist

  @doc "按指定社区和已授权条件读取诊断。"
  defdelegate read(community_id, actor_id, action, filter), to: Workflow

  @doc "在平台 Logs 权限下读取原始事件。"
  def platform_read(actor, facts, action, filter) do
    with {:ok, :pass} <- Gate.read_access(actor, :global, "logs", facts),
         {:ok, :pass} <- Gate.logs_user_access(actor, :global, facts, filter[:login]) do
      Workflow.read(:global, actor.user.id, action, filter)
    end
  end

  @doc "记录社区诊断读取入口及授权结果。"
  defdelegate audit(community_id, actor_id, action, filter, outcome), to: Persist

  @doc "保存领域拒绝的读取审计。"
  def read_denied(community_id, actor_id, action, filter) do
    Persist.audit(community_id, actor_id, action, filter, "denied")
  end

  @doc "分别按事件及审计的截止点分批清理。"
  defdelegate prune(event_cutoff, audit_cutoff, limit), to: Persist
end
