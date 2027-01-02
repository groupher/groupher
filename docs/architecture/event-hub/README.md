# EventHub 声明与登记

> 状态：current

应用按启动范围选择交付方。直接提及开启后，评论、文章发布和编辑使用 EventHub 监听器。未开启订阅时 Post 首发保留独立 P1 原证，交付由 article_first_mention 监听。订阅开启后新 P1 使用订阅装配，原 P1 的撤销仍核验原证。关闭范围时使用 [CMS Outbox](../cms-outbox.md) 等原传输。互动保留[专用批量消费](../cms-outbox-batch-consumption.md)。详见[实施计划](../../migrations/event-hub.md)、[运行合同](../roadmap/event-hub-execution.md)和[观测设计](../roadmap/event-hub-observability.md)。

## 读取声明

[声明入口](../../../backend/api/lib/groupher_server/event_hub.ex)通过单次 use 导入 event/2 和 listen/1。事件名称与监听键使用小写原子。声明 required 和 optional 字段，版本默认 1。监听模块设置 key，在处理函数前列出监听类型。纯发布模块只声明事件。编译后通过 `__event_hub__/0` 读取合同。

[Registry](../../../backend/api/lib/groupher_server/event_hub/registry.ex)的静态装配含模块、执行责任、无监听用途及已知派生边。应用启动校验静态装配。检查命令和原生测试另按应用模块清单核对漏登。调用方可复用一次装配结果，通过 event/3 和 listener/2 查询原子或字符串名称。未知名称、未知版本和缺失执行责任均失败。派生报告列出参与环路的边，领域负责无变化时停止。

在 backend/api 运行以下命令。CLI 只加载当前构建，实例为当前节点名，构建标识由应用版本和装配模块摘要组成。用 --instance 和 --build 核对预期身份，--event 和 --listener 筛选当前路由。CLI 只显示声明与字段名。历史交接证据用 Query.inspect_event/2 查询。

```sh
MIX_ENV=test mix event_hub.check
MIX_ENV=test mix event_hub.list
mix test test/groupher_server/event_hub_test.exs
```

## 代表合同

[原生夹具](../../../backend/api/test/groupher_server/event_hub_test.exs)含纯发布、纯监听及混合模块。以下身份用于验证声明。实际字段和关系实例由各领域接管前核定。

| 事实       | 身份和边界                                                        | 监听与责任                                                                        |
| ---------- | ----------------------------------------------------------------- | --------------------------------------------------------------------------------- |
| 发布       | article、binding、revision 标识变化，首发依据须绑定原发生         | search 按文章和绑定合并，batch，handoff 确认到可靠交接                            |
| 关注及撤销 | actor、recipient、relationship 加变化类型，撤销只作用于原关系实例 | notices 每项处理，runner 同事务确认                                               |
| 互动       | fact、action、binding，保留每次增减                               | stats 批量处理精确工作，grouped 逐组确认                                          |
| 资源删除   | asset、provider、storage_key，固定目标                            | cleanup 按目标合并，每项处理本地检查，runner 确认。供应商执行及未知结果归资源领域 |

[Event](../../../backend/api/lib/groupher_server/event_hub/event.ex)提供当前回调元数据。[Meta](../../../backend/api/lib/groupher_server/event_hub/meta.ex)派生时继承 operation_ref，记录直接父事件。发生时间按 UTC 传递。调用方按变化提供 suboperation_ref，独立事实不能只凭操作身份去重。

[Payload](../../../backend/api/lib/groupher_server/event_hub/payload.ex)从已解码 JSON 对象恢复声明键，校验版本、必填、额外字段和标量范围。当前支持 UTF-8 字符串、64 位整数和布尔值。领域验证器须明确返回 true，并负责类型、长度及枚举。互动夹具的 256 字节上限只用于样例。复合字段另按领域合同评审。

[Listener](../../../backend/api/lib/groupher_server/event_hub/listener.ex)以 handle/2 或 handle_batch/1 推导单条或批量。只有 merge_key/1 才使用 Progress。目标键由类型及 1 至 8 个有序维度组成，维度为正整数或最长 128 字节的非空字符串。这是首批选定的规范，接入前须核对真实键。单项成功返回 completed 或 covered 代次，失败分 retry 与 failed。批次逐项回报身份、领取代次和结果，整批错误须回滚。E3 负责覆盖检查和确认，恢复见下文。interaction 预留给专用事务。

