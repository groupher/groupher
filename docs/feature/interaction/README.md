# Artiment Interaction

> 状态：current

产品场景见[成员互动与答案采纳](../../product/concepts.md)。

本地实现。`f5a8326b6` 的 A8 共同负载总体 Stats/Preview 发布时效和 F09/F14 一小时恢复预算已通过。收尾候选的 64 篇分散持续窗口存在待办增长、正常排空和 Preview p95 证据缺口，完整生产切换仍未通过。

点赞、撤赞、收藏和表情经 CMS 的 Gate、Lifecycle 和 Receipt 命令写入权威 Fact。有效关系变化与可靠 `InteractionEvent` 在同一事务提交。新事件使用时间局部性的 UUID，领取仍依据持久 pending 状态。后台独立发布公共计数、成员预览和合法的下游效果。同命令重放保留原 `reactionOutcome`，新命令未改变事实则确认 `UNCHANGED`。

[Mutation 入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/interactions.ex) · [Reaction 命令](../../../backend/api/lib/groupher_server/cms/interactions/reactions.ex) · [源事件](../../../backend/api/lib/groupher_server/cms/interactions/events.ex)

## 读取与命令恢复

公共 ArticleStats 从独立 Stats 读取，评论摘要、浏览量仍归各自 owner。私人状态从当前 Fact 读取，同时返回 Article 点赞、收藏、各表情及 Comment 互动的已发布本人关系、Count 与独立 revision 同版组合。前端按账号维护命令回执与当前意图，公共 Query 缓存保存服务器已发布结果并按版本合并；Stats、带互动数据的评论分页和互动排序的 HTTP 响应使用 no-store，避免无代次比较能力的共享缓存接受迟到回填。稳定内容请求仍沿原缓存头合同。成员预览使用独立 revision、pending 与只读 Gate 接口，单维度查询在一次 SQL 中读取已发布成员 ID 和限定资料，无需读取其他统计维度。互动命令结果中的评论成员资料使用缓存命中或已持久化的显示快照，命令响应无需同步登记资料刷新任务；普通页面读取继续按既有 stale-first 策略刷新。

Article 点赞、表情和收藏的 GraphQL Mutation 使用 FrontDesk 的 identity view。提交后复用 `ArticleStats.for_article/2` 及 `Projection.article_command_state/2`，后者通过一个快照读取当前用户的各维度 Fact、已发布成员关系、统计版本与发布 Fence。普通 Post、Blog、Changelog 点赞的 Gate 条件写入与零行复核共用 `article_upvote_query/2`，Doc 保留其独立站点准入。Comment 事件和表情设置使用事务准入确认的请求社区 ID，Comment 命令的完整预览字段仍从其独立发布读回。收藏和取消收藏均在命令事务中以 `FOR UPDATE` 查询取得收藏夹行锁，再将总量与各主题计数合并为一次更新，成员关系和可靠事件由原事务所有者维护。

[CommandResult](../../../backend/api/lib/groupher_server/cms/interactions/command_result.ex) · [ArticleStats](../../../backend/api/lib/groupher_server/cms/article_stats.ex) · [互动读取](../../../backend/api/lib/groupher_server/cms/interactions/projection/query.ex) · [前端回执](../../../frontend/core/query/mutation/articleReceipt.ts) · [成员查询](../../../frontend/core/query/memberPreview.ts)

## 后台发布与维护

Dispatcher 集合领取可靠来源、原子登记精确 Todo、Stats 目标就绪代次和 Preview 独立请求代次。Stats 领取从最老就绪目标进度逐目标探测合格 Todo，避免扫描整段热点事件。Stats 消费者锁定对应维度及发布凭证后读取当前 Fact，生成 Bitmap、Count、版本和精确待办确认；成员消费者独立按有效事实时间与 ID 选择至多五人，按同互动维度集合发布，失败时拆分批次。派发与消费 Job 在实际有工作时有限续领，队列暂停后不再继续领取，独立定时补扫保留。下游 Analysis、Ticket、通知、成就、搜索和缓存各自消费可靠工作，按其业务语义确认与恢复。通知批次合并实际收件人的邮箱投影更新，并在精确确认提交后失效缓存；收藏通知按当前 Fact 收敛，收藏成就按可靠 credit 状态处理同源新增与撤销。Stats 重建额外登记独立 Ticket 来源修复代次，修复消费完整来源而无需生成用户动作。Post 以及已注册 Blog、Changelog、Doc 来源的点赞与表情同评论一样可靠派发 Ticket 反馈，来源修复与公开缓存失效覆盖已关联的文章类型。举报保留独立的私有审核合同。

