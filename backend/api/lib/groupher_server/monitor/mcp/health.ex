defmodule GroupherServer.Monitor.Mcp.Health do
  @moduledoc """
  在已认证的 Worker / 内部采集入口报告独立 Collector 信号。

      可信采集入口 -> 完整摘要校验 -> 当前可信范围活动 / 写入结果

  无效摘要不使用其自报 community_id；未知归属失败只传播全局资格时间。
  """
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Mcp.Model.Call

  @doc "共享 Collector 覆盖并合并生产者前沿；当前日只核验已经可见的部分。"
  def coverage(report, window) do
    snapshot = %{
      visible_until: window.ingested_before,
      retained_after: DateTime.add(DateTime.utc_now(:second), -30, :day)
    }

    with {:ok, coverage} <-
           Monitor.API.Coverage.assess(report, window.from, window.until, snapshot),
         {:ok, producer} <-
           Monitor.Mcp.ProducerHealth.qualify(
             report.producer,
             window.from,
             Enum.min([window.until, window.ingested_before], DateTime)
           ) do
      reasons =
        if producer == :complete do
          coverage.reasons
        else
          Enum.uniq(coverage.reasons ++ [producer])
        end

      {:ok,
       %{
         coverage
         | supported: reasons == [],
           reasons: reasons,
           state: if(reasons == [], do: coverage.state, else: :unavailable)
       }}
    end
  end

  @doc "仅接受已完整校验的服务端摘要目标。"
  def collection_scope(%Ecto.Changeset{valid?: true} = changeset) do
    case Ecto.Changeset.get_field(changeset, :community_id) do
      id when is_integer(id) and id > 0 -> %{community_id: id}
      _ -> %{}
    end
  end

  def collection_scope(_), do: %{}

  def activity(binding), do: Monitor.Collection.event(:mcp, :activity, binding)

  @doc "外层事务尚未提交时不提前声明持久化成功。"
  def result({:ok, _} = result, binding) do
    if not Repo.in_transaction?() do
      Monitor.Collection.event(:mcp, :success, binding)
    end

    result
  end

  def result({:error, %Ecto.Changeset{}} = result, binding) do
    failure(binding, :mcp_invalid_summary)
    result
  end

  def result({:error, _} = result, binding) do
    failure(binding, :mcp_write_failed)
    result
  end

  def failure(binding, reason) do
    Monitor.Collection.event(:mcp, :failure, Map.put(binding, :reason, reason))
  end

  @doc "数据库异常时重新校验可信目标；无效或无法解析的摘要只报全局失败。"
  def database_failure(attrs) do
    binding = attrs |> Call.changeset() |> collection_scope()
    failure(binding, :mcp_database_unavailable)
  rescue
    _ -> failure(%{}, :mcp_database_unavailable)
  end
end
