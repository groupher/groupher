# EventHub 运行与可靠性合同

> 状态：planned

[设计与接入](event-hub.md) · [实施与验收](../../migrations/event-hub.md) · [当前普通投递](../cms-outbox.md) · [当前互动执行合同](../cms-outbox-batch-consumption.md)

目标是业务提交后可追踪、可重试，允许重复执行尝试。数据库结果靠原子确认或业务唯一凭据保护。外部系统能否去重取决于其接口。下列示例使用逻辑字段，实际 DDL、索引、错误名和批次上限由实施阶段验证。

## 一次提交对应什么

```text
BEGIN
  claim CommandReceipt (when applicable)
  validate Gate / Lifecycle / current business state
  write Fact ---------------------- no change --> no change event
  EventHub.emit --> validate --> persist Event + dispatch_pending
  finish Receipt
COMMIT ------------------------------------------> return to caller
       |
       +-- wakeup (may be lost) --+
       +-- periodic scan ---------+--> Dispatcher
                                         |
                                  BEGIN  | lock source
                                         | resolve listeners
                                         | insert WorkItems / update Progress
                                         | confirm source handoff
                                  COMMIT v
```

可靠事件必须在事实所在事务内登记，缺事务、缺身份、数据不合法、登记失败均返回错误并由调用方回滚。不能等提交后的回调补写。前台不按监听器数量写任务，不竞争热门目标共享进度行。可在事务内登记 Oban 唤醒或留下持久待调度标志。

| 身份                               | 要防止的重复               | 规则                                                                                           |
| ---------------------------------- | -------------------------- | ---------------------------------------------------------------------------------------------- |
| 命令身份                           | 客户端重发同一操作         | CommandReceipt 保留原结果，不重新产生变化                                                      |
| 业务变化身份                       | 不同调用重复登记同一次变化 | owner 声明稳定维度，数据库唯一约束处理并发。相同事实返回首次事件，身份相同而关键事实冲突则报错 |
| event_id                           | 引用一条已保存事件         | 同次操作可产生多条事件，不能仅按 operation_ref 去重                                            |
| listener_key + event_id + item_key | 重复交接给同一监听器       | 子项键非空，单项用固定值，已知且有界的多目标按稳定键拆分，动态名单先用范围键                   |
| 业务入账或投递键                   | 执行后、确认前崩溃         | 与入账或通知同事务保存，必要时比 Event 留存更久                                                |

例：文章发布身份可用文章和发布版本，按 Binding 独立发布时还需绑定身份。点赞、撤赞、再次点赞要保留三次有效变化，不能只按用户与文章去重。复用 [Outbox 业务身份](../../../backend/api/lib/groupher_server/cms/outbox/dedupe_key.ex) 与 [Interaction 子操作身份](../../../backend/api/lib/groupher_server/cms/interactions/events.ex) 的语义。唯一维度随领域确定，不默认对整个 JSON 求同。

## 事件内容与时间

- Meta 统一提供 event_id、type、occurred_at、operation_ref 及必要的 suboperation_ref、payload_version。真实发生时间与操作身份从源操作继承，重试、重建和队列等待都不能改变。使用 UTC，按[后端规则](../../rules/be.md)处理时间和持久化字段。
- 历史事实保留必要快照。跨日统计使用原发生时间和当时的业务范围，状态变化保留 from / to。首发通知沿用[首发的收件人与作者快照](../../../backend/api/lib/groupher_server/messaging/notices/first_publication.ex)。延迟展开收件人时先可靠登记名单与逐人投递身份，再确认展开完成。
- 当前状态通过领域读取。索引读取最新可见内容，删除、撤权或解绑时仍须能定位旧索引目标。权限不能从历史快照继承。事件携带的稳定范围不能因资源后来迁移而扩大。
- 持久化只接受必要且可验证的 JSON 数据或明确的结构化字段。校验必填、允许字段、类型、大小、枚举、版本及反序列化后的键。拒绝未知合同，保留可诊断原因。禁止完整 Schema、可执行项、动态模块名及无关的敏感正文。身份删除和匿名化遵循领域清理要求。