Accounts 的 `retire_interaction_identity/1` 是互动身份永久脱离入口。它在账号排他锁下登记 `interaction_detached_at`，清理收藏夹、关系 Fact、收藏净奖励和已投递互动通知，保留匿名历史并登记 Stats/Preview 修复。Gate 在新互动或评论创建前取得共享身份锁，拒绝已脱离账号；来源冻结作者时同样检查身份，成员读取在发布追平前过滤已脱离身份。此入口保留既有账号物理删除保护和非互动历史所有权合同，完整账号注销产品入口仍待闭合。调用者遇到被占用的收件人锁时可重试完整事务。

[Accounts 身份入口](../../../backend/api/lib/groupher_server/accounts/interaction_identity.ex) · [身份脱离维护](../../../backend/api/lib/groupher_server/cms/interactions/maintenance.ex)

逐事件 Todo 与合并 Progress 的领取和到期恢复使用单条集合更新，先以有界、跳锁的物化集合锁定实际记录，再更新租约及领取代次。合并进度确认按当前代次、租约及覆盖边界执行条件更新，迟到或越界保持原错误语义。通知消费者每次最多领取 200 条 Todo，最多 16 个逻辑效果组合并账户锁与邮箱处理事务，失败拆组隔离。点赞和评论互动不建立订阅。Stats 与 Preview 每组提交后归还连接，Analysis 与 Effects 读取源事件用共享行锁，仍阻止身份擦除和留存删除。

[InteractionDispatcher](../../../backend/api/lib/groupher_server/cms/outbox/interaction_dispatcher.ex) 用一条 SQL 在同一快照中读取可唤醒角色。基础轮询间隔为 200 ms，连续空批按 200、400、800、1,600、3,200、4,000 ms 逐步退避，之后每 4 秒检查一次。发现可唤醒角色或最近 60 秒内仍有未完成的互动任务时恢复 200 ms。已调度角色暂时屏蔽重复登记，保留基础轮询以便任务结束后及时发现剩余积压。查询按角色检查到期源事件、Todo、Progress、过期租约及独立修复。Stats 复用公平领取条件，Analysis 复用检查点修复条件。Oban 唯一登记和消费者领取仍负责并发保护。查询结束后提交的工作由下一轮发现。4 秒是空闲轮询间隔上限，消费完成还需计入排队和执行时间。Ticket 恢复和 Search 对账分别保留 5 秒和 30 秒周期。

[就绪条件测试](../../../backend/api/test/groupher_server/cms/interactions/dispatcher_readiness_test.exs) · [自动消费测试](../../../backend/api/test/groupher_server/cms/interactions/async_runtime_test.exs)

E7.3 隔离候选启用 `:interaction` 后，Analysis、Ticket、Achievement、Preview、Cache 和 Ticket 修复经公共工作身份与代次合同处理同一批专用待办。Stats 在原发布事务中核对已锁待办与实际确认的身份及代次，保持集合更新。Preview 与 Ticket 修复以锁内重新读取并覆盖的请求代次完成，Cache 仅确认实际领取的代次。Search 和 Notification 仍由各自的联合切换验收负责，生产配置保持关闭。

[专用工作协议](../../../backend/api/lib/groupher_server/cms/outbox/interaction_work.ex)

管理员可通过 CMS 入口按失败代次精确重投并记录原因。可靠源清理默认关闭，配置 `INTERACTION_RETENTION_SECONDS` 后每分钟唤醒一次有界后台清理，并且仅清理已确认且下游覆盖、Receipt 身份窗口及关联效果均已闭合的来源。

[重投审计](../../../backend/api/lib/groupher_server/cms/outbox/interaction_recovery.ex) · [留存清理](../../../backend/api/lib/groupher_server/cms/outbox/interaction_retention.ex)

[批量派发](../../../backend/api/lib/groupher_server/cms/outbox/interaction_dispatcher.ex) · [Stats](../../../backend/api/lib/groupher_server/cms/interactions/projection/async_stats.ex) · [Preview](../../../backend/api/lib/groupher_server/cms/interactions/member_previews/async_preview.ex) · [维护入口](../../../backend/api/lib/groupher_server/cms/interactions/maintenance.ex) · [Outbox 合同](../../architecture/cms-outbox-batch-consumption.md)

新合同仅面向新数据。完整入口、外部恢复、性能预算与生产切换条件记录在施工进度和验收方案中。

[S3 前台 SQL 优化](roadmap/interaction-s3-sql-optimization.md) · [S2 后台消费效率](roadmap/interaction-s2-consumption.md) · [S1 前台 SQL 优化](roadmap/interaction-s1-sql-optimization.md) · [施工进度](roadmap/interaction-implementation-progress.md) · [收尾审计](roadmap/interaction-closeout-audit.md) · [正式方案](roadmap/async-reaction-stats.md) · [演进记录](roadmap/README.md) · [浏览量协议](../view-tracker/article-view-counting.md)