## 事务内登记

[持久化入口](../../../backend/api/lib/groupher_server/event_hub/persist.ex)使用已装配的 Registry。领域声明 identity 指定必填业务键，compare 指定额外不可变字段，validator 指向本模块的单参数校验函数。需要子变化身份时声明 require_suboperation。省略持久化策略的声明只支持登记查询。事件名及字段名最长 128 字节，字段最多 64 个，JSON 编码上限 16 KiB。

领域在 Repo.transact_result 的事实事务中调用 `EventHub.persist(registry, type, version, payload, meta)`，传递原操作 UUID 和 UTC 秒精度的原发生时间。调用方必须传播错误。重复登记返回首次事实，关键字段、版本或原发生时间冲突时回滚。待派发意图随事件同一行保存。

[合成测试](../../../backend/api/test/groupher_server/event_hub_persist_test.exs)展示发布、关系、互动和资源实例。见 [E2.1 演练记录](../../migrations/evidence/event-hub-e2-1.md)。真实来源另行接入。

事实事务所有者使用 `EventHub.transact/1` 时，开启 event_hub_signals 可在提交后发送 `[:groupher_server, :event_hub, :publish]`。仅统计本次实际插入的事件，重放和回滚不计。已有事务内部调用 persist 仍由该外层所有者负责提交，不能嵌套调用 transact。

## 工作和目标进度

[交接入口](../../../backend/api/lib/groupher_server/event_hub/handoff.ex)在单事件事务内校验发布时的预期路由，写入独立工作和目标请求，再保存实际去向。已确认来源重放只读取首次交接凭据。缺失监听器和未知合同隔离，明确登记无监听用途时可记录零去向。

[WorkItems](../../../backend/api/lib/groupher_server/event_hub/work_items.ex)按监听键、事件及子项区分固定工作、已知目标和动态范围。[Progress](../../../backend/api/lib/groupher_server/event_hub/progress.ex)按监听键与规范目标合并请求，领取时捕获确认上限。确认和失败先取得行锁，再校验数据库时钟和领取代次。部分推进保留最早等待，追平才清空。

[E2.2 演练记录](../../migrations/evidence/event-hub-e2-2.md)记录锁等待复验和单次 SQL 采样。

## 正式声明和受控装配

启动时 [Registry](../../../backend/api/lib/groupher_server/event_hub/registry.ex) 校验非测试声明，固定激活范围和构建摘要。生产默认关闭，显式设置 `EVENT_HUB_LIVE_SCOPES` 为逗号分隔的范围名。可选 `follow`、`ticket_notice`、`search`、`direct_mentions`、`post_subscriptions`、`interaction`、`review`、`asset_delete`、`community_presentation`。订阅依赖直接提及，话题需同时开启 search、post_subscriptions 和 `EVENT_HUB_LIVE_TOPICS=true`。订阅恢复窗口 `EVENT_HUB_POST_RECOVERY_SECONDS` 取正整数。未知范围、重复范围和缺少依赖均拒绝启动。开发可使用相同环境变量，测试使用 event_hub_live_scopes 等应用配置。EventHub.registry!/0 只读启动快照，领域调用 EventHub.live_registry/1 核验指定范围。已关闭返回 event_hub_disabled，未知范围返回 unknown_event_hub_scope，未启动返回 event_hub_not_started。后两者必须中止业务事务。启动后修改配置不会替换快照。

[Post 选版事务](../../../backend/api/lib/groupher_server/cms/articles/post_publication_joint.ex)在正式选版和搜索修订登记后，按原 P1、绑定实例和选版序号交接 `subs_post_topic_selection`。首发与审核等待冻结原成员边界，编辑按本次选版冻结边界。私有 P1 按社区所有者 Gate 核对正式选版，收件人仍须满足原成员实例与当前授权。已登记选版时，话题监听按选版扫描。见[选版回归](../../../backend/api/test/groupher_server/cms/articles/post_selection_source_test.exs)。

订阅范围的 [ResourceEvents](../../../backend/api/lib/groupher_server/subs/resource_events.ex) 由 isolated_subs_resource 监听。Ticket 真实活动按原发生和游标交接 `subs_ticket_scan`，复核原绑定、现有权限和订阅区间后认领条件。Doc 封存发布按 Release、绑定实例和游标交接 `subs_doc_release_scan`，核对原选版、命令回执和当前公开范围。