## 三种记录

```text
Event E1 : article_published
  |
  +--> WorkItem(activity, E1, main)        completed
  +--> WorkItem(analysis, E1, main)        failed
  +--> WorkItem(messaging, E1, user_42)    pending
  '--> Progress(search, article_123)   requested 12 / applied 10
```

| 模型     | 最小持久信息                                                                                       | 查询和约束                                                                      |
| -------- | -------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------- |
| Event    | 身份、原始事实、版本、发生时间、待派发标志及下次可用时间                                           | 业务唯一键，按待派发状态、可用时间和稳定 ID 有界领取                            |
| WorkItem | 事件、监听器、子项、分区、状态、累计尝试、可用时间、按需持久化的租约与领取代次、最近错误与完成时间 | 子项唯一键，按监听器和分区查询到期待办，支持过期回收和失败排查                  |
| Progress | 监听器、规范目标与范围、requested、applied、最早等待时间、失败及适用的领取字段                     | 完整目标键唯一，requested 大于 applied 表示仍有工作，失败退避期间也保留最早时间 |

模型表示逻辑职责。Interaction 可保留结构化源表及专用 SQL，同一变化只写一份源事件。不要为统一目录新增跨表复制。业务检查点由原 owner 持有，不能用一个通用 done 抹去分阶段完成、撤销或恢复所需的证据。

## 源事件派发失败

```text
pending --> dispatch --> dispatched
                |
                +-- temporary --> available_at --> pending
                '-- invalid / exhausted --> failed --> authorized retry
```

源还没有 WorkItem 时也要可追踪。持久记录派发状态、累计尝试、可用时间、脱敏错误、失败代次和交接时间。收件人和 WorkItem 级失败不能代替源失败。永久非法 payload、缺失路由、非法 merge_key 等明确的数据问题，先回滚失败批次，再缩小批次或按组隔离，直到单条坏事件可独立处置。每条事件所有去向与源确认仍然原子。数据库全局故障按基础设施失败退避，不能把整批误判为坏数据。隔离项保留源与原因，修复后按代次人工恢复。

### 交接证明与清理依据

```text
E1 --> WorkItem(listener, E1, item)             --> exact result
E2 --> Progress(key, requested=10)          --> applied through 10
E3 --> Progress(key, requested=12)          --> still pending
```

合并时在源确认事务内记录或可重建目标、作用范围、请求代次和依赖证据。仅凭当前目标有进度行不能证明具体来源已覆盖。若目标能独立重建，确认可靠交接且进度中已持久保存必要删除键、范围和恢复信息，可按保留合同释放来源；若执行、修复、身份擦除或重投仍依赖源，须保留来源到对应覆盖代次确认且所有依赖解除。未完成 WorkItem 引用也须单独检查。E2 用夹具验证最小存储证据，E3 验证真实派发与覆盖，E4 演练清理和重提，不默认给每次高频变化增加写入。

## 查询证据与执行信号

[观测专题](event-hub-observability.md)与 CLI 共用以下口径。Query 分别返回证据来源、作用范围、查询时刻、执行结论与下游可知范围。按事件及监听器分别判断，部分子项完成不能代表整批完成。

| 保留证据                                   | 可证明的结果                                                                       |
| ------------------------------------------ | ---------------------------------------------------------------------------------- |
| Event 状态、派发失败代次及交接时间         | 待派发、退避、隔离或已交接。历史去向须有实际交接依据，当前 Registry 只说明当前声明 |
| 对应 WorkItem 的子项、租约及确认           | 当前等待、有效认领、过期、退避、隔离或该子项完成                                   |
| 可还原的目标、范围、请求代次与领域覆盖规则 | 对应代次未追平或已覆盖。仅有当前 Progress 不证明某次事件曾交接                     |
| 领域接收凭据                               | 仅证明到交接点。Search 实际可检索、邮件最终结果另查各领域                          |
| 可核验的清理记录或无足够证据               | 前者可说明已清理，后者返回无法判断。缺行不能推断成功、失败或从未发生               |

