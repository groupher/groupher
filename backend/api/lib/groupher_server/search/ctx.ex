defmodule GroupherServer.Search.Ctx do
  @moduledoc """
  可信调用方提供的入口、身份及执行边界。查询 JSON 不包含这些值。

      服务端注册与授权事实 -> Ctx -> 发现能力及执行
  """

  @enforce_keys [:registry, :entry, :purpose, :actor, :communities]
  defstruct @enforce_keys ++
              [
                anchor: nil,
                deadline: nil,
                timeout_ms: 2_000,
                suggest_limit: 15,
                candidate_limit: 500
              ]

  @type t :: %__MODULE__{}
end
