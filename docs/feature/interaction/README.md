# Artiment Interaction

> 状态：current

产品场景见[成员互动与答案采纳](../../product/concepts.md)。

客户端 reaction 进入 CMS mutation，命令在同一事务内更新事实和投影。修改计数时核对变更返回的 viewer 状态和随后列表读取的公共计数。 [Mutation 入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/interactions.ex) · [Reaction 实现](../../../backend/api/lib/groupher_server/cms/interactions/reactions.ex) · [Projection 测试](../../../backend/api/test/groupher_server/cms/interactions/projection_test.exs)

## Post 点赞的请求与返回

[点赞与撤赞](../../../frontend/core/query/mutation/article/schema.ts)携带文章路径和 commandId。[GraphQL 入口](../../../backend/api/lib/groupher_server_web/schema/helper/mutations.ex)通过 FrontDesk 默认详情定位文章。Receipt 确认命令，Gate 在事务内校验写入条件。提交或恢复后，[CommandResult](../../../backend/api/lib/groupher_server/cms/interactions/command_result.ex)读取公共 ArticleStats 和私人 InteractionState，两者各自携带读取时观察到的互动版本。

同一 commandId 重放保留原命令的 reactionOutcome，当前赞数和本人状态可能已经变化。[前端协调](../../../frontend/core/query/mutation/article/upvote.ts)更新公共缓存和账号缓存，按确认结果写入本地回执、请求成员预览。前端回执用于缓存追平，命令幂等由服务端 Receipt 保证。

[全链路 SQL 优化方案](roadmap/interaction-sql.md)记录历史采样、请求内复用、返回合同取舍与验收顺序。轻量入口和查询精简仍待实施。

## 写入、计数与最近成员

点赞、撤赞、收藏和表情由 receipt command 处理。事实有变化时，同一事务更新 bitmap、计数和互动 revision，头像预览按各自的写入路径申请刷新。同一命令重放恢复原确认结果，文章互动状态按当前可见范围重新读取。新命令未改变事实时返回 UNCHANGED，不重复推进互动版本或登记互动副作用。ReactionInfo 提供固定互动计数和互动 revision，EmotionInfo 提供各表情计数。评论摘要和浏览量仍由各自 owner 提供。[写入与重建](../../../backend/api/lib/groupher_server/cms/interactions/projection/sync.ex) · [统计读入口](../../../backend/api/lib/groupher_server/cms/article_stats.ex)

普通 Post 点赞和撤赞在请求社区分别写入或删除唯一点赞事实，然后在锁住计数行前读取来源绑定、作者和参与者统计标识。首次互动会先建立统计标识。计数写入返回最新赞数、版本和数据库时间；之后写入 Analysis 原始事件、一条互动 Outbox 和成功回执，并在有请求与社区上下文时记录命令日志，再提交。有效点赞计数、本人状态和小时事件一起生效。只有实际发生变化时才登记待办，重放直接使用原回执。[点赞命令](../../../backend/api/lib/groupher_server/cms/interactions/reactions/upvote.ex) · [统计事件](../../../backend/api/lib/groupher_server/analysis/metric_event/persist.ex)

后台分别处理两段可恢复的工作。第一段登记头像刷新并记录完成时间，释放计数行后，第二段登记受影响的 Ticket；新增点赞在同一段给点赞当时的作者加成就，撤赞只变更当前互动投影。每段的标记与工作在同一事务提交；投递重试会跳过已完成的段。即使小林在后台处理前已撤赞，作者仍获得这次有效点赞的成就；头像和 Ticket 按当前事实重算。帖子在原社区失去公开资格时，后台不向其它社区转发通知。原始待办与已经生成的任务共同决定读取时的 pending 状态。[后台处理](../../../backend/api/lib/groupher_server/cms/interactions/post_upvote_delivery.ex) · [调度与恢复](../../architecture/cms-outbox.md)

首次申请将同一目标、类型和可选表情的到期时间定在 250 ms 后。worker 在拿到对应投影行锁后重新核对批次，再按有效事实时间和 ID 倒序取前五人。只有展示内容变化才增加预览版本。清除待办和登记公共缓存失效在同一事务提交，头像未变时也会清除 pending。共享 Doc 及其评论在各 binding 按本地路径失效。[批次工作流](../../../backend/api/lib/groupher_server/cms/interactions/member_previews/workflow.ex) · [成员选择](../../../backend/api/lib/groupher_server/cms/interactions/member_previews/projection.ex) · [缓存失效](../../../backend/api/lib/groupher_server/cms/interactions/member_previews/cache.ex)

普通列表与详情读取已发布的头像。发起互动的页面在命令确认后通过带访问社区的直读查询核对结果，pending 时退避重取。计数与本人状态使用互动 revision，头像使用对应列表的 preview revision。直读经过 Gate 并返回 no-store。[Core Query](../../../frontend/core/query/memberPreview.ts) · [匿名双社区缓存测试](../../../backend/api/test/groupher_server_web/query/cms/member_preview_cache_test.exs)

切换时排空旧 writer，运行目标迁移，在已启动的应用调用 `GroupherServer.CMS.generate_member_previews()`。扫描以 100 行为一页，逐个列表与当前事实比较，复用在途任务，重复执行可继续完成首次生成。等待队列追平后按事实核对人数与前五顺序。孤立的 executing job 由 Oban Lifeline 处理，业务恢复扫描器会为已到期且原 job 已终止或丢失的待办重新分配批次。[首次生成](../../../backend/api/lib/groupher_server/cms/interactions/member_previews/generation.ex) · [部署与验收记录](../../migrations/reaction-locks-and-member-previews.md)

浏览量的独立写协议见 [Article View 计数写链路](../view-tracker/article-view-counting.md)。

## 共享评论与快照

- [Comments、Replies 与 Reaction 快照和计数](../../migrations/comment-reaction-snapshot-counts.md)：
  共享 Doc 评论、持久化/原子 count、有界快照/资料刷新、folded 同页访问、版本 guard 和 replies UI 已在工作区实现；
  独立新库与真实本地页面证据见 [实施记录](../../migrations/comment-reaction-snapshot-counts-implementation.md)。
  生产切换仍受 fresh-generation、旧 writer drain 与缓存失效等 B5 条件阻断，不支持旧数据转换或旧逻辑 fallback。

[演进记录索引](roadmap/README.md)