Event 与 WorkItem 保留首次待派发或入队时间，重领和退避不重置。Progress 最早等待表示从上次追平后首次落后至今的持续时长，部分推进只更新最近成功推进时间，完全追平才结束该段。没有逐代证据时不承诺最老剩余请求的精确年龄。按数据库时间判租约，认领不证明进程仍在运行。

发布、派发、WorkItem 确认、Progress 推进及追平只对实际提交的变化发出增量信号。尝试失败、实际重试、进入隔离分别计量，按批执行耗时与逐项等待分开。按[观测口径](event-hub-observability.md)归入各行为发生时刻，E3 只定义信号和验证开销，V2a 不要求节点上报。信号允许丢失并标注覆盖，不能作为恢复依据，不增加前台逐监听器写入或同步指标事务。

## 执行与恢复责任

一份未完成工作只有一个业务恢复方。Job 成功只说明这次执行有了可靠结果。批次中 97 项成功、2 项延期、1 项隔离，逐项结果和必要唤醒依据提交后，Job 成功返回，后续只领取到期的两项。

| 故障或等待                                         | 谁推进下一步                                                                                                   |
| -------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| 进程退出、数据库不可用、事务回滚且未能保存处置结果 | 交给 Oban 的执行重试。持久工作仍可补扫，提交结果不明时先按身份重读，已确认项跳过。基础设施中断不逐项计业务失败 |
| 源路由失败、独立子项失败、目标未追平               | EventHub 记录对应身份、实际业务尝试、可再处理时间或隔离原因。Jobs 负责唤醒。重启 Job 不重置业务预算            |
| 已交接的扫描、索引等待、匹配复核                   | Subs 合并并推进匹配工作。Messaging 只保留自己的待投递依据，按需复读                                            |
| 组包、限流、外部受理不明                           | Messaging 管理重排与对账，DeliveryMan 执行供应商请求。不得重跑发布或匹配工作                                   |

已可靠记录的业务延期或失败不再作为整个 Job 的失败上抛。若分组提交后进程崩溃，下一次执行从未确认的工作继续。业务恢复不依赖某一条 Job 记录的保留期。

## 交接与运行

下图展示跨事务认领。短事务可在同一把行锁下从 pending 直接确认。

```text
pending --> claimed (generation G) --> completed
   ^                |
   |                +--> temporary error --> available_at
   |                +--> expired lease ----> reclaim G+1
   |                '--> terminal error ---> failed
   |                                           |
   +---------- authorized retry + audit -------+
```

1. Dispatcher 按持久标志找未交接事件，不按最大 ID 推进。并发事务可能先提交更大的 ID。按 Registry 和持久字段纯计算，不执行领域查询或范围展开。一次交接内按稳定顺序登记全部去向并确认来源，任何一步失败全部回滚。未知事件、缺失监听器要告警和隔离，不能当成零工作。交接完成只代表工作已登记。
2. Oban 负责调度、队列并发和进程异常重试。每个角色或分区合并唤醒，丢提示靠补扫恢复。一次唤醒可执行多个有限批次，达到条数或时间预算便让出资源。沿用 [InteractionConsume](../../../backend/api/lib/groupher_server/jobs/interaction_consume.ex) 的思路，不按事件与监听器的笛卡尔积创建 Job。
3. WorkItems 与 Progress 按稳定锁序有界领取，复用 SKIP LOCKED、条件更新和 RETURNING。冷热目标混合时保留最老等待年龄，限制每目标份额及单批耗时。
4. Runner 按 Registry 合同调用 handle 或 handle_batch。短事务可以在同一事务内锁定、写入和确认，失败自然回滚。若另开事务登记失败，须按原工作身份、预期状态版本及仍未完成条件更新，竞争失败则重读，不能覆盖其他执行者的成功或较新失败。无法证明时保留可恢复工作。
5. 跨事务执行持久化租约和领取代次，用数据库时间判断到期。确认、失败和延期均校验身份、当前状态、有效租约及代次。过期且尚未取得确认锁的 Worker 不得写入，重领后旧代次失效。Oban Job 身份不能替代逐项所有权。已知临时失败按业务预算有限退避并加抖动，永久错误或耗尽转为 failed。

