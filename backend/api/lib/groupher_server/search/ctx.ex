defmodule GroupherServer.Search.Ctx do
  @moduledoc """
  可信调用方提供的入口、身份及执行边界。查询 JSON 不包含这些值。

      服务端注册与授权事实 -> Ctx -> 发现能力及执行
  """

  @request_duration Application.compile_env!(:groupher_server, :search_request_duration)
  @enforce_keys [:registry, :entry, :purpose, :actor, :communities]
  defstruct @enforce_keys ++
              [
                anchor: nil,
                deadline: nil,
                index_scopes: %{},
                mention_user_ids: nil,
                monitor_scope: nil,
                suggest_limit: 15,
                candidate_limit: 500
              ]

  @type t :: %__MODULE__{}

  @doc "在请求入口确定唯一截止时间，沿用调用方已设定的更早期限。"
  def start(%__MODULE__{} = ctx) do
    latest = System.monotonic_time(:millisecond) + @request_duration
    deadline = if is_nil(ctx.deadline), do: latest, else: min(ctx.deadline, latest)
    %{ctx | anchor: DateTime.utc_now(), deadline: deadline}
  end
end
