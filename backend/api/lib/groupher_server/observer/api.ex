defmodule GroupherServer.Observer.API do
  @moduledoc """
  API 请求与准入决定各自计数。可信请求 ID 可以关联两类证据。

      API transport / Access -> Observer.API.Query -> 平台或社区视图
  """

  alias __MODULE__.{Persist, Query}

  @doc "在操作准入前保存已认证的 API 请求。"
  defdelegate reserve(attrs), to: Persist

  @doc "使用可信请求 ID 补齐请求结果，保留首次完成结果。"
  defdelegate complete(attrs), to: Persist

  @doc "以服务端请求 ID 幂等记录一个已完成的 transport 请求。"
  defdelegate record(attrs), to: Persist

  @doc "读取已授权范围中的请求或准入决定。"
  defdelegate page(range, actor, facts, opts), to: Query

  @doc "分批清理 API transport 记录与 API 准入决定。"
  defdelegate prune(cutoff, limit), to: Persist
end