## 两个不同的并发问题

### 同一个工作被重新领取

```text
A  claim G=1 ---- paused -------------------> confirm G=1   REJECT
B                  lease expired -> G=2 ---> confirm G=2   OK
```

租约与领取代次保护某一份工作。数据库业务写入应与确认同事务，失去执行权必须回滚。不能只在写入之后检查一个布尔标记。

### 不同工作更新同一目标

```text
Article revision 10   update ----- slow ----------------> stale write blocked
Article revision 11      delete --> remove + record 11
```

两个 WorkItem 都可能合法持有租约，代次不能防止旧事件覆盖新状态。按领域选择策略，不要求全局串行。

| 业务             | 顺序与确认规则                                                                                    |
| ---------------- | ------------------------------------------------------------------------------------------------- |
| 关注后立即取消   | 结合关系身份及有效状态，旧关注不能重新产生未撤销通知                                              |
| 互动统计         | 取得同目标发布锁后重读当前 Fact，保留已有发布保护、精确 WorkItem 和 revision                      |
| Analysis         | 按事实身份各自入账，以 occurred_at 归属日期，迟到变化按领域合同修正                               |
| 搜索、解绑、撤权 | 按文档或 Binding 校验版本和当前可见性，删除后拒绝旧更新复活。外部写入需版本保护或按目标串行并校验 |
| 社区订阅数       | 只统计关系的建立与解除。按有效变化去重或重算，改选项不能重复加一                                  |

### 合并期间又来了新变化

```text
time       requested     applied      worker
T1            10            8         claim, capture 10
T2            12            8         new requests
T3            12           10         confirm only through 10
T4            12           12         next run catches up
```

默认确认上限为 applied ≤ covered ≤ captured_requested ≤ current_requested。只有领域在确认锁下重新取得可验证的更高覆盖证明，才允许推进到该证明上限，且不超过 current_requested。新请求不能绕过退避或解除永久失败，除非领域明确证明旧失败已经被新状态替代。未追平保留最早等待时间并再次调度，不能依赖下一次用户操作。请求代次、认领代次、业务版本是三个不同字段。当前 [InteractionProgress](../../../backend/api/lib/groupher_server/cms/outbox/interaction_progress.ex) 的 Search 请求代次独立于统计版本。禁止用一条最新事件代替全部历史入账或首次命中。

## 定向工作的执行入口

EventHub 只传播已发生的事实，WorkItem 逐项确认，Progress 按目标追平。批量、分区、分组是执行策略。领域定向工作由领域持有意图与结果，Jobs / Oban 负责调度，不提供独立 enqueue、无事件 WorkItem 或通用领域 Runner 协议。

```text
CMS 正文 + 当前引用 + Event → 同事务提交
Dispatcher → 全部静态路由 + 源确认 → 原子提交
Messaging WorkItem → 依据 + 按需写入展示及未读增量 + 必要投递或复核意图 + WorkItem 确认 → 原子提交
Jobs / Oban → Messaging 复核并冻结尝试 → DeliveryMan → 供应商 → 领域确认或对账
```

