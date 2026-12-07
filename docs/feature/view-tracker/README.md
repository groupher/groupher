# ViewTracker

> 状态：in-progress

Article 阅读 mutation 经 actor 判定进入同步去重计数；Profile 使用 Accounts 的独立入口。改去重窗口或锁时分别检查并发计数和读者状态。 [Article 入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/view_tracker.ex) · [并发锁测试](../../../backend/api/test/groupher_server/cms/view_tracker/postgres_lock_test.exs) · [Profile 测试](../../../backend/api/test/groupher_server/accounts/profile_view_tracker_test.exs)

Article 计数入口使用 `FrontDesk.article(..., view: :identity)`，只读取文章身份与请求社区。
`ViewTracker.Record` 仍先取得物理 Article 的 `FOR KEY SHARE` 锁，强制刷新请求社区的 Dashboard，
再按当前绑定执行公开 Gate 和发布投影完整性检查；锁内只返回身份，不加载正文、作者、标签或评论参与者。
通过重新确认后才执行去重、计数、读者状态和统计事件写入；任一步失败仍回滚。
对应 SQL 与拒绝场景见 [读取链路回归](../../../backend/api/test/groupher_server/cms/read_path_sql_test.exs) 和
[浏览计数回归](../../../backend/api/test/groupher_server/cms/interactions/view_events_test.exs)。

Article 与 Profile 的同步计数合同已落地；生产边缘限流、观测、真实并发压测和 Profile
产品页面 consumer 仍待完成。

- [`../../architecture/article-stats-and-public-cache.md`](../../architecture/article-stats-and-public-cache.md)：ArticleStats 公共计数、SSR hydration、HTML/CDN 缓存和 tracking 判断；其中的前端缓存合同 supersede V2 的旧 placeholder/15 秒读取描述。
- [`../../architecture/roadmap/article-stats-target.md`](../../architecture/roadmap/article-stats-target.md)：早期 ArticleStats 目标设计与决策背景；当前合同以相邻的公共缓存文档为准。
- [`article-view-counting.md`](./article-view-counting.md)：当前唯一 views 写协议；`ViewDedupeState`、ArticleStats、ViewerState 与 MetricEvent 同步事务，GraphQL 只返回 `tracked + state`。
- [`profile-view-counting.md`](./profile-view-counting.md)：Profile views 的当前唯一写协议；显式 mutation、稳定 actor identity、同步去重计数和有界清理。
- [`../../architecture/article-stats-and-viewer-state-sync.md`](../../architecture/article-stats-and-viewer-state-sync.md)：已实施的写后同步合同；mutation 返回完整公共 ArticleStats 与 owner-specific private state，前端不再使用 entity 中转 cache 与 per-article disabled observers。
- [`../../architecture/request-actor.md`](../../architecture/request-actor.md)：ViewTracker 消费的平台级 human/agent/crawler/unknown 分类；不在领域内重复分类。
- [Article Insights V1](../analysis/article-insights.md)：消费有效阅读及其他业务指标，形成小时趋势。

[演进记录索引](roadmap/README.md)
