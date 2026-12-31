# Architecture

> 状态：current

本目录记录跨应用或跨领域的工程规则、架构决策和技术迁移。能够明确归属于某个业务领域
或独立应用的文档，应放入对应目录。

- [匿名用户与投稿凭据](guest-identity.md)（planned）记录请求主体、用户隔离、首签与续期协议。

- [`command-operation-identity.md`](./command-operation-identity.md)：Command/Pipeline 统一操作身份的设计与部分实施记录，验收边界见正文 §9。涵盖后台操作 UUID owner、change/2、事件入口统一生成 dedupe_key、Outbox 去重与事务验收；不保留历史兼容协议。

- 工程规则统一收录在 [`docs/rules/`](../rules/)，入口见 [`be.md`](../rules/be.md) 与 [`fe.md`](../rules/fe.md)。
- [`apps.md`](./apps.md)：独立运行应用、平台能力和业务 Feature 的划分原则。
- [`external-services-local-runtime.md`](./external-services-local-runtime.md)：外部依赖服务的本地等价实现、统一 Dev Hub 编排和线上/本地运行时边界。
- [`graphql-mock-server.md`](./graphql-mock-server.md)：本地 GraphQL Mock Server 的职责、E2E 使用场景及其与正式 SDL 的关系。
- [`backend-context-convention-over-configuration.md`](./backend-context-convention-over-configuration.md)：
  Backend Context、Facade、Owner 和可执行 lint 的通用设计。
- [`backend-effects-and-job-contract.md`](./backend-effects-and-job-contract.md)：Effects、durable Job payload
  和 Worker 调用边界。