可靠交接须同事务登记 Job 或证明持久意图可由补扫独立发现、幂等认领和恢复。只有内存唤醒或不可发现的意图不得确认。提交前失败由 EventHub 恢复，提交后供应商失败不重跑已完成的 WorkItem。调度重试不能绕过领域未知冻结与有效性检查。Subs 交接可恢复的范围扫描时同理。若 Progress 表示实际索引追平，单有意图不得推进 applied。

## 回调结果与事务边界

```text
Database group                       External channel
BEGIN                                persist delivery intent + key
  lock + validate claim              COMMIT
  apply domain writes                call provider with stable key
  confirm owned work                 persist confirmation / unknown
COMMIT                               reconcile before unsafe resend
```

| Registry 中的执行责任 | 确认边界                                                                                   |
| --------------------- | ------------------------------------------------------------------------------------------ |
| 普通本地写            | Runner 开事务，业务结果和待办确认一起提交                                                  |
| 独立分组              | 领域通过受控原语逐组锁定、写入、确认和提交，Runner 不再整批二次确认                        |
| 外部调用              | 约定为可靠交接的 WorkItem 只确认到上述事务边界。实际发送和结果归领域，网络调用不占消息事务 |
| Interaction 专用      | 已验证的领域实现持有事务，接受同一代次与覆盖测试                                           |

- 业务结果统一为 `{:ok, value}` / `{:error, reason}`。Runner 适配 Oban。单条、同事务整批、独立分组分别定义确认单位。整批成功须明确覆盖当前领取集合，整批失败回滚；独立组分别提交，失败组不能撤销已提交组。
- 数据库写与确认由一个明确的事务 owner 协调。可以由 Runner 包裹本地工作，或由现有领域事务调用受约束的确认原语。不能让 Listener 先提交非幂等增量，再由 Runner 开第二个事务标完成。跨库或跨事务场景需先证明业务唯一凭据和可恢复交接。
- 部分成功按工作身份回报 completed / retry / failed。例如 100 项中 97 项完成、2 项退避、1 项隔离，只重领未完成且可重试的两项。结果必须完整、不重叠、无越界，不能用列表位置对应。漏项、重复、过期代次和外来 ID 均拒绝错误确认，未确认工作可恢复。重试批次可以不同，不保存批次成员作为正确性依据。
- 外部请求原则上在短事务之外执行。已存在的外部 Search 文档键保护等特殊顺序约束单独验证，替代保护未证明前不可移除。网络超时不能推断对方未执行。供应商支持时携带稳定幂等键，否则用查询、对账或人工核实处理未知结果。不能承诺任意外部服务恰好执行一次。

## 未知结果与积压保护

外部已受理但响应丢失时，领域记录 unknown、稳定外部键及对账证据，不能按普通失败自动重发。支持查询时先核对。仅在幂等保障仍有效、原请求完全一致且授权仍成立时允许同键重试。查无记录不能解冻，人工处置遵守相同限制。未知项的对账与防重凭据禁止自动清理，示例见 [DeliveryMan](../../feature/messaging/roadmap/inbox-and-delivery.md)。

按监听器与分区监测最老等待、增长速率、失败放大、连接池等待和数据库空间。先限制故障目标和并发，隔离慢队列并保证健康角色继续工作。超过 E0 确认的资源界限时沿用领域准入保护，拒绝前台写入必须发生在事实提交前，不能提交后丢事件。恢复时有界追平并验证年龄下降。

## 部署、恢复和清理

```text
before release           switch boundary            after release
old registry ---------> drain / reconcile -------> new registry
pending source          verify counts + keys        new events only
claimed work            wait or recover             one active route
failed work             resolve or migrate          explicit retry owner
```