Post 引用按原引用实例和游标交接 `subs_reference_scan`。选版类型 `occurrence_type` 必须为 `publication` 或 `edit`，参与同一来源重放比对。扫描按被引用文章的绑定匹配条件，读证按发起文章的原绑定核验，首发使用快照标识，编辑使用操作标识。移除后重加生成新实例。关闭订阅范围时停止登记这些来源。

话题恢复按原选版和条件复核，邮件另核对本人渠道代次和当前授权。恢复不会补授原发生时缺失的邮件资格。见[恢复回归](../../../backend/api/test/groupher_server/cms/communities/subscribe/topic_edit_test.exs)与[隔离邮件回归](../../../backend/api/test/groupher_server/messaging/email_private_topic_test.exs)。

正式来源只能使用静态声明及 DSL 生成的领域校验器。普通持久化、补扫、领取、恢复与来源读回复用同一合同。不能用测试声明或另建领域 Registry 绕过授权。暂未装配托管留存 owner 的正式来源拒绝 managed 写入。

变更范围时先停止写入，保留原装配的消费者处理在途工作。核对失败、延后及领取记录，按原代次恢复，再停掉全部旧节点。生产启动在 Repo 就绪后、API 和 Oban 启动前执行 [Cutover](../../../backend/api/lib/groupher_server/event_hub/cutover.ex)。通知旧传输仍有未完成记录、待交接来源或未完成普通工作的原事件版本或路由不符、合并进度失去监听器时拒绝启动。同路由重启由原补扫继续处理。拒绝启动时恢复原装配排空，重新核对后再变更。此检查要求停写窗口，禁止新旧配置混跑。

## Interaction 受控交接

[InteractionProtocol](../../../backend/api/lib/groupher_server/cms/outbox/interaction_protocol.ex) 通过正式 interaction 范围装配 interaction_change。source_batch 只能绑定唯一 interaction 监听器，禁止普通持久化和普通 Runner。专用 Dispatcher 在原事务锁住最多 500 条来源，按原版本、操作和子操作核对目标、动作与事实。监听器仅规划去向。随后由原 SQL 批量登记待办、推进统计与预览并确认来源。无效来源单独保留失败工作，默认装配与生产调度未启用该路径。

[InteractionRoutes](../../../backend/api/lib/groupher_server/cms/outbox/interaction_routes.ex) 沿用有界 Ticket 来源查询。Post 与评论的点赞和表情直接登记 Ticket，其他文章须已登记来源。收藏增撤均交给成就和通知，文章点赞仅新增时交给这两者，评论点赞和表情仅新增时登记通知。全部有效变化进入统计及预览，文章另交分析。这里的去向表示待办，实际可见性由对应消费者核验。

在独立测试库运行 `mix test test/groupher_server/cms/interactions/interaction_protocol_test.exs`，核对原命令、撤销、来源校验、静态装配和派发。Dispatcher 按启动快照选择唯一入口。

[InteractionWork](../../../backend/api/lib/groupher_server/cms/outbox/interaction_work.ex) 在受控装配中复用专用队列的领取和租约。采用原行身份、领取代次和捕获请求核对结果，确认必须在领域事务内完成。逐项批次拒绝重复、缺失和过期报告。合并进度只覆盖领取时可证明的代次，期间新增请求继续等待。恢复、重投、清理继续使用专用事务和原权限。统计与预览的批量发布保留自己的锁序和覆盖证明。

`interaction_work_test.exs` 验证领取、过期、恢复与覆盖。仅在独立测试库设置 TEST_REF_ISOLATED=1 并核对 E7_EXPECTED 后运行 `interaction_protocol_concurrency_test.exs`，验证两席后台池、双 Dispatcher、反序提交和冷热目标。两套入口不得对同一批事件重复执行。

## 普通批量交接

[Batch](../../../backend/api/lib/groupher_server/event_hub/batch.ex)的 `dispatch(registry, limit)` 自管事务，按到期时间和 ID 锁定最多 100 条待派发来源，跳过已锁行。固定工作使用 main，已知目标或范围由监听器的纯函数 `work_keys(event)` 返回 1 至 64 个键。范围表示后续待展开的工作。声明快照保存 expanded 标记，和 merge_key 互斥。批量与单条复核均从已锁事实推导，调用方不能覆盖已声明的目标。每批最多登记 1024 个去向，预估凭据不超过 256 KiB。超限时只交接此前完整来源，余项留待下一轮。上限为夹具候选值。

