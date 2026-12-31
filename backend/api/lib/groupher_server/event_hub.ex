defmodule GroupherServer.EventHub do
  @moduledoc """
  事件声明和静态登记入口。

      use EventHub -> DSL -> Registry
  """

  alias GroupherServer.EventHub
  alias EventHub.{Model, Registry}

  defmacro __using__(options) do
    quote do
      use GroupherServer.EventHub.DSL, unquote(options)
    end
  end

  @doc "应用启动时固定不可变的正式装配与启用范围。"
  defdelegate install_registry!(), to: GroupherServer.EventHub.Registry, as: :install!

  @doc "核验已启用的作用域，返回与 Worker 共享的注册表。"
  defdelegate live_registry(scope), to: GroupherServer.EventHub.Registry, as: :live

  @doc "校验当前静态装配。"
  defdelegate registry!(), to: GroupherServer.EventHub.Registry, as: :current!

  @doc "独立核对应用模块和静态清单。"
  defdelegate check_declarations!(), to: GroupherServer.EventHub.Registry

  @doc "装配独立的隔离路由，不改变默认装配。"
  defdelegate assemble_isolated!(modules, execution, unused, identity),
    to: GroupherServer.EventHub.Registry

  if Application.compile_env(:groupher_server, :env) == :test do
    @doc """
    仅为测试夹具装配已经正式声明的来源，不替换应用启动快照。

    ## Examples

        EventHub.assemble_fixture!(modules, execution, unused, [], identity)
    """
    defdelegate assemble_fixture!(modules, execution, unused, derived, identity),
      to: Registry,
      as: :assemble!
  end

  @doc "事务内确认无监听原事实已直接交给原传输。"
  defdelegate settle_source_only(registry, event_id), to: EventHub.Handoff

  @doc "在同一事务内批量确认已交给原传输的无监听原事实。"
  defdelegate settle_source_only_batch(registry, ids), to: EventHub.Handoff

  @doc "读取评论 Outbox 原事实的启动期装配。"
  defdelegate comment_outbox!(), to: Registry

  @doc "读取 Ticket 原 Outbox 取证装配。"
  defdelegate ticket_outbox!(), to: Registry

  @doc "读取关注原事实的两种已核验装配。"
  defdelegate follow_basis!(), to: Registry

  @doc "核对评论 Outbox 的原事实快照已经启动。"
  defdelegate comment_outbox_ready?(), to: Registry

  @doc "按实例、构建和路由读取声明。"
  defdelegate describe(registry, filters), to: GroupherServer.EventHub.Registry

  @doc "核验专用来源唯一的声明及监听责任，返回该批次使用的字段合同。"
  defdelegate source_contract(registry, type, version, module),
    to: GroupherServer.EventHub.Registry

  @doc "按已核验的专用来源合同和领域验证器校验结构化字段。"
  defdelegate decode_source(contract, data, validate),
    to: GroupherServer.EventHub.Payload,
    as: :decode_fields

  @doc "按原领取身份核对逐项结果，拒绝缺失或重复。"
  defdelegate correlate(inputs, reports), to: GroupherServer.EventHub.Listener

  @doc "在当前代次内确认本次领取实际覆盖的进度。"
  defdelegate coverage(applied, captured, current, covered), to: GroupherServer.EventHub.Listener

  @doc "在事实事务内登记事件，调用方须传播失败并回滚。"
  defdelegate persist(registry, type, version, payload, meta), to: GroupherServer.EventHub.Persist

  @doc "在事实事务内批量登记同类事件，调用方须传播失败并回滚。"
  defdelegate persist_batch(registry, type, version, rows),
    to: GroupherServer.EventHub.Persist,
    as: :persist_many

  @doc """
  按当前静态合同与路由核验已持久化的原事件，并恢复业务事件。

  ## Examples

      EventHub.verify_source(persisted_event)
  """
  def verify_source(%Model.Event{} = record), do: verify_source(registry!(), record)

  @doc """
  按受信领域传入的隔离装配核对已批量读取的原事件。

  ## Examples

      EventHub.verify_source(registry, persisted_event)
  """
  defdelegate verify_source(registry, record), to: Registry

  @doc "读取停流后保留的 Post 首发证据。"
  defdelegate verify_post_subscription_source(record), to: Registry

  @doc "供受信消费端读取并校验指定类型与版本的原事件。"
  defdelegate source_event(registry, id, type, version), to: GroupherServer.EventHub.Persist

  @doc "由事务所有者提交事实与事件，按实际新增记录发送发布信号。"
  defdelegate transact(callback), to: GroupherServer.EventHub.Publication

  @doc "保留 Ecto 事务合同，由提交所有者在新增事实后尽力提示公共补扫。"
  defdelegate transaction(callback, options), to: GroupherServer.EventHub.Publication

  @doc "为已保存事实登记全部去向，返回首次交接凭据。"
  defdelegate handoff(registry, event_id, items), to: GroupherServer.EventHub.Handoff

  @doc "领取并处理指定普通监听器的一批工作。"
  defdelegate consume(registry, listener, partition, limit), to: GroupherServer.EventHub.Runner

  @doc "按受信浏览器主体和指定失败代次执行人工恢复。"
  defdelegate retry(request, principal), to: GroupherServer.EventHub.Recovery

  @doc "补扫到期来源并返回普通监听角色的唤醒集合。"
  defdelegate sweep(registry), to: GroupherServer.EventHub.Schedule

  @doc "返回本批到期角色及需要继续补扫的标记。"
  defdelegate sweep_batch(registry), to: GroupherServer.EventHub.Schedule
end
