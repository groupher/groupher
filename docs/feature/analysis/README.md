# Analysis

> 状态：in-progress

指标能够支持哪些判断，见[产品验证](../../product/validation.md)。

Article Insights 从业务指标事件聚合文章趋势，Workspace 的 Web Trends 从 Umami 读取站点访问统计。修改统计口径时先确定指标来源。 [Article 指标](../../../backend/api/lib/groupher_server/analysis/article_insights.ex) · [查询入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/analysis.ex) · [指标测试](../../../backend/api/test/groupher_server/analysis/article_insights_test.exs)

Article Insights 已实现；Umami Web Analysis 仍有部署与后续阶段未完成。

每日贡献由 `Analysis.make_contribution/1` 写入 `analysis.user_contributes` 或 `analysis.community_contributes`，查询通过 `Analysis.list_contributions_digest/1` 返回 UTC 日期和计数。发布限流由 CMS Gate 在 `cms.publish_throttles` 维护。 [贡献测试](../../../backend/api/test/groupher_server/analysis/contribution/contribution_test.exs) · [发布限流测试](../../../backend/api/test/groupher_server/cms/gate/rate_limit/publish_test.exs)

- [`article-insights.md`](article-insights.md)：Groupher 自有 Article 业务指标趋势；V1 已落地，生产调度、权限和边界仍需部署验收。
- **统计归属原则**：CMS 维护互动事实、可见性和基础计数。Analysis 负责组合统计，包括按账号去重、跨互动方式或时间范围汇总。比如一人对同一篇文章点 ❤️ 和 🍺，CMS 给两个按钮各计 1，Analysis 在该小时的「任意表情」中计 1 人。文章的当前评论人数拟与全部互动人数共用 Analysis 的成员数据，现有评论读取仍来自 CMS。见 [Analysis 重构建议](roadmap/analysis-context-refactor.md#统计归属原则)。
- [文章互动的小时统计](roadmap/article-interaction-hourly-metrics.md)包含已接入 GraphQL 的小时至年报表、公开累计人数、时段去重人数和按单篇授权的互动名单。现行重构中，Article 点赞、撤赞、收藏与表情由可靠 InteractionEvent 交给 Analysis，动作账本去重、小时净变化和周期检查点支撑末值。原操作后总量方案和基准路径已退出运行时代码；原表及历史设计保留。普通 MetricEvent 仅承接阅读和评论原始指标。具体施工与验收状态见 [互动事件聚合](roadmap/interaction-event-aggregation.md)。
- 可靠事件按实际由未计数转为已计数的参与者集合建立或累加文章参与人数，多个文章使用一次有序集合 UPSERT，冲突时累加本批真实增量。周期检查点每轮最多修正 25 个目标各一个周段，最多 8 个目标共享有序 Article、Progress 锁和事务，批次异常时先回滚整组，再回到单目标修正；正常目标继续推进，持久失败的目标保留待修状态并在本轮返回明确错误，Analysis 消费 Job 按既有错误路径重试。 [S2 后台消费证据](../interaction/roadmap/interaction-s2-consumption.md)
- 顶层 Post 评论以 CMS 的 `comment.post_created` 待办作为统计输入。Analysis 分批消费，在同一事务更新小时和参与身份结果并确认待办。评论在 A 发生后即使立即解绑，也按事件记录的 A、绑定 ID 和 UTC 小时保存，公开查询继续校验当前的绑定权限。[消费路径](../../../backend/api/lib/groupher_server/analysis/aggregator/comment_events.ex) · [解绑与重放测试](../../../backend/api/test/groupher_server/analysis/comment_metric_identity_test.exs)
- GraphQL 的非 Post 顶层评论和所有回复在 CMS 命令首次提交时记录用户贡献，使用评论创建时的 UTC 日期。评论、贡献和命令凭据在同一事务中提交。同一命令的回放复用凭据，独立命令各计一次。顶层 Post 评论的用户贡献由 `comment.post_created` 原待办消费。评论通知仍由对应 CMS 事实触发。 [重放与回滚测试](../../../backend/api/test/groupher_server_web/mutation/cms/comments/contribution_replay_test.exs)
- 文章页目前返回首次参与累计人数。已确认的展示口径改为当前仍有有效互动的去重人数，Ticket 只汇总当前可见来源。差距、责任归属和验收见 [Analysis 重构建议](roadmap/analysis-context-refactor.md)。
- [Workspace Web Trends](../../umami/README.md)：已部分实现的 Umami provider 适配与 Workspace Web Trends。