逐项键和合并目标分别排序后批量写入。同一目标按来源扫描顺序分配连续请求代次。登记与实际去向确认同事务，短写回滚。发现无效来源时先回滚，再单独加锁复核。成功结果含 dispatched 和 isolated，调用方须继续扫描直到无到期来源。重复唤醒跳过已确认来源。

[批量回归](../../../backend/api/test/groupher_server/event_hub_batch_test.exs)在独立库检验 1、10、100 条同目标来源。三组均为一次锁源查询、一次逐项插入、一次进度写入和一次来源确认。双连接反向来源顺序下，先等待目标 1，目标 2 仍可加锁。数据库锁超时返回 dispatch_unavailable，整个批次回滚，来源继续待派发。100 条中有一条非法来源时，首轮仅隔离该条，下一轮交接其余 99 条，生成 198 个子项和 99 次合并请求。

启用应用配置 event_hub_signals 后，批量事务提交才发出 `[:groupher_server, :event_hub, :dispatch]`。每次有效调用记录批次耗时、派发和隔离来源数、子项及合并请求数。空扫、回滚和重放不计。关闭采集仍可交接。仅普通事件夹具已验证，独占计时、批量领取及领域执行继续在 E3 验证。Interaction 保留专用结构化源及批量 SQL。

## 集合领取与执行

普通监听器按监听键和分区调用 `WorkItems.claim_batch/3`，合并目标调用 `Progress.claim_batch/2`。领取事务以数据库时间筛选到期或租约过期项，跳过已锁工作。逐项按可用时间排序。合并目标以首次等待与最近推进中较晚的时间排序，部分推进保留首次等待，给其他已等待目标留出机会。单批最多 100 项。合并目标每个键占一个席位，逐项工作的目标配额待后续验证。

[Runner](../../../backend/api/lib/groupher_server/event_hub/runner.ex)在独立事务内按 ID 顺序加锁，核对角色、状态、代次及锁后租约。逐项处理把 item_key 放入 Meta，合并处理传递规范目标及领取快照。批处理逐一核对回报身份及代次，漏报、重复、外来或超出快照的结果整组回滚。成功和可靠延期、隔离在同一组内批量确认。整组错误先回滚，再另开事务复核并记录失败。临时失败采用有界退避和抖动，明确永久错误及第八次失败进入隔离。

[有限唤醒](../../../backend/api/lib/groupher_server/jobs/event_hub_consume.ex)使用 listener、partition 标识普通消费角色。普通角色使用 cms_outbox，最多四批，批间检查 1500 ms 预算。声明 isolated 的角色使用 event_hub_isolated，单并发且每次最多一批 10 项。仅在所有处置成功提交后返回成功。执行异常由 Oban 处理，过期领取仍由补扫发现。

[补扫入口](../../../backend/api/lib/groupher_server/jobs/event_hub_wake.ex)交接到期来源后扫描工作和目标，按角色与分区登记去重任务。未登记角色和 Interaction 专用执行不进入普通消费。应用按静态装配生成 Oban 配置，普通事件启用每分钟补扫，隔离角色启用独立队列。空装配沿用原配置，真实来源仍由各领域控制。

关注候选在关系、成就、收件箱权限和事件同事务提交后，由 [Fans.Effects](../../../backend/api/lib/groupher_server/accounts/fans/effects.ex) 尽力提示公共补扫。失败保留业务成功与持久事件，分钟补扫仍可发现。外层事务未提交时不发提示。恢复入口仍要求唤醒登记和恢复凭据一同提交。发布遥测独立于调度。

启用 direct_mentions 时，[CMS 命令回执](../../../backend/api/lib/groupher_server/cms/command/receipt/runner.ex)在首次成功提交评论、回复、文章首发或编辑后，以原操作标识提示同一公共补扫。待执行提示合并，重放和外层事务未提交时跳过。提示失败保留业务结果，原事件由分钟补扫恢复。[普通收件箱回归](../../../backend/api/test/groupher_server/cms/comments/notice_wakeup_test.exs)覆盖正文提及、直属回复、原命令重放及回滚。

启用 post_subscriptions 时，Ticket 的 `ticket.add_update`、`ticket.publish` 和 `ticket.transition` 在 [Receipt 事务](../../../backend/api/lib/groupher_server/cms/command/receipt/runner.ex) 成功提交新增 EventHub 事实后，使用该事务首个新增事实的 operation_ref 提示公共补扫。私有 Ticket 的订阅扫描由 post_subscriptions 负责，不以 ticket_notice 原角色通知范围为前提。内部更新未登记来源、命令重放、失败回滚与仍由外层事务持有提交权时均不提示。