- [`bundle-size/`](./bundle-size)：产物体积基线与优化记录。
- [`performance/`](./performance)：复杂度与性能审计。
- [`query-store-boundary.md`](./query-store-boundary.md)：Query、Store、Draft 与缓存边界。
- [`query-invalidation.md`](./query-invalidation.md)：TanStack Query typed target、领域 key resolver 与通用失效 executor。
- [`frontend-account-passport-gate.md`](./frontend-account-passport-gate.md)：AccountStore、Passport、前端 Gate 与各应用的认证策略。
- [`passport-request-scope.md`](./passport-request-scope.md)：communityActivity 与 communityActivityStats 字段内的 Community scope 传递已实施，Article Action 待接入。
- [`account-identity.md`](./account-identity.md)：`login`、`nickname`、`user.id` 的身份边界。
- [Phase 0 · 后端统一导出 GraphQL 操作合同](roadmap/graphql-operation-contracts.md)：MCP 扩展前的跨端生成方案与验收。
- [Contracts 维护清单](contracts-maintenance.md)记录生成、检查、机器报告及跨模块职责。
- [`contracts.md`](./contracts.md)：跨运行时 contract 的归属、生成、freshness 与 Gate Action 目标合同。
- [`protocol-constants.md`](./protocol-constants.md)：前端裸写协议字符串的历史审计和现有归属记录。
- [`policy.md`](./policy.md)：后端 Policy 的准入决策职责，以及与 Gate、Lifecycle、Config、Workflow 和 Persist 的边界。
- [`orm.md`](./orm.md)：`Helper.ORM` namespace、Ecto 默认写入、AdvisoryLock API 与裸 SQL 边界。
- [GraphQL 执行入口与分页成本治理](roadmap/graphql-execution-and-pagination-cost.md)（执行入口已上线）。现行合同见 [GraphQL 执行入口与请求预算](graphql-execution.md)，生产证据见 [入口切换记录](graphql-endpoint-inventory.md#生产入口切换记录)，计分证据见 [回放与 SQL 基线](roadmap/graphql-complexity-baseline.md)。
- [`pagination.md`](./pagination.md)：统一 offset/cursor 分页、Flop adapter、Lite read model、领域 Query 目录与 N+1 门禁。
- [`article-stats-and-public-cache.md`](./article-stats-and-public-cache.md)：ArticleStats 公共计数、SSR hydration、HTML/CDN 缓存和 tracking 判断。
- [`roadmap/article-stats-target.md`](roadmap/article-stats-target.md)：ArticleStats 模型 direct-cutover 的历史设计记录；
  当前合同以 `article-stats-and-public-cache.md` 为准。
- [`article-emotion-counts.md`](./article-emotion-counts.md)：emotion typed-row 和 GraphQL 改名的历史
  direct-cutover 记录。
- [`../feature/view-tracker/article-view-counting.md`](../feature/view-tracker/article-view-counting.md)：Article view 当前唯一写协议、actor-specific 阅读资格、同步 UPSERT 与未来高流量方案的另立版本门槛。
- [`article-stats-and-viewer-state-sync.md`](./article-stats-and-viewer-state-sync.md)：已落地的 Article 写后完整 ArticleStats、owner-specific private state、前端 owner-wise merge 与多 surface 同步合同。
- [`roadmap/article-stats-view-chain-audit.md`](roadmap/article-stats-view-chain-audit.md)：ArticleStats/View 已实施的历史
  全链路审计与收口记录。
- [`request-actor.md`](./request-actor.md)：平台级 human/agent/crawler/unknown 请求主体分类能力。
- [`public-cache-invalidation.md`](./public-cache-invalidation.md)：PublicCache tag/provider 约束及历史独立
  invalidation 状态机；CMS 当前可靠投递以 `cms-outbox.md` 为准。
- [`resource-loading-boundary.md`](./resource-loading-boundary.md)：CMS resource loading 合同。
- [`cms-query.md`](cms-query.md)：CMS Reader/List 向 Query、Store/Facts、Projection 收口，以及与 FrontDesk 的互补边界。
- [`cms-context-module-architecture.md`](./cms-context-module-architecture.md)：CMS Context 的 specialization、ownership、调用路径与共享基础设施边界；通用模块结构见 [`be-context-module-structure.md`](../rules/be-context-module-structure.md)。
- [本地 seed 工具箱](./local-seed-toolkit.md)（提案）：本地 fixture 命令、Context 调用、重试和回收。
- [`cms-multi-entry-boundary.md`](./cms-multi-entry-boundary.md)：GraphQL、CLI、MCP 与 Plugin 复用同一 CMS facade 和领域用例的多入口架构。
- [GraphQL 执行入口与请求预算](graphql-execution.md)：Phoenix 路由职责、请求合同、成本门禁和切换顺序。
- [`graphql-resolver-boundary.md`](./graphql-resolver-boundary.md)：GraphQL resolver 越界审计、目标职责和 R1-R5 完成结果。
- [EventHub 设计](roadmap/event-hub.md)、[可靠性合同](roadmap/event-hub-execution.md)与[迁移计划](../migrations/event-hub.md)规划跨领域事件统一，尚未实施。
- [CMS Domain Outbox](cms-outbox.md) 说明领域事件如何交给 Oban Worker，以及 Workflow 如何处理投递与重试。
- [互动事件批量消费与故障恢复](cms-outbox-batch-consumption.md) 说明 `InteractionDispatcher` 如何分发待办，以及各消费者如何合批、确认和恢复。
- [`cms-command.md`](./cms-command.md)：CMS 用户写命令、Receipt 幂等与 Confirmation 边界。
- [`cms-write-boundary-contract.md`](./cms-write-boundary-contract.md)：CMS Command 的 receipt/write/workflow
  pipeline 目标合同、Gate/事务边界、编译后 contracts 与纯 Elixir 调用图检查，以及当前实现与自动化缺口。
- [`cms-command-confirmation.md`](./cms-command-confirmation.md)：Confirmation codec、Receipt JSON、
  recovery 与 retention 子协议。
- [`roadmap/command-confirmation.md`](roadmap/command-confirmation.md)：Confirmation 与提交后 result builder 的历史实施记录；
  当前合同已合并到前两篇。
- [`content-publisher.md`](./content-publisher.md)：Plate/Markdown 到 canonical BodyBag、可信 Node
  Publisher、delegated user、service capability，以及 Docs、Article、Comment 原子写入的当前合同。
- [`../ideas/collaborative-editing.md`](../ideas/collaborative-editing.md)：多人富文本编辑的子应用边界、Phoenix 持久化、审阅发布交接与全链路 POC 验收合同（方案，未实施）。
- [`ci-contract-gaps.md`](./ci-contract-gaps.md)：GraphQL operation、Command Receipt、Outbox、scope、并发与分页的 CI/测试覆盖缺口及门禁计划。
- [`error-cat.md`](./error-cat.md)：领域错误目录、全局注册和协议边界。
- [`orm-raw-sql-inventory.md`](./orm-raw-sql-inventory.md)：仍需保留或收口的裸 SQL 清单与 owner 判断。
- [`domains.md`](./domains.md)：主要业务领域的命名、职责和详细设计入口。
- [`seo.md`](./seo.md)：搜索索引与规范 URL。
- [`ssr-theme.md`](./ssr-theme.md)：SSR 首次绘制主题边界。

[演进记录索引](roadmap/README.md)

前端宿主共享的导航和样式约定见 [Platform](platform/README.md) 与 [Tailwind](tailwind/README.md)。
