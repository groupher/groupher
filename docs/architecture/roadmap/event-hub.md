# EventHub 设计与领域接入

> 状态：planned

EventHub 负责当前声明、权威执行状态、交接证据和执行信号。Registry 和 Query 输出结构化结果，CLI、Dev Hub 与 Monitor 按权限复用。Monitor 独立采集历史趋势，领域负责交接后的业务结果。核心不维护永久事件流水，不依赖采集成功，开发者 UI 单独交付。

[架构索引](../README.md) · [运行与可靠性合同](event-hub-execution.md) · [开发者诊断与指标](event-hub-observability.md) · [实施、切换与验收](../../migrations/event-hub.md)

Groupher 将可靠业务事件统一到 `GroupherServer.EventHub`。发布方负责保存事实，监听方决定收到事实后做什么。EventHub 保存事件、可靠交接并证明各项工作完成到哪一步。Jobs / Oban 负责后台调度、队列并发、延迟唤醒和进程异常重试。新增监听器时，已有发布流程不应因多一个下游而增加一次数据库写入。

本文描述目标。当前生产代码的调用约束仍见 [CMS Domain Outbox](../cms-outbox.md) 和[互动事件批量消费](../cms-outbox-batch-consumption.md)。以下模块、命令和示例尚未落地。

Search 通过领域 Listener 消费稳定键或范围意图，CMS 负责可检索资格，Search 负责[索引投影与拒旧](../../feature/search/roadmap/execution-and-indexing.md#文档与变更)。EventHub 只管理交接与执行，不解释检索字段。[E6 按来源与效果交付](../../migrations/event-hub.md#e6-普通-cms-迁移)。来源能供集成验证、某个 Listener 已正式接管、原执行路径可以删除，分别记录。

订阅产品边界、匹配及分阶段交付见 [Subs 主动订阅](../../feature/subs/README.md)。

## 从一篇新文章出发

Alice 发布文章，Bob 订阅了本社区的新文章，Charlie 在正文中被提及。此时有一个发布事实，多个模块各有工作。箭头表示可靠交接，水平排列不保证谁先完成。

```text
CMS 正式正文、当前引用、Receipt、EventHub.emit → COMMIT
                                                  ↓
                                      Dispatcher 原子登记
      ┌──────────┬───────────┬──────────┬──────────┴─────────┐
      ↓          ↓           ↓          ↓                    ↓
  直接提及    Activity    Analysis   Search 索引           Subs
      │                                              资源或话题匹配
      │                                                    ↓
      │                                            Match + EventHub.emit
      └──────→ Messaging ←──────────── EventHub 可靠交接 ────┘
                 ├─ 站内展示与未读
                 └─ 可恢复的投递意图 → Jobs / Oban → DeliveryMan
```

- 发布事务内继续完成必要的授权、版本选择与[引用关系捕获](../../feature/article/roadmap/mentions.md)。事务失败不留下事件。后台处理消息、索引等允许延后的工作。现有强一致审计要求逐项保留。
- Activity 按自身规则记录活动。Analysis 按真实发生时间统计。公开计数、活动流和历史趋势可以消费同一份事实，彼此不依赖对方的展示或留存策略。
- Subs 负责主动订阅与命中，调用 Search.batch_match 时优先直接匹配当前文档，只有索引依赖型条件才等待就绪。直接提及、回复、管理员审核提醒由各领域确定收件人。首次 Match 与轻量事件同事务，第二次 EventHub 交接不嵌入收件箱写入。正式变化另按[恢复合同](../../feature/subs/roadmap/matching.md#新候选与旧资格恢复)提供旧新影响范围。Messaging 处理用户可见的消息、聚合及渠道去重。内部事件成功交接不能证明邮件已送达。
- Gate、Lifecycle、CommandReceipt 和各领域权威表继续承担原职责。保留 Jobs、Oban 和普通定时维护任务。范围不包括事件溯源、任意工作流编排、替换 PubSub、建设新消息中间件或实现 Subs、Search、Messaging 的产品重构。

## 现有能力与目标边界

```text
Today                                         Target
CMS.Events.emit --> route --> handle  --+
Accounts.Fans --> Job --> Notify      --+--> domain Events + EventHub.Listener
CMS.Outbox --> Workflow --> Effects   --+--> EventHub + domain operations
InteractionEvent --> WorkItem / Progress --+--> shared contract + measured SQL
Jobs --> Oban                         -----> Jobs --> Oban
```

| 当前入口                                                                                                                                          | 可直接借鉴                                         | 需要改变                                                                                 |
| ------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| [CMS.Events](../../../backend/api/lib/groupher_server/cms/events.ex) 和 [Handler](../../../backend/api/lib/groupher_server/cms/events/handler.ex) | 事件封装、函数子句、tagged tuple                   | 当前 emit 直接调 Handler，可靠性由外层提供。删除手写 route，区分业务变化与通知指令       |
| [Accounts.Fans.Effects](../../../backend/api/lib/groupher_server/accounts/fans/effects.ex)                                                        | 关注与取消关注、资料刷新边界                       | 关注事务登记事实，移除专属 Job 到 Events.Notify 的分发链。重读用户只用于需要当前值的场景 |
| [CMS.Outbox](../../../backend/api/lib/groupher_server/cms/outbox.ex)                                                                              | 事务检查、去重、受控映射、租约、失败代次、人工恢复 | 拆开事实、单项工作的状态和领域检查点。具体工作流归还业务模块                             |
| [InteractionDispatcher](../../../backend/api/lib/groupher_server/cms/outbox/interaction_dispatcher.ex)                                            | 批量交接、独立待办、合并进度、补扫                 | 抽取通用执行机制。Ticket 来源判断、热点 SQL、统计发布保护归领域                          |
| [Jobs](../../../backend/api/lib/groupher_server/jobs.ex)                                                                                          | 后台入口、队列及 Worker 调度                       | 公共唤醒替代重复 Worker，按限流和连接池保留必要隔离                                      |

## 领域如何接入

### 一份领域声明

普通领域用一个 `events.ex`。单个模块可以只定义事件、只监听，或两者兼有。每个监听器拥有一个稳定的 `key`。只有需要独立进度、批次、失败恢复或复杂处理时才拆文件。

```text
cms/communities/events.ex          definitions + one listener
cms/articles/events.ex             definitions only
analysis/events.ex                 registration if needed
analysis/events/interaction.ex      independent batch listener
analysis/events/article.ex          independent article listener
```

以下代码示意目标语法，字段集和领域函数由迁移时的真实入口确定。示例省略应用公共别名。

```elixir
defmodule GroupherServer.CMS.Articles.Events do
  use GroupherServer.EventHub

  event :article_published, required: [:article_id, :community_id, :revision]
  event :article_updated, required: [:article_id, :revision], optional: [:changed_fields]
  event :article_deleted, required: [:article_id, :community_id]
end
```

发布命令在原事务内通过领域 Effects 登记，调用者必须传播错误使事务回滚。操作身份从命令上下文传递，不能假定所有后台工作都有 GraphQL 上下文。

```elixir
EventHub.emit(:article_published, %{
  article_id: article.id,
  community_id: community.id,
  revision: revision
})
```

```elixir
defmodule GroupherServer.CMS.Communities.Events do
  use GroupherServer.EventHub, key: :community_subscription

  alias GroupherServer.CMS.Communities

  event :community_created, required: [:community_id, :user_id]
  event :community_updated, required: [:community_id]

  listen [:subscription_changed]

  @impl true
  def handle_batch(events) do
    Communities.update_subscriber_counts(events)
  end
end
```

### 同一个监听器可处理多种事件

```elixir
defmodule GroupherServer.Messaging.Events.Account do
  use GroupherServer.EventHub, key: :messaging_account

  alias GroupherServer.{EventHub.Event, Messaging}

  listen [:user_followed, :user_unfollowed]

  @impl true
  def handle(%Event{type: type} = event, meta) when type in [:user_followed, :user_unfollowed] do
    with {:ok, activity} <- follow_activity(event) do
      case type do
        :user_followed -> Messaging.notify(activity, meta)
        :user_unfollowed -> Messaging.revoke(activity, meta)
      end
    end
  end
end
```

示例省略 Listener 内的 follow_activity/1。它校验并转换关系实例、收件人、发生身份和撤销顺序，Messaging 只接收规范业务输入。每次只调用匹配的一个子句。相同逻辑可共享一个子句。监听方必须覆盖全部声明类型，按类型提供测试样例。静态检查函数存在，无法证明每个 guard 都能匹配有效输入。

### 批量与合并

```elixir
defmodule GroupherServer.Search.Events.Article do
  use GroupherServer.EventHub, key: :search_article

  listen [:article_published, :article_updated, :article_deleted]

  @impl true
  def merge_key(event) do
    data = event.payload
    {:article, data.article_id}
  end

  @impl true
  def handle_batch(targets) do
    GroupherServer.Search.sync_articles(targets)
  end
end
```

示例假设文档按文章唯一。按绑定建索引时，键及删除事件必须保留 binding 等完整范围。最新目标已不存在时也要能定位并删除索引。

| 回调组合                         | Runner 输入                          | 持久记录 |
| -------------------------------- | ------------------------------------ | -------- |
| `handle/2`                       | 一条 Event 与 Meta                   | WorkItem |
| `handle_batch/1`                 | 一组事件，每项带 Meta 和工作身份     | WorkItem |
| `merge_key/1` + `handle/2`       | 一个目标与本次领取的进度信息         | Progress |
| `merge_key/1` + `handle_batch/1` | 一组目标，每项带捕获的进度和工作身份 | Progress |

执行方式 each / batch 由回调推导，不提供 mode 配置。批量不丢事实。合并允许省掉中间变化，只用于能重建期望结果的目标。Stats 必须保留精确 WorkItem，可在一批内部按目标合算。更多限制见[执行合同](event-hub-execution.md)。

## 声明、登记与校验

```text
use EventHub                 use EventHub, key: :messaging_account
     |                                       |
event ...                         listen [:user_followed, ...]
     |                                       |
     |                               @behaviour Listener
     +------------------+--------------------+
                        v
                @before_compile
                        |
                  __event_hub__()
                        |
application module list +--> Registry
                               +-- type -> owner / payload contract
                               +-- type -> listener keys
                               '-- key  -> module / callbacks
```

- DSL 只收集静态声明、关联 Behaviour、校验并生成只读合同。参考 [CommandPipeline](../../../backend/api/lib/groupher_server/command_pipeline.ex) 的模块属性和编译钩子。运行时持久化、查询和分发留在普通函数。前期内存实验只证明宏和 Behaviour 可组合。
- 事件用已发生的事实命名。类型稳定且只声明一次，重命名文件不改变持久身份。只导入 `event/2`、`listen/1`，单个事件也用列表，写在回调前。纯发布模块无 key，纯监听或混合模块必须有 key。
- 编译期拒绝空模块、空或重复 listen、重复类型或字段、必填与可选重叠、缺 key、多余 key、无处理函数、同时提供两种处理函数和不合法的回调签名。多条同名同元数函数子句合法。允许可选的 merge_key，禁止仅凭批量回调推断合并。
- 应用装配层静态列出模块，较大领域可提供清单。Registry 在启动和 CI 校验全局唯一的 type、listener_key，校验监听目标、回调和合同可用性。CI 独立对照实际声明模块与清单，发现漏登。无监听者须显式说明用途，未知类型或未声明的去向不得静默确认。禁止从持久化字符串动态创建 atom 或任意加载模块。
- Dispatcher 按静态 Registry 和已持久字段纯计算去向与 merge_key，无领域 I/O。只可直接使用事件中已确定且有界的目标键。禁止查询当前 Ticket、权限、消息或订阅，禁止推导收件人或调用供应商。动态名单先登记范围 WorkItem，由领域 Listener 按[范围交接](event-hub-execution.md#执行隔离与范围交接)处理。所有去向与源确认原子提交，基础交接故障仍可阻断该事件，交接后各 Listener 独立恢复。
- [Const 规则](../../rules/be.md#const)适用于共用的任务状态、失败分类等封闭协议。领域枚举由 owner 的 Const 管理。事件全集从声明派生。Migration 冻结当时的值，测试检查领域校验、Ecto.Enum 和数据库 CHECK 一致。分类字段统一用 type 或带限定的名称。

每个 Oban Job 只执行有界工作。Runner 是普通函数，不管理常驻进程、定时器、心跳或并发池。补扫和延迟唤醒走 Jobs。WorkItems 和 Progress 可共享内部 SQL，不另建 EventHub.Queue。新增执行能力时说明 Oban 无法单独保证的业务约束，例如分组原子确认或目标覆盖。见[执行与恢复责任](event-hub-execution.md#执行与恢复责任)。

## 登记时还要确定什么

执行方式由 callback 推导，事务方式由应用装配时登记的静态执行合同确定。Registry 对每个 listener_key 解析出唯一的事务责任，启动时拒绝缺失或相互矛盾的声明。Runner 在调用前读取该合同，不能靠执行结果猜测。普通业务 DSL 不增加 mode 或事务参数。具体执行边界见[运行合同](event-hub-execution.md)。

业务事务捕获必要路由字段。对订阅来源，CMS 与 Subs 在来源定稿前约定触发事实、范围和生效凭据。由领域随事实保存或通过稳定引用提供，EventHub 不解释规则或展开名单。历史资格与当前披露由领域核验。派生事件继承 operation_ref，记录直接来源 causation_id。登记检查报告已知环路，领域验证终止条件，监测异常放大，不引入通用依赖图。

业务消息的跨来源合并与外部确认见 [Messaging 方案](../../feature/messaging/roadmap/messages.md)。EventHub 只负责可靠交接，不为每条用户订阅建立 Listener。

## 内部模块与依赖

```text
Domain Effects --> EventHub.emit --> Persist --> Event
                                                  |
Registry ---------------------------------> Dispatcher
                                                  |
                                      WorkItems / Progress
                                                  |
Jobs / Oban --> EventHub facade -------------> Runner
                                                  |
                                           Listener.handle*

Recovery --> retry / resume       Query --> status / failures
```

- 公共门面提供 emit，不提供公开 enqueue。独立定时清理继续交给 Jobs。定向工作若需要业务去重和人工恢复，必须保留持久意图、执行身份与恢复能力，不能一律降为临时 Job。
- DSL、Event、Listener、Registry 管理协议。公共 Event 是运行时值，Model.Event 是数据库记录，避免再复制一份事件。Model.WorkItem、Model.Progress 管理独立工作。Persist 写入，Dispatcher 交接，WorkItems 逐项认领与确认，Progress 登记请求并按目标推进覆盖，Runner 按静态事务合同调用 Listener 并校验结果，Recovery 处理经授权的业务重投，Query 有界读取。Config、Const、ErrorCat 按真实用途建立。
- EventHub 不引用 Article、User、Ticket 等业务 Schema，不决定谁能阅读、谁应收信、哪些内容可索引。Jobs 通过根门面唤醒，执行细节由领域提供。Logger / Monitor 记录运行日志，Query 读取当前积压与失败。
- 实施前待定项包括字段类型表达、业务唯一键是否提供 unique_by 语法、元数据传入方式、批量结果的具体 Elixir 类型、物理表与保留期。各项决定及放行条件见[迁移计划](../../migrations/event-hub.md)。不提前增加适配层或多套 Listener Behaviour。