普通 [Runner](../../../backend/api/lib/groupher_server/event_hub/runner.ex) 通过 [Publication](../../../backend/api/lib/groupher_server/event_hub/publication.ex) 在每次真实消费事务内记录新增事实，提交后才提示派生来源。逐项执行按每项、grouped 按每组确认；此前成功提交的提示不会被后续失败抹去。重复 persist 不增加计数，失败组不提示；空消费只执行原领取路径，不为判断是否派生再查事件或任务表。调度计数独立于 event_hub_signals，关停队列登记或当前装配为空时不提示。嵌套事务复用已有计数，不能覆盖外层事务的所有权。

这些提示为尽力调度，登记失败保留业务提交结果和持久来源。共享唯一 wake 合并并发提示，正在执行的 wake 允许一个等待后继；原每分钟补扫继续兜底，不能以即时提示替代恢复。新增[提交与调度回归](../../../backend/api/test/groupher_server/event_hub_wakeup_test.exs)和[话题回归](../../../backend/api/test/groupher_server_web/query/accounts/topic_inbox_joint_test.exs)覆盖私有 Ticket、资源 matched、话题派生、重放、回滚、空消费和关停追平；本轮本地只完成内存编译与隔离事务模型验证，真实数据库和队列结果以隔离 CI 验收为准。

公共补扫按 Worker 和队列去重，消费再按监听器与分区去重。执行中的任务允许新增一个等待中的后继，避免刚结束扫描的任务吞掉新事实。仅在本批有进展且仍有到期来源时续发补扫。消费达到批次或时间上限时保留同角色后继，空扫停止。多个唤醒可能并行，业务结果仍由工作项领取、代次及事务确认保证。可用[关注回归](../../../backend/api/test/groupher_server/accounts/fans/follow_instance_test.exs)验证回滚、唤醒不可用及确认前的并发追加。

声明 grouped 的批量监听器采用单组短事务，锁定、执行和确认同事务。整组失败回滚后另开事务校验原代次再补记。其他普通角色沿用跨事务租约。启用 event_hub_signals 时，已提交执行组通过 `[:groupher_server, :event_hub, :execute]` 报告完成、推进、追平、延期及隔离，不携带来源或用户身份。

[集合回归](../../../backend/api/test/groupher_server/event_hub_queue_test.exs)核对双 Worker 无重复领取、过期接管、回滚后迟到失败、热点和冷目标、领取至 10 后追加至 12。100 项处理含 97 成功、2 延期、1 隔离，后续仅两项可重领。该 Job 夹具执行 7 条业务 SQL，含锁定候选、批量领取、锁定工作、核对有效租约、读取来源、批量确认及最后空扫。测试模拟执行中租约失效，业务写入随确认回滚。见[独占成本对照](../../migrations/evidence/event-hub-e3-cost.md)，实际任务恢复另验。

## 定向工作的可靠交接

静态执行责任 :handoff 只允许逐项工作，监听器须提供 verify_handoff/2。Runner 在同一执行事务中对每个 completed 结果调用 verify_handoff(event, meta)，只有 {:ok, :registered} 才能确认。缺少意图、唤醒或身份证据时回滚整组，保留原领取待恢复。Progress 的 applied 仍表示实际目标覆盖。

[社区缓存失效](../../../backend/api/lib/groupher_server/public_cache/directed.ex)使用 PublicCache.handoff(:community_presentation_changed, %{id: id, community: slug}, event_id) 登记原失效行与 PublicCachePurge 任务。PublicCache.verify_handoff/3 复核原行和实际在途任务。PublicCache.sweep_directed(nil) 每页最多 25 项，按返回的 next 继续，直到 nil。过期的外部尝试冻结，允许重领的待处理意图仅补缺失任务。已完成的 WorkItem 不因供应商失败重跑。参见[隔离验证](../../migrations/evidence/event-hub-e6-1-directed.md)。

## 恢复、保留与只读状态

