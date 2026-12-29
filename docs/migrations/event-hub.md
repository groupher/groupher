# EventHub 重构实施计划

> 状态：in-progress

[总体设计与领域接入](../architecture/roadmap/event-hub.md) · [运行与可靠性合同](../architecture/roadmap/event-hub-execution.md) · [迁移索引](README.md)

E0 代表合同和 E1 已在本地实施，详见[首批实施记录](#首批实施记录)。目标是每种业务变化只有一个可靠入口、每个下游只有一条有效消费路径，最终删除 CMS.Outbox 和重复实现。上线与生产验收分别记录。本文中的命令若标为规划，须在对应阶段实现后才能使用。

## 首批实施记录

基线 d311019a4，详见[模块指南](../architecture/event-hub/README.md)及[清单](event-hub-inventory.json)。首轮 v1 本地报告覆盖 29 条 Outbox 路由、53 条路径。基于 fbffa5c2c 的 v2 补登 Home 会话初始化及门面调用链，按调用名称检查同文件等量替换。复测覆盖 29 条路由、54 条路径，静态检测范围内漏登、未知、重复和未归属均为 0。命令调用链、领域清理期限和外部未知结果仍需逐项补证。

- E0.A 以 eb7ccd521 为集成基线，沿用 v2 清单结构。删除 Home 自动订阅、comment.created 父事件及三条评论与互动订阅路径。保留旧调用识别规则，便于发现回流。按调用报告覆盖 28 条路由和 49 条路径，漏登、未知、重复及未归属均为 0。11 完成 B2 固定对照，07 负责集成和在途盘点。详见 [S1.1 切换记录](subs-s1-1.md)。
- 根目录执行 pnpm report:event-hub 及 bun test scripts/report-event-hub.test.mjs，v2 报告测试 4 项通过。
- backend/api 执行 mix test test/groupher_server/event_hub_test.exs test/groupher_server/cms/outbox_event_owners_test.exs test/groupher_server/cms/outbox_dedupe_test.exs，12 项通过，14.2 秒。覆盖漏登、重复、异常验证器、未知类型、间接环路、派生终止及 JSON 往返。夹具与实际装配隔离。
- MIX_ENV=test mix event_hub.check 和 mix event_hub.list 核对当前构建，真实声明 0 项。MIX_ENV=test mix run --no-start 下启动 telemetry，监听 [:groupher_server, :repo, :query]。用 :timer.tc 分别测 Registry.current!/0 和 Registry.event(registry, "unknown", 1)，单次 92 和 3 微秒，当前进程 SQL 0 次。仅代表空装配和未知类型读取。
- 首批记录时 B0 原始复测待 11 完成。E0.A 及第二份基线由 07 负责。E0.B 逐目标记录现役调用与恢复缺口，见[定向清单及隔离验证](event-hub-e0-b.md)。E2 进展见下文，生产验收待定。

与 [Subs 实施计划](subs.md)共享 E0.A 自动订阅清理证据。主动关系与消息产品按 Subs 计划独立交付。

跨项目主责、依赖与证据以[实施总计划](interaction-search-eventhub.md#跨计划依赖表)为准。E0 盘点所有索引写入、文档键、待确认请求和周期性对账。

## 基线与顺序

讨论时工作区为 dev `5ef60b9a1`，本地记录的 origin/dev 为 `e8d375fb0`。后者另含 Interaction S1、S2 优化。E0 必须重新确认实际施工 SHA，不能用较旧检出的结果替代优化后的对照。现行入口见 [CMS Outbox](../architecture/cms-outbox.md)、[批量消费](../architecture/cms-outbox-batch-consumption.md)和 [Interaction](../feature/interaction/README.md)。

```text
E0 代表合同 → E1 声明 → E2 存储 → E3 执行 → E4 恢复 → E5 Accounts
E0.B 定向身份与恢复设计 ────────────────→ 对应领域接管前验证
B0 + 隐式来源清单 → E0.A / Subs S1.1 → 移除自动订阅后的对照

E5 → E6.2～4 按来源提供事实 ┬→ 通知、定向工作等各自验证与切换
                            └→ Search S2.3 隔离验证 → S2.4 → S4.1
Search S4.2 + E6.5 索引 + E7.3 冲突部分 → 联合切换
E6 对应交叉依赖 + Interaction 夹具与 SQL 对照 → E7 其余工作
E5～E7 全部完成 → E8
```

每阶段的完成条件包括本阶段表内验收、与上游合同一致、失败分支可复现、记录实际证据。基础设施验证用测试监听器或独立测试库，禁止对同一生产事实同时运行两套投递。在 E7 前不得删除 Interaction 仍依赖的共享设施。

## 复用、迁回与删除清单

这是已知范围的起点。E0 要补到每条事件、每个写入口、Worker 和每张持久表。表中“删除”指完成相应切换、排空和证据核对后的目标。

| 当前实现                                                                                                                                       | 保留或复用                                        | 迁移与删除条件                                                                                                        |
| ---------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| CMS.Events.Event / Handler / Helper                                                                                                            | 公共事件封装、handle 与 tagged tuple              | E1 定义 Event、Listener，E6 按真实调用迁回领域 helper，删除旧封装和手写 route                                         |
| CMS.Events.Notify                                                                                                                              | 通知生成、撤销及收件人规则                        | E0.A 已在本地移除自动订阅及其专属 Handler 和 Job，保留直接通知                                                        |
| Accounts.Fans.Effects / Accounts.Events.Notify / Jobs.AccountEvent                                                                             | 关注事实、通知和撤销、提交后缓存刷新              | E5 替换专用转发，保留必要领域读取，旧 Job 排空后删除                                                                  |
| CMS.Outbox.send / Event / Status / DedupeKey                                                                                                   | 事务检查、有效身份、版本、唯一冲突处理            | E2/E6 拆解到 Persist、Model 和 Const。去重维度归领域，删除旧入口与冗余状态字段                                        |
| WorkerRegistry / Dispatcher / ScheduleCheck / ScheduleConfig                                                                                   | 受控映射、补扫、唤醒、配置                        | E1～E4 统一到 Registry、Dispatcher 与 Jobs。E6/E7 移除旧映射及重复定时器                                              |
| Workflow 及 Article、Comment、Community、Docs、Ticket、Asset、Press、ArtimentReview、AdminRequest、ArticleCoAuthorRequest、MentionNotification | 业务检查点、外部目标保护、请求身份和副作用        | E6 将业务逻辑归还 owner，事件消费由 Runner 协调，定向任务由领域与 Jobs 执行，删除按模块手写 perform 路由              |
| Retry / ManualRetry / Recovery / Diagnostics                                                                                                   | 退避、授权、重投凭据、替代判断、只读失败查询      | E4/E6 工作状态归 WorkItems / Progress，受权重投归 Recovery，查询归 Query，领域校验保留。退役旧维护 API 及重复状态机   |
| InteractionEvent / Interactions.Events                                                                                                         | Fact、Receipt、稳定身份、绑定和作者快照、准入保护 | E7 统一协议，允许保留专用源表和 SQL。禁止双写通用表                                                                   |
| InteractionDispatcher / InteractionQueue / InteractionConsumer                                                                                 | 有界交接、集合领取、独立资源、有限批次            | E3/E7 保留有界执行，调度与并发交给 Jobs / Oban。派发只用稳定字段，批量 Ticket 判断、统计保护留在 Interaction Listener |
| ConsumerTodo / ConsumerProgress / InteractionProgress                                                                                          | 精确待办、合并进度、代次、最早等待时间            | E2/E7 统一逻辑合同；物理合表须有实测依据，拒绝重复状态机                                                              |
| InteractionRecovery / InteractionRetention                                                                                                     | 安全重投、清理窗口、身份擦除                      | E4/E7 归入统一机制，领域检查保留，删除旧独立入口                                                                      |
| Jobs.CMSOutbox\* / InteractionDispatch / InteractionConsume                                                                                    | Jobs 根门面、Oban、队列隔离、唤醒去重             | 换成公共唤醒，独立连接池、限流或专用 Worker 按测量保留。普通定时清理不迁                                              |

最终删除 `cms/outbox/`，领域可保留名为 Events 的声明模块。历史 migration 保持可重放，废表和字段通过独立的新迁移清理。对保留的专用实现逐项记录原因、共用的合同测试和维护 owner。

## E0 盘点、报告与可比基线

Scenarios 见[E0.A 与 Subs S1.1 共验](business-scenarios.md#互动与基线)。

**前置** 确认分支、SHA、工作区补丁、数据库版本和可用的 Interaction S1/S2 证据。先读[验收指南](../infra/tooling/validation.md)、[业务场景](../infra/tooling/acceptance/scenarios.md)及[后端 SQL 验收](../../.agents/skills/backend-sql-performance/SKILL.md)。

| 任务              | 产出和验收                                                                                                                                                                                                                                  |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| E0.1 盘点全部路径 | 从真实命令、Effects、事件定义、直接 Job、定时补偿、维护入口和读取方双向核对。在清单中逐行登记来源、触发条件、事务、operation_ref、幂等键、payload、表和索引、接收方、队列、确认、恢复、保留期、测试、去向与批次。检查不含 Events 名称的路径 |
| E0.2 只报告       | 规划 `pnpm report:event-hub` 及机器可读清单。分类为复用、合并、删除、专用保留。列出漏登、未知、重复链路和未归属写入口。用已知正反例核对误报和漏报，报告不阻断 CI                                                                            |
| E0.3 建立对照     | 固定请求、身份、时间窗口、数据规模、冷热比例、并发、资源、迁移版本、队列配置和故障注入点。记录前台、后台与排空的 SQL 和时延，保存原始结果及重跑命令。注册缺失场景，先报告再确认预算                                                         |
| E0.4 锁定决策     | 标明每条工作走事实发布、定向可靠执行或普通 Jobs。决定身份维度与传递、payload 类型范围、直接工作恢复依据、存储候选和清理窗口。领域持有定向意图，Jobs 调度，无 EventHub enqueue                                                               |

### E0 补充放行项

- **E0.A 独立产品修正**。按[总计划 B0](interaction-search-eventhub.md#b0-复测)用修正计时后的原始 Interaction S2 工作负载先留证，再与 Subs S1.1 一次性移除 Home 会话、评论和互动的自动订阅、专属 Job 与批量入口，按授权清点并处置在途工作。验收主动订阅、回复与点赞通知、头像和统计，不导入历史关系。复跑同负载记录第二份基线。后续框架收益以第二份为对照，原始基线仍用于核对整体成本。
- **[E0.B 定向执行和身份](event-hub-e0-b.md)**。用 Asset、Press、CDN、Review、Email 分别走通持久意图、稳定工作键、认领、故障恢复和人工重投设计。每类登记关系实例、事务 owner、历史资格依据、最长重试期、源保留期、长期去重依据与超期行为。记录当前静态检查和清理依赖。未证明可恢复的工作不得切换。

**出口** 交付带版本的清单、报告、可复现基线、按批次的删除目标和未决项 owner。未知路径必须说明如何补证，涉及该路径的切换不得提前开始。不能把讨论时抽样当作 E0 完成。

## E1 声明与登记

Scenarios 见[E1～E4 逐批原生验收](business-scenarios.md#事件与真实来源)。

**前置** E0 已覆盖普通发布、关注、互动、外部目标等代表合同，已选定元数据传递和字段校验方式。E1 不等 E0.A 或全部盘点结束。B0 先于影响对照负载的实际切换，相关业务须在接管前完成 E0.B 的验证。

| 任务            | 产出和验收                                                                                                                                                                                                                                     |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| E1.1 单一 use   | 实现 event、listen、key、Listener、Meta 和只读合同。纯发布、纯监听、混合、多个函数子句均编译成功。逐条覆盖[声明约束](../architecture/roadmap/event-hub.md)的非法示例                                                                           |
| E1.2 注册和解析 | 应用静态登记，建立 type 与 listener_key 两个索引。四种回调组合推导正确，未登记、重复、未知版本和监听类型不被静默接受。验证新增监听器无需改 EventHub 核心                                                                                       |
| E1.3 开发工具   | 规划 `mix event_hub.check`、`mix event_hub.list`，支持按 --event、--listener 筛选。CLI 和[观测专题](../architecture/roadmap/event-hub-observability.md)共用结构化 Registry，校验实例和构建版本。输出与声明一致，不依赖业务数据库或启动执行队列 |

E1.4 交付可直接编译的纯发布、纯监听和混合模块样例。Registry 必须在执行前解析事务责任；测试数据库批量与外发批量使用不同事务边界。检查直接来源关联、已知循环终止和无变化不发事件。

**出口** 通过编译正反例、注册快照和 payload 往返测试。固定单条及批量输入、返回类型、合并目标键规范、错误分类与事务 owner。无需提前发布真实事件。

## E2 事实与工作持久化

E2.1 已通过本地独立库演练，见[持久化记录](evidence/event-hub-e2-1.md)。[E2.2 工作与进度](evidence/event-hub-e2-2.md)已完成迁移演练、锁等待复验及单次 SQL 采样。[E2.3 SQL 对照与 E2.4 保留夹具](evidence/event-hub-e2-3.md)已核对 10 与 100 项的热点、冷目标和混合批次。100 项互动交接现行 6 条 SQL，通用逐事件夹具 1000 条，另有一次扫描。保留 Interaction 结构化源和专用批量 SQL。独占计时、锁等待分布及长周期保留仍待验证。

**前置** E1 合同稳定；E0 给出去重身份、保留期和物理存储候选。涉及表变更先按项目迁移流程排演。

| 任务          | 产出和验收                                                                                                                                 |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| E2.1 Persist  | 事务内写 Event 和待派发意图，拒绝事务外、非法 payload 和冲突身份。回滚无残留，重复命令不重复发布，同一操作多事件不互相吞掉                 |
| E2.2 工作模型 | 落实 WorkItem 子项唯一约束、Progress 目标唯一键、到期与待派发索引、UTC 时间和枚举一致性。并发重复插入只有一份工作，不同 Binding 不误合并   |
| E2.3 SQL 对照 | 比较普通与 Interaction 两类写入、待办扫描和目标合并的实际 SQL、执行计划和锁。增加监听器不增加前台逐项登记；未验证前不改 Interaction 热路径 |

E2.4 用持久化夹具验证已知目标键、动态范围键、实际路由记录、派发失败、首次等待、部分推进、失败代次与保留范围均可表达。按[查询证据](../architecture/roadmap/event-hub-execution.md#查询证据与执行信号)区分目标独立重建与仍依赖源的两种情形。真实派发在 E3 验证，清理后重提在 E4 验证。

**出口** 提交 DDL 排演、并发和事务测试证据。公共 Meta 能表达 Interaction 的子变化及真实日期，事件与业务事实同成同败。

## E3 分发、领取和执行

本地 E3.1 已验证普通事件批量交接，详见[模块指南](../architecture/event-hub/README.md#普通批量交接)。1、10、100 条同目标来源均执行 4 条业务 SQL。99 条有效来源和 1 条坏来源分轮交接，双连接锁等待、超时回滚和提交后派发信号已复验。

E3.2 与 E3.3 已验证[集合领取、Runner 与有限唤醒](../architecture/event-hub/README.md#集合领取与执行)。100 项夹具执行 7 条业务 SQL，可靠处置后 Job 返回成功。执行中租约过期时业务写入与确认一同回滚。[独占成本对照](evidence/event-hub-e3-cost.md)记录普通夹具的短事务、持久租约、热点与锁等待。测试装配已验证分组恢复、热点让位、慢角色隔离、补扫和 Oban 入队。真实业务计时和多节点调度待验。当前装配仍为空，真实来源接管按后续批次执行。

**前置** E2 模型和查询计划通过；备妥双节点、热点目标、部分失败、外部调用替身。

| 任务                              | 产出和验收                                                                                                                                                                                                                                     |
| --------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| E3.1 Dispatcher                   | 静态纯路由，禁止领域 I/O。已知有界目标按稳定键拆项，动态名单只登记范围 WorkItem。全部交接与源确认同事务。验证非法 merge_key 整事件回滚、Listener 业务失败不阻断已交接的其他去向。模拟交接中途失败、反序提交 ID、重复唤醒和丢失提示，均不漏不重 |
| E3.2 WorkItems / Progress 与 Jobs | 集合领取、跨事务租约和代次、固定锁顺序、有限 Job、退避与公平性。双 Worker 无重复有效确认；过期认领不能覆盖新结果；冷热混合仍能推进                                                                                                             |
| E3.3 Runner                       | 单条、批量、整批回滚、分组提交、部分结果校验。注入 97 成功、2 重试、1 失败，只有两项自动重试。外来、漏报、重复 ID 和过期结果不得确认                                                                                                           |
| E3.4 并发和恢复边界               | 复现旧更新晚于删除、同目标多 Worker、进度 10 处理期间推进到 12、业务落库后进程退出。最后一次写入后不靠新增流量也能追平，业务入账只有一次                                                                                                       |

按[执行与恢复责任](../architecture/roadmap/event-hub-execution.md#执行与恢复责任)核对实际 Job 次数和业务尝试次数。E2.3 对照短事务锁定至确认与持久租约两种成本，按锁等待、写入量和尾延迟选择。E3.2 验证 A 回滚、B 完成、A 补记失败时 B 保持完成。跨事务另验过期接管。E3.3 中两项延期、一项隔离均已可靠登记时 Job 成功结束。处置结果写不进去时由 Oban 恢复，已提交的组不重做。

E3.5 验证提交后信号不计回滚与幂等重放，批次与子项分开，停用采集仍能执行和排空。依照[执行隔离合同](../architecture/roadmap/event-hub-execution.md#执行隔离与范围交接)用测试监听器验证并发与慢任务隔离，不等待 Subs 上线。混合 99 条合法事件与 1 条永久非法事件。99 条各自完整交接，坏项单独可查询、可恢复、无半份去向。模拟数据库整体中断不得误隔离正常数据。领取到 10 后请求推进到 12，缺额外证明时确认上限仍为 10；新请求不得绕过退避或自动解除永久失败。

**出口** 按[执行合同](../architecture/roadmap/event-hub-execution.md)验证独立进度、组内事务、外部不确定结果、SQL 次数和 Job 数量。不因一个失败 Listener 重新运行已经完成的监听器。

## E4 恢复、清理与只读查询

本地[审计与回档记录](evidence/event-hub-e4-recovery.md)覆盖双唯一约束、空库往返、含数据恢复和受控重投。测试装配已验证恢复、清理、状态查询、双 Worker、未知冻结和范围分页中断。清理与同键重提通过双连接锁等待验证，退役凭据阻止过期事实复活。默认拒绝未经授权的管理操作。真实 owner 的权限重验、消费和保留策略及供应商对账仍需各领域接入验证。

**前置** E3 提供可靠执行身份和故障注入点；列出各领域的重试资格、授权、失败代次和数据保留依赖。

| 任务          | 产出和验收                                                                                                                                                                                                                                                      |
| ------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| E4.1 Recovery | 核心交付包括人工处置演练，只有可视化恢复入口后置。丢唤醒补扫、到期回收、耗尽隔离、定向重投和审计。同代次重复重投幂等，拒绝越权、已被替代和过期目标。429 遵守等待，永久拒绝不自动重发                                                                            |
| E4.2 清理     | 按[跨模块清理边界](interaction-search-eventhub.md#跨模块清理边界)分批删除符合条件的数据。保留积压、活跃租约、独立失败和恢复凭据。覆盖独立重建和依赖源两种路径。删除过期 Event 后重提同一变化须按原凭据返回或拒绝超期操作，不重复入账，匿名化后不恢复私密数据    |
| E4.3 Query    | 规划 `mix event_hub.status`，支持 --listener、--failed。与 UI 复用结构化 Query。按工作单位核对分类、截断、等待、失败、覆盖与清理前后证据。更换 Registry 后不能反推旧路由，缺证据返回无法判断。使用有界查询及权限检查，不泄露 payload、不唤醒 Worker、不改变状态 |

E4.4 用领域夹具在确认范围 WorkItem 前后及分页中途杀进程，验证回滚后重领、交接后由 Jobs 恢复、旧代次不能推进、已交接项不重复。按[分来源诊断](../architecture/roadmap/event-hub-observability.md)区分交接与扫描完成，真实 Subs 扫描在 S2 复验，不等待 UI。

演练外部受理后确认丢失、长期积压、清理与人工恢复并发。未知结果不得盲重发或清理，验证受限准入、健康角色继续推进和解除保护后排空。

**出口** Dispatcher 停止、连接中断、Worker 崩溃、持续外部失败和重启恢复演练通过。记录积压、追平、隔离及人工处置证据，三条 Mix 命令保持只读。

## E5 Accounts 首条真实链路

[关注事务事实](evidence/accounts-follow-facts.md)记录实例来源、写入锁序和当前单路投递边界。统一消息事务可用后再接管登记及消费。

Scenarios 见[E5 首条真实异步链路及存储切换复跑](business-scenarios.md#事件与真实来源)。

**前置** E4 通过，旧 AccountEvent 队列、消息去重和撤销语义可核对。确认新旧节点的切换边界。

```text
Follow / Unfollow --> Fact + Event --> Messaging listener --> inbox / unread
                             |
                       no direct Notify
```

- **E5.1** 从 [Follow](../../backend/api/lib/groupher_server/accounts/fans/commands/follow.ex) 与 [Fans.Effects](../../backend/api/lib/groupher_server/accounts/fans/effects.ex) 迁移关注和取消关注。保留提交后资料刷新、必要的当前用户读取及撤销语义。
- **E5.2** 验证已知关注目标无动态扫描。通过[真实 GraphQL 入口](../../backend/api/test/groupher_server_web/mutation/accounts/fans_test.exs)核对收件人消息列表、未读摘要及持久化结果。覆盖回滚、重放、快速关注再取消、取消后重新关注及乱序执行。
- **E5.3** 排空并移除旧 Job 路由和 Accounts.Events 手写分发。检查不存在新旧两次发送。

E5.4 核对 [关系写入](../../backend/api/lib/groupher_server/accounts/fans/persist.ex)和[取消命令](../../backend/api/lib/groupher_server/accounts/fans/commands/unfollow.ex)，将关系实例及 operation_ref 传到通知。按 B 创建、A 撤销、A 创建的顺序消费，最终只保留 B。保留原事务中的成就更新。与 [Messaging MSG4.1](messaging.md)共用证据。

**出口** 正常、反向和故障路径均可关联到事件及具体接收者；旧结果不复活，已读和未读准确。EventHub 无 CMS 业务依赖。若 E5 先使用当前消息事务，本批仅证明传输和该事务的业务结果。在 [MSG2/3 统一切换](messaging.md#统一存储切换)演练旧 WorkItem 迟到并复跑 E5.2、E5.4，另签目标存储验收。

## E6 普通 CMS 迁移

Scenarios 见[E6 来源与 MG3 联验](business-scenarios.md#内容关系与直接提醒)、[定向工作与资源联验](business-scenarios.md#事件与真实来源)。

**前置** E5 证明跨 Context 接入。E6.1 是涉及定向工作的前置。E6.2～4 按来源提供可验证的事实，逐项登记产生事实的事务、各消费效果、唯一执行方、接管时机与停用证据。编号不要求所有效果串行完成。

拟支持订阅的来源定稿前，与 [Subs S1.2](subs.md#s1-停止自动订阅与固定选项)确认该来源的发生身份、业务范围和规则、渠道及必要授权的生效证据。同时约定跨版本归因所需的原触发、边界和输入变化证明，多目标事件保留完整目标与范围键，来源方为各独立触发提供稳定发生身份，重放不变，不能共用父级事件 ID。CMS 捕获约定依据，Dispatcher 不查规则。不依赖订阅 UI、匹配引擎或其他来源。

| 批次            | 工作                                                                                                     | 必须验证                                                                                                                                                                                                                                                                |
| --------------- | -------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| E6.1 定向工作   | 验证领域意图与 Jobs 调度同事务或可补扫，提交前后分别杀进程                                               | 意图不可发现时禁止确认；已交接后供应商故障不重跑 WorkItem，丢唤醒可追平，恢复凭据未丢失                                                                                                                                                                                 |
| E6.2 社区与资源 | Community、Docs、Ticket、Asset 的事件和独立效果                                                          | 多 Binding、删除及撤权；Asset provider 原目标、run/step 和当前租约守卫有效                                                                                                                                                                                              |
| E6.3 请求与通知 | AdminRequest、ArticleCoAuthorRequest、ArtimentReview，核对 MentionNotification 与 E6.4 的交接点          | 直接提及只在 MG3 对应来源切换一次。过期、撤回、被替代、重复审核、授权、收件人去重与未读一致，确认后不恢复私密 payload                                                                                                                                                   |
| E6.4 文章及评论 | 与 [MG3](mentions.md) 和 MSG4.2 联验 Article、Comment 的首发快照、审核、Ticket、连续提及、贡献和缓存链路 | [PostCreated](../../backend/api/lib/groupher_server/cms/comments/post_created.ex) 的投影检查点与子工作一起提交。按 S1.2 固定可订阅变更的旧新影响键与发生证据。Subs 接入时复跑首次 Match 二次交接、暂停范围扫描及停流补扫。贡献按原日期一次入账，Ticket 能识别未交接来源 |
| E6.5 外部执行   | Search、Press、CDN、缓存及 E0 发现的 Webhook 等目标                                                      | 版本、目标和清除范围准确；429、超时、非成功响应、限流和未知结果按合同处理。验证外部实际结果                                                                                                                                                                             |

E6.2、E6.4 能在隔离环境用真实事务验证后，Search 即可执行 S2.3。来源可验证不代表已切生产流量。Search 正式接管按 [S4.2 联合切换](interaction-search-eventhub.md#search-联合切换)进行，仅提前处理 E7.3 冲突的索引部分。接管前保留原有唯一索引路径、对账与文档键保护。若同一入口无法分开切换，保留原路径至同窗切换，禁止双发。独立的 Press、CDN、缓存不等排名决策。

E6.6 按每个 owner 同批切换已有 Credo、依赖与模块边界检查，旧入口删一条、旧豁免撤一条。核对 E0.A 后没有新增自动订阅来源。E8 仅做全局查漏与最终严格检查。

**出口** 每个 owner 的旧入口、Workflow 与 Worker 有去向和证据，未被 Interaction 使用的旧实现已删除。自动订阅修正独立测量，不能把少做业务工作算作框架提速。不得将新的 Subs 产品实现作为本批前置。

## E7 Interaction 统一与 SQL 验收

Scenarios 见[E7 分组接管与 SQL 复跑](business-scenarios.md#事件与真实来源)。

**前置** E0 可比基线、E3 并发合同、E4 恢复和本组依赖的 E6 能力已通过。与 Search 同窗的索引部分按上节先验必要的交接、确认和恢复，不等 E6 全部退出。重新核对施工版本是否包含 Interaction S2 的 SQL、竞争、合批和分析修复隔离改动。

- **E7.1** 接入事件与监听协议。核对每个目标、互动类型、动作、Ticket 来源对应的去向。Fact、事件、Receipt 同事务，无变化和重放不新建事件。
- **E7.2** 提取交接、领取、确认、恢复、重投和清理。保留独立连接池、准入保护、领取代次、分区公平性与批量 SQL。验证双 Dispatcher、反序提交、最后一次撤赞、锁冲突及崩溃恢复。
- **E7.3** 分组迁移 Stats / Preview、Search / Cache、Analysis、Ticket 与修复、Achievement、Notification。每组比对待办、业务表、公开结果和独立失败恢复。保留统计发布保护、Search 独立代次、原发生日期及检查点修复隔离。
- **E7.4** 最后比较存储选择。通用表、专用结构化存储按同负载实测。只有证明收益并满足预算才合表；保留专用实现需提供原因、性能数据和公共合同测试。一次变化禁止两份源事件。

E7.5 追加四组对照。固定相同事件增加监听器，记录前台写入与后台展开成本；固定事件数改变目标集中度，量化合并率与锁竞争；单个监听器持续失败时测健康角色延迟；持续运行跨过实际清理窗口，同时人工重试，比较表和索引增长、WAL、执行计划、锁等待与前台尾延迟。

**出口** 通过下方性能矩阵及 E0 确认的预算，无重复消息、计数漂移、旧版本覆盖或新积压。已有缺口与新回退分别报告。不能只凭功能测试宣布性能通过。

## E8 删除旧实现与严格检查

Scenarios 见[E8 删除后回归](business-scenarios.md#清理与最终复跑)。

**前置** E5～E7 完成，所有入口、在途任务、失败记录、数据库依赖与专用保留项有处置证据。

- **E8.1** 删除 cms/outbox/、专用 emit 路由、重复 Handler / Worker / 定时器和状态机。再核对调用方、应用启动、队列配置、管理入口、种子、测试、部署脚本及维护命令。废表删除前做迁移排演和恢复演练。
- **E8.2** 以 E0 清单重新生成报告。更新 pnpm check:backend-context-v2、Credo 及依赖规则。先核对误报再启用严格检查，覆盖漏登、重复路径、绕过确认、领域直接写 EventHub 表、命令内不可回滚副作用。用违规样例证明检查能拦截。
- **E8.3** 更新架构、模块 README、当前调用示例、诊断手册和旧文档状态。记录变更动机、影响、风险、处置、剩余缺口、测试与上线证据。

**出口** 无未归属路径、旧接口别名、双写、双消费、无用定时器或重复框架。只保留有证据的专用实现。现行文档能独立指导发布、排查和恢复。代码合入与生产验收分别签收。

## 每批切换与停止条件

空库首次启用不迁入旧任务或业务数据。下列在途步骤适用于新环境开始写入后的分批切换及隔离演练，空队列只需验证无冲突生产者与消费者。

```text
inventory --> fence writes --> drain / reconcile --> switch one route
                   |                   |                    |
                   |                   v                    v
                   |            unresolved work?       canary + verify
                   |                   |                    |
                   +<------ STOP ------+             resume or isolate
```

1. 按领域和事件列出旧入口、执行节点、定时器、监听器清单、数据库版本、待派发、租约、失败与恢复凭据，记录每项稳定身份和前后计数。演练发布中断，准备可一致恢复的代码与数据库版本。
2. 新合同先就绪再启用。按范围暂停产生旧工作和冲突的领取者。对目标环境启用后产生的在途工作排空或对账，保留原身份、发生时间、进度、重试代次和去重凭据。明确失效的自动订阅工作单独终止并留证。不得把未确认的外部结果当成失败直接重放。
3. 待派发归属不清、存在活跃旧 Worker、记录对不上或混合版本路由不一致时停止。切换后仅一个入口可写、一个有效路由可交接。用一条真实操作关联源事件、所有去向、最终用户结果和队列排空，核对无漏项后恢复流量。
4. 切换前失败可撤销未启用的部署并维持原路径。已有新写入后出现漏投、重复、权限错误、持续积压或预算回退时，先暂停受影响入口和监听器，保留现场，优先前向修复并核对业务凭据。仅在证明新数据和外部结果可完整对账、代码与库可一致恢复后整体回退。禁止直接回滚二进制、清空队列、双跑补偿或向运行时代码增加兼容分支。

每批保存以下证据，标记为未执行、通过、部分通过或失败。缺失样本不能计入通过。

```text
batch / owner / base SHA / candidate SHA / schema / environment
event type / producer / operation_ref / event_id / listener_key / target
source count / expected work / confirmed / pending / failed / superseded
entry test / recipient read / fault injection / recovery / SQL / raw evidence
retired paths / retained exceptions / release state / remaining risks
```

## 性能与回归矩阵

按[场景验收指南](../infra/tooling/acceptance/scenarios.md)固定相同数据、硬件、连接池、队列、负载、请求字段、起止时钟与排空定义。前后对照记录有效变化率、重复操作占比和采样间隔。先报告可比性，再冻结数字预算；无可比证据要补测。

| 维度     | 场景与观测                                                                                                               | 失败信号                                                         |
| -------- | ------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------- |
| 前台     | 首次操作、同命令重放、无变化、单热点与混合热点。分别记录请求、业务事务、SQL 次数和耗时、锁与连接池等待、p50/p95/p99      | 监听器增加导致前台逐项写入；重复事件；超过已核准预算             |
| 后台     | 单监听器、多监听器、固定速率、开放压力。记录每有效变化的 SQL 和 Job 成本、批次、合并率、执行计划、队列最老年龄和排空时间 | 逐行认领、N+1、积压持续增长、冷目标饥饿                          |
| 用户结果 | 比对 Fact、Receipt、公开统计、头像、搜索版本、缓存、收件人消息和未读。测实际发布时间及尾延迟                             | 看似队列清空但结果过旧、错投、重复、漏撤销                       |
| 故障     | 双节点、Dispatcher 停止、领取后退出、数据库断连、单监听器长期失败、外部发送后失联、重启追平                              | 失去执行权仍提交、依赖新流量才恢复、无关角色停止、未知结果盲重发 |

历史参照来自本地 Git 对象 `e8d375fb0:docs/feature/interaction/roadmap/interaction-s2-consumption.md`，可用 `git show` 读取。Interaction S2 在 12/2 资源下，约 50、94.99、111.54 次有效变化/秒的各单个 300 秒窗口通过已观测 Todo 年龄、排空和一致性检查。开放 172.44/s 时持续积压，正常追平失败，重启后恢复。混合热点 p99 达标而 p95 上界仍略超 1 秒。采样存在间隔，历史结论为部分通过，不能作为容量上限或 SLA。复测既有缺口，标出本次变更造成的差异。

### 现有测试起点

- 普通路径从[事件去重](../../backend/api/test/groupher_server/cms/outbox_dedupe_test.exs)、[分发](../../backend/api/test/groupher_server/cms/outbox_dispatcher_test.exs)、[恢复并发](../../backend/api/test/groupher_server/cms/outbox_recovery_concurrency_test.exs)和[领域恢复安全](../../backend/api/test/groupher_server/cms/outbox_owner_recovery_safety_test.exs)提取合同断言。
- 互动从[中断恢复](../../backend/api/test/performance/interaction_a0/outage_recovery_test.exs)、[公平性](../../backend/api/test/performance/interaction_a0/fairness_recovery_test.exs)、[领域隔离](../../backend/api/test/performance/interaction_a0/domain_recovery_test.exs)和[恢复安全](../../backend/api/test/groupher_server/cms/interactions/recovery_safety_test.exs)起步。E0 核对施工版本的 Interaction S1/S2 用例，不能用旧用例替代优化后的验收。
- 按批执行受影响入口、消费和恢复测试。新旧路径用相同输入分别跑在独立测试环境，切勿对真实外部系统重复发送。删除旧文件前迁移有效断言并更新本文链接。