- 已交接事件以已登记工作为准，新增 Listener 不自动展开历史。仍未派发的事件要排空或按明确生效范围处理。对时间敏感的订阅同时检查事件发生时的资格与发送时的有效性。时间戳相同或精度不足时用稳定关系版本或明确切换点。切换下游存储也要盘点已交接未执行的 WorkItem。仅能按原身份在唯一目标合同下安全执行的工作允许续跑，其他项须先排空或隔离对账。无法保证业务结果时暂停切换。
- 新类型先部署可识别合同和处理者，所有执行节点就绪后才启用发布。路由不同的节点不可竞争同一批待派发来源。无法证明安全时暂停相关入口及领取，核对在途和失败记录再整体切换。模块改名保持 listener_key，语义改变先决定如何处置未结工作。无双写、双消费、旧接口转发或静默丢弃。
- Recovery 针对失败代次验证当前操作者授权、业务目标、有效期、替代状态、可重试原因，原子记录重投凭据、状态重置和唤醒。同一重投意图只生效一次。保留 Assets 的目标守卫、Review 的原请求检查及[人工恢复规则](../cms-outbox.md)。Query 区分仍需处理和已被新结果取代，权限由受控入口核验，具体判断由领域提供。
- 清理前核对源已交接、子工作和恢复依赖已结清、无活跃租约或未处置失败、超过恢复窗口、保留必要去重凭据。分批清理并验证不会误删积压、泄露已删除身份或复活已撤销效果。按流量、恢复期和成本确定保留期。长期活动、分析、审计和用户消息由相应领域维护。

## 执行隔离与范围交接

资源订阅与话题匹配分别分配 listener_key、批次上限、并发配额、重试和积压观测。保留普通检索与前台写入可用资源。E3 用慢监听器与健康监听器竞争，验证有界让出、健康角色持续推进。按 [Subs 混合负载](../../migrations/subs.md#匹配成本与隔离验收)实测后再决定是否拆池。

已确定且有界的目标可按持久键直接登记 WorkItem 子项。订阅者、动态授权名单等由领域 Listener 领取范围 WorkItem 后确定。需跨批展开时，领域在确认 WorkItem 的同一事务内保存范围身份、覆盖依据和可恢复扫描意图，由 Jobs 唤醒。Dispatcher 不查名单，EventHub 不接管领域扫描进度。

[Subs 分页扫描](../../feature/subs/roadmap/matching.md#多页候选与故障恢复)每批将游标与子工作原子提交，首次 Match 经 EventHub 交给 Messaging，按项防重、批量执行。来源的相关正式变化分别驱动新候选和[未完成依据恢复](../../feature/subs/roadmap/matching.md#新候选与旧资格恢复)，旧新范围均须覆盖。多目标展开时由领域在子项和游标中保留目标与范围，不能只按事件和条件去重。订阅、直接提醒及全局偏好变化另由 Messaging 可靠消费，按[重排合同](../../feature/messaging/roadmap/inbox-and-delivery.md#偏好变化与可靠重排)复读当前配置。过期代次不可推进，失败批次可恢复。扫描结束、全部交接和所有目标已应用分别核对。覆盖证明由领域提供，见 [Search 范围撤回](../../feature/search/roadmap/execution-and-indexing.md#文档与变更)。

## 用订阅需求反查边界

```text
T1 published ---- T2 user subscribes ---- T3 delayed matching  => skip old event
T1 matched   ---- T2 user cancels    ---- T3 scheduled email   => suppress send
Index-only: T1 published ---- T2 index behind    ---- T3 revision ready    => evaluate
```

社区内的 Resource Subscription 按资源事件匹配。Query Subscription 通过 Search.batch_match 直接评估当前规范文档。依赖索引的条件须等对应索引正式接管并验证追平。运行中索引未就绪不能解释为未命中，须有可恢复的等待或就绪信号。索引重建不能伪造发布。Subs 决定编辑首次命中、避免重复打扰，Messaging 合并同一用户的直接提及与订阅提醒。撤权后重查 Gate，失败关闭，不能发送私有内容。EventHub 不维护订阅规则、搜索表达式或跨模块依赖图。这些是接入场景，尚未实现的产品功能不作为 EventHub 交付前置。
