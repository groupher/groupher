defmodule GroupherServer.EventHub do
  @moduledoc """
  事件声明和静态登记入口。

      use EventHub -> DSL -> Registry
  """

  defmacro __using__(options) do
    quote do
      use GroupherServer.EventHub.DSL, unquote(options)
    end
  end

  @doc "校验当前静态装配。"
  defdelegate registry!(), to: GroupherServer.EventHub.Registry, as: :current!

  @doc "独立核对应用模块和静态清单。"
  defdelegate check_declarations!(), to: GroupherServer.EventHub.Registry

  @doc "按实例、构建和路由读取声明。"
  defdelegate describe(registry, filters), to: GroupherServer.EventHub.Registry

  @doc "在事实事务内登记事件，调用方须传播失败并回滚。"
  defdelegate persist(registry, type, version, payload, meta), to: GroupherServer.EventHub.Persist

  @doc "为已保存事实登记全部去向，返回首次交接凭据。"
  defdelegate handoff(registry, event_id, items), to: GroupherServer.EventHub.Handoff

  @doc "领取并处理指定普通监听器的一批工作。"
  defdelegate consume(registry, listener, partition, limit), to: GroupherServer.EventHub.Runner
end