[浏览器恢复入口](../../../backend/api/lib/groupher_server_web/event_hub_recovery.ex)只接受独立浏览器 Cookie、POST、JSON、合法 Origin 和 CSRF 证明。请求仅含 work_type、work_id、failure_generation、operation_ref、reason_code。会话与账号绑定由服务端核验，审计身份由当前用户派生。拒绝混合身份、委托、测试身份和自填操作人。正式入口为 `POST /internal/event-hub/retry`，默认拒绝。启用 follow 且显式设置 `EVENT_HUB_FOLLOW_RETRY_USER_IDS` 为逗号分隔的 root 用户 ID 后，可按当前关注来源、原待办和失败代次恢复。缺少领域授权时拒绝重投。

[恢复事务](../../../backend/api/lib/groupher_server/event_hub/recovery.ex)按来源、逐项工作、浏览器会话、全局权限、领域事实顺序锁定。先核对活跃会话、root 和独立授权，再在锁内核对登录未满十分钟、当前 root、授权清单、领域归属及失败代次。已有凭据也须复核。审计、重置与唤醒在同一事务中提交。操作 UUID 和工作类型、工作 ID、失败代次分别唯一。外部未知结果、永久拒绝和未到期等待维持原状态。

[保留入口](../../../backend/api/lib/groupher_server/event_hub/retention.ex)只处理显式候选，每批最多 20 项。重查实际交接、工作状态、覆盖、历史依赖、审计和期限。独立重建须由领域证明目标与恢复依据完整，历史依赖保留至覆盖确认。默认 retention: :retain，只有发布时声明 :managed 的来源才可清理。清理事务同时写入退役凭据，保留事件 ID、类型、业务键 SHA-256 摘要和登记时间。首次插入后在同一事务检查退役凭据，命中立即回滚。即使装配改为 :retain 也执行检查。摘要仅用于稳定身份，低熵键仍可枚举，须按受限资料管理。

[只读查询](../../../backend/api/lib/groupher_server/event_hub/query.ex)按工作单位提供有界状态，单来源检查使用实际交接证据核对覆盖。已退役返回 retired，缺证据返回 unknown。[授权配置](../../../backend/api/lib/groupher_server/event_hub/authority.ex)以 :groupher_server 的 :event_hub_authority 指定受信模块，提供 recovery_scope/0、authorize/4、recoverable/2、admit/3、retention/1、dependency/3。:event_hub_recovery_grants 按恢复范围登记允许的用户 ID，:event_hub_management_grants 独立按 status、inspect、clean 登记。各节点按已签认范围部署，撤销须同步更新。缺失或不完整时拒绝管理操作，缺失 owner 时拒绝 :managed 新写入。CLI 无浏览器主体，返回 unauthorized。详见[恢复与回档记录](../../migrations/evidence/event-hub-e4-recovery.md)。

## 盘点与放行

[清单](../../migrations/event-hub-inventory.json)按来源和工作分类，公共字段由 common 继承。outbox 的 key 是资源键之外的去重维度。interaction 的目标按消费者、目标类型、目标、变化类型、情绪和范围分组。索引来自独立测试库，省略单列 id 主键。根目录运行 pnpm report:event-hub 和 bun test scripts/report-event-hub.test.mjs。报告按文件和调用名称分别比较次数，检查静态路由、EventHub.persist 和指定门面委派。运行 `pnpm report:event-hub --strict` 时，缺失、未知、重复或无归属入口返回非零状态。动态分派、同名调用移位及未登记的别名需人工核对。

Home 会话只读取登录状态、用户和委托身份。默认推荐独立查询公开社区，主动订阅与取消遵循读权限。评论及互动均已移除隐式写入。见 [S1.1 切换记录](../../migrations/subs-s1-1.md)。

首批主线为 d311019a4。独立 secondary 的 PostgreSQL 14.23 测试库已迁移 909 条，最新版本 20261221000200。只读索引查询使用 pg_indexes，筛选 cms 下的 outbox、interaction、search 和 member_preview_batch 前缀。应用声明检查及查询只访问内存和构建模块，无业务 SQL。测试命令和实测结果见[实施记录](../../migrations/event-hub.md#首批实施记录)。

B0 已留存原始负载，B2 按同版前后分别核对冷会话、预热及后台交付。生产切换前须确认旧专属任务归零，并保留混合工作重试。[E0.B 定向清单](../../migrations/event-hub-e0-b.md)列出五类工作及独立故障验证。外部恢复依据、期限和长期防重仍须按目标签认。Search 保留文档键、待确认删除和定期对账，等联合切换。E2 另定物理结构。
