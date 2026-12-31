# Architecture 演进记录

> 状态：current

当前用法见[模块入口](../README.md)。

- [TestGraph 测试影响分析与增量索引](testgraph.md)（T3 统一影响分析、连续开发对照与 CI Validate 审计并行推进），承接 [V3 增量验证](incremental-verification-v3.md)。
- [TestGraph 架构精简评审](testgraph-simplification.md)记录重复维护点、精简优先级及必须保留的独立验收边界。
- [CI 耗时与全栈场景优化计划](ci-critical-path.md)记录历史耗时、慢场景、工具选型和后续对照方法。
- 业务场景验收的[总体架构](business-scenarios.md)、[运行环境](business-scenarios-environment.md)和[覆盖率、报告与 Dev Hub](business-scenarios-observability.md)，见[实施计划与场景清单](../../migrations/business-scenarios.md)。
- [EventHub 设计与接入](event-hub.md)、[运行合同](event-hub-execution.md)及[观测设计](event-hub-observability.md)，阶段任务见[实施计划](../../migrations/event-hub.md)。
- [ArticleStats 早期目标与后续统计边界](article-stats-target.md)
- [ArticleStats / View 全链路审计与收口清单](article-stats-view-chain-audit.md)
- [后端模块重组](backend-module-reorganization.md)
- [CMS Facade 与实现目录收口](cms-facade-directory.md)：CMS internal capability Facade 的历史拆分与实施记录。
- [CMS 从编辑到发布的架构审查与重构顺序](cms-flow-review.md)：现状、待决契约、实施依赖与兼容退出条件。
- [CMS Command V3：Confirmation 与结果投影边界](command-confirmation.md)
- [Resolver 调用的 Context 接口命名盘点](resolver-context-api-naming-audit.md)

- [GraphQL fragment 与类型文档迁移](graphql-fragments.md)
- [Markdown 渲染与 bundle 方案](markdown-rsc.md)
- [Resolver 与 Context 后续修复](resolver-context-fix.md)
- [Yarn 到 pnpm 迁移](yarn-to-pnpm.md)
