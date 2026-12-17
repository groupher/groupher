# Documentation Roadmap

> 状态：current

本页只记录尚未完成的跨文档工作和生产验收，不承载具体设计，也不重复保存已经完成的历史清单。
当前合同由所属应用或 Feature 的 `README.md` 指向；迁移完成记录保留在 `migrations/`。

## In progress

- [文章互动的小时统计](feature/analysis/roadmap/article-interaction-hourly-metrics.md) 两批已在本地接入 GraphQL，覆盖小时末赞数、表情末值、长期趋势、去重人数和授权名单。
- [Assets Hub V3](assets-hub/roadmap/management.md)：资源管理、stats/quota 与删除链路继续实施；后续目标见 V4/V5。
- [Import](./import/README.md)：Cloudflare 生产迁移与 `home` 小样本 Preview/Apply 已验收；生产规模容量验证另行安排。
- [Web Analysis V2](umami/roadmap/dashboard-trends.md)：本地能力已实现，等待部署与后续阶段。
- [Interaction V5](feature/interaction/roadmap/synchronous-projection.md)：ViewTracker 迁出与 Audit 退役已落地，ReportFact/Moderation
  继续按独立设计推进。
- [Dashboard TanStack V3](./migrations/tanstack/dash/v3.md)：当前迁移批次。
- [Widget V1](widget/roadmap/embedded-runtime.md)：mock-first runtime 与 embedding protocol 已完成；生产 API、持久化和部署路由继续推进。

- [本地 seed 工具箱](architecture/local-seed-toolkit.md)：入口已接入，剩余跨进程恢复和完整验收。

## Planned

- [Observer 与 Passport V2](migrations/observer-passport-v2.md) 规划字段内默认复用权限事实、社区与平台范围隔离及 Findings 分组和证据浏览。
- [AI](./ai/README.md)：首期应用仍处于规划阶段。
- [多平台 OAuth 与账号绑定](auth/roadmap/multi-provider-accounts.md)：本地已接入 GitHub/Linux DO 登录、选名和手动绑定确认，真实浏览器已验证两平台换码与绑定；解绑已有本地实现与集成测试覆盖，真实浏览器复验尚未进行。剩余并发、错误换码、生产配置和完整验收。[OAuth V2 方案](auth/roadmap/provider-integration.md)的平台定义和展示映射已在本地收拢；完整回归、真实平台和生产验收仍待完成。
- [Post Merge](feature/post/roadmap/post-merge.md)：relation-based merge 仍为草案。
- [About 访客分布地图](feature/community/roadmap/about-visitor-map.md)：方案已确认，尚未实施。
- [Posthouse](./posthouse/README.md)：应用仍处于规划阶段。
- [Risk Center](./risk-center/README.md)：应用仍处于规划阶段。

## Production validation

- [共享评论实施记录](migrations/comment-reaction-snapshot-counts-implementation.md)：本地实施和验收已记录，生产切换另行验收。

- [Article View 计数](./feature/view-tracker/article-view-counting.md)：完成 Cloudflare crawler evidence、
  Edge rate limit、origin 收口、生产观测和真实并发压测。
- [Profile View 计数](./feature/view-tracker/profile-view-counting.md)：接入真实 Profile 产品页面，并验证
  “成功可见后触发”和 committed views reconciliation。
- [Article Insights V1](feature/analysis/article-insights.md)：完成生产调度、权限和 GraphQL E2E。
- [ArticleStats 与公共页面缓存](./architecture/article-stats-and-public-cache.md)：完成生产 telemetry、真实
  Cloudflare purge 和跨 PoP 验收。
- [Article Revision / Draft](feature/article/roadmap/revision-draft-target.md)：完成生产 cutover、全量重建与线上验收。
- [RequestActor](./architecture/request-actor.md)：补齐 signed crawler evidence、Edge/origin 收口和分类观测。
- [Press V1](press/roadmap/original-delivery.md)：持续验证 Phoenix-to-Press invalidation、Feed、Markdown、ETag 和 metrics。

## Architecture cleanup

- [Interaction V4](feature/interaction/roadmap/reaction-facade.md)：完成生产数据清理、旧表/旧字段删除与最终验收。
- [PublicCache historical facility](./architecture/public-cache-invalidation.md)：确认没有新的非 CMS 生产调用方后，
  删除独立 `PublicCache.Invalidation`、`PublicCache.Workflow` 和 `Jobs.PublicCachePurge`，避免长期维护两套
  durable delivery 状态机。
- [ORM 与数据库原语](./architecture/orm.md)：核对剩余 runtime `Repo.query*` 门禁。
- [TanStack Query 通用失效](./architecture/query-invalidation.md)：继续把业务 mutation 收敛到 owner revision，
  并补生产观测。
