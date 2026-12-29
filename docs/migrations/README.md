# Migrations

> [内容引用与一跳关系图实施计划](mentions.md)是新目标。下方 MentionsGraph 既有验收只作实现记录。

> 状态：current

本目录保留跨应用或跨框架的阶段性迁移记录；稳定的当前合同应回到所属应用、Feature
或 Architecture。

- [Public Contract V2.1 执行计划](public-contract-simplification.md)记录重复查库证据、共享能力目录和切换顺序，实际结果见[验收记录](evidence/public-contract-v2.1-validation.md)。

- [Public Contract V2](public-contract-v2.md)记录统一 GraphQL 合同、API 与 MCP 独立授权、动态选集和 P0 至 P9 批次。
- [Dash 原地升级为 Workspace](dash-to-workspace.md)：已在本地实施 Home、CMS、Insights、Dash 四个 Tab，记录路由归属、布局复用与验收结果。
- [业务场景验收实施计划](business-scenarios.md)按 BS0～BS8 组织跨服务验收、业务场景、联合反例和性能验证。
- [Interaction SQL、EventHub、Search、Subs 与 Messaging 实施总计划](interaction-search-eventhub.md)统一跨项目依赖、联合切换与 B0～B6 测量节点。
- [FrontDesk Project 与 Search](frontdesk-project-search.md)及 [QueryBuilder](query-builder.md)列出资源提取、查询、索引和匹配的实施顺序。

- [Messaging 统一与渠道投递](messaging.md)规划 MSG0～MSG6，区分前序 Notices 合同和目标 Notification、Accounts.Inbox、DeliveryMan。

- [Subs 主动订阅实施计划](subs.md)覆盖关系迁移、资源与话题匹配、消息投递和清理。

- [EventHub 重构实施计划](event-hub.md)规划 E0～E8 的基础设施统一、分批切换、性能验收和旧路径清理。

- [Observer 与 Passport 重构计划](observer-passport.md)、[并行执行计划](observer-passport-execution.md)及[实施基线](observer-passport-baseline.md)覆盖权限边界、数据库归属、诊断事务、共享 Findings 与逐批验收。

- [Article、Comment 与 Reaction 的并发写入和头像预览](reaction-locks-and-member-previews.md) — 热点锁诊断、互动准入和有界预览合并刷新的待实施方案。

- [社区 API token 与 GraphQL 开放方案](community-api-tokens.md)及[权限与字段清单](community-api-tokens-inventory.md)。五批实现及验收说明，覆盖 Passport、Gate、入口切换和 Dash 签发。
- [GraphQL API 域名收口](graphql-api-domain.md)记录统一入口、调用方、Cloudflare 限流、切换验收及问答。
- [Community 讨论列表首屏 SSR 修复](./community-pagination-ssr-fix.md)：请求设备分类、分页位置恢复、公共缓存隔离与 CI 原始 HTML 冒烟。
- [Comments、Replies 与 Reaction 快照和计数收口](./comment-reaction-snapshot-counts.md)：共享 Doc 评论、原子 count/快照、正文准入/审核/删除、folded 与 replies UI 已在工作区实现；[本地验收与 B5 发布剩余项](./comment-reaction-snapshot-counts-implementation.md) 单独记录，不提供旧数据回填或旧逻辑 fallback。
- [账号物理删除与评论摘要核查](./comment-account-deletion-audit.md)：保留无 guard 时的 CASCADE 摘要漂移诊断；后续 [物理删除封闭方案](./comment-account-physical-deletion-block.md) 已在工作区实施并验收，未部署。受控删除/匿名化仍待独立设计。
- [并行测试 pending 原因审计](./comment-pending-concurrency-audit.md)：确认 Sandbox 外层事务与 MentionsGraph 全局版本行争用，保留原始 PostgreSQL 错误及真实提交并发对照；后续测试隔离另列，未发布。
- [共享评论测试隔离与联合验收](./comment-test-isolation.md)：MentionsGraph 已完成本地联合验收；调整 TestMate 的默认调度和显式 async 写入用例，保留真实连接并发测试，运行结果单列；未发布。
- [MentionsGraph 当前关系合同](../feature/article/mentions-graph-sync-contract.md)：2026-11-07 工作区简化实现；本目录较早的 Mentions set、初始化和正文 token 描述均是对应时点的历史审计，不属于新版本发布步骤。
- [Comments / Replies / Reaction B0 基线](./comment-reaction-snapshot-counts-inventory.md)：保留实施前静态读写清单、时间口径、Doc owner 约束设计和42个具名 case；后续授权、实现与运行证据见实施记录，不覆盖原快照。
- [Comments B0 固定输入复核](./comment-reaction-snapshot-counts-snapshot-review.md)：固定正文/SHA、全部相关变化与遗漏覆盖映射，以及捕获后差异；不宣称实时工作区已验收。
- [FrontDesk 与 Query 读取边界收口](./frontdesk-query-convergence.md)：单资源、批量转发、list/pagi、统一查询能力合同与资源加载 lint；整改已实施，验收见本文档与执行记录。
- [FrontDesk Article 读取统一与版本接口](./frontdesk-article-unification.md)：Article 普通读取、版本入口、GraphQL 和下游调用方已在工作区切换为统一 Article；保留实施范围及本地验证记录，未发布。
- [Gate 读取与操作准入收口](./gate-admission-convergence.md)：复用当前 Gate 合同，补齐调用覆盖、唯一可见集合和跨入口验收；整改已实施，验收见执行记录。
- [旧内容 Audit 链路退役](./legacy-content-audit-removal.md)：已执行静态扫描，列出旧外部接口、配置、前后端消费者与替代/切换清单；实现待执行。
- [旧 Audit 逐文件扫描](./legacy-content-audit-inventory.md)：逐文件证据与保留分类。
- [ErrorCat 全链路收口](./errorcat-chain-convergence.md)：领域错误、FrontDesk 错误传播与协议 formatter 的收口方案及实施结果，不擅自扩展 GraphQL 输出合同。
- [基础模块清理与源码文档审计](./backend-foundation-cleanup-and-codedoc.md)：已核实的兼容层、死代码候选、错误示例/调用图，以及 F/G/E/N/D 批次依赖与退出条件。
- [基础模块源码文档清单](./backend-foundation-codedoc-inventory.md)：166 个文件范围的 AST 候选清单，逐模块列出缺注释、隐藏文档与示例覆盖；不等同于违规判定。

- [`tanstack/`](./tanstack)：Community、Landing、Inspire Me 等应用的 TanStack rewrite。
- [Policy Boundary 修复](./policy-boundary-fix.md)：清理 Policy 中的隐式加载、配置读取、重复决策和副作用，并收敛 Gate、Facts 与领域 capability 边界。
- [CMS Command Receipt 重构](./cms-command-receipt-refactor.md)：从 `CommandReceipt.run_user_command/8`
  迁移到 `CMS.Command`、统一结果恢复并移除产品端 replay 状态。
- [AccountRef 链路移除](./account-ref-removal-fix.md)：将客户端重复使用的 `accountRef` 收敛到不可变且唯一的 `login`，保留服务端 `user.id` 关系和可变 `nickname` 展示。
- [CMS Command 入口、用例命名与 Elixir block style 修复](./cms-command-entry-and-naming-fix.md)：纠正
  facade/Command 边界，清理重复 use-case 命名，并增加折行 inline `do:` 的仓库约束。
- [CMS Command、Gate、Lifecycle 与 Persistence 边界](./cms-command-gate-lifecycle-persist-boundary.md)：统一
  写入入口、授权与状态职责，盘点遗漏的 Command，并收口 Writer/Persist 边界。
- [CMS Context Module Refactor](./cms-context-module-refactor.md)：按照 context module rule 盘点
  Commands、Query、Persist、Effects、Workflow、Lifecycle、Projection 及 Assets、DocTree、ContentImport
  的后续重构和验收范围。
- [CMS Command Phase 5：Legacy Mutation 分类与迁移](./cms-command-phase-5-legacy-workflows.md)：详细分类
  Tag/TagGroup、Assets 与后续 CMS mutation，冻结 one-shot、Receipt、领域 workflow、Outbox identity 和验收边界。
- [CMS Assets：现状审计与独立重构完成记录](./cms-assets-refactor.md)：单独梳理 Assets 的用户 Command、Query、Persist、Article refs、Upload、Provider 和 Replacement workflow，以及已完成的 workflow recovery、partial-success 与 lease 收口结果。
- [CMS Facade 边界修复](./cms-facade-fix.md)：Context 根 Facade、internal capability、Outbox 与结构门禁的阶段性修复记录。
- [CMS DocTree / ContentImport：现状审计与独立重构计划](./cms-doctree-refactor.md)：单独梳理 Docs tree、publish/trash workflow、ContentImport Job、Gate、事务 owner、identity/recovery 和目标目录边界。
- [Passport Permission 与 Community Admin](./passport-permissions-refactor.md)：权限合同、Admin 关系与请求、非 Doc 本站 Trash、Admin 请求通知生产者的实施与验收边界。
- [Messaging Notices 与 Inbox 收口](./messaging-notices-refactor.md)：通用 Notice / Dedup、双流 Inbox 及现有生产者 / 消费者切换；M1 / M2 已有本地实现，尚未发布。
- [Docs Mirror Fix：正文共享与站点编排分离](./docs-mirror-fix.md)：目标已确认、工作区局部实现；整体依赖 Passport → 修改历史 / Diff → co-authors，公共读取子批次可提前发布，实施与专项验收见下项。
- [Docs 公共读取 Scope 收口](./docs-public-read-scope-fix.md)：R0–R3 [本地实施与验收](./docs-public-read-scope-implementation.md) 完成，17 文件 173 项通过，未部署；用户确认无已知外部 cursor 消费者、Y 保留状态卡；须满足 R0–R3 全部相关退出条件并保持管理 / insights、普通 Article 写入保护、非 Doc cursor 兼容及实际客户端 4203 恢复后才可提前发布，不代表 D2 整体完成。
- [Docs 独立发布队列与去 Branch 重构](./docs-publish-queue-refactor.md)：待实施的每站点唯一发布队列、审核增量 diff、队列预览和原子 Release；新合同从空 Docs 数据启动，不迁移旧内容与讨论。
- [CMS Command 客户端 Identity 边界修复](./cms-command-client-identity-fix.md)：保留 GraphQL
  `commandId`，将创建、retry 复用和 unknown outcome 恢复统一收回 mutation executor。
- [Backend Business Return Shape 收敛](./backend-business-return-shape.md)：统一业务层
  `{:ok, value}` / `{:error, reason}` 返回协议，扫描并分批清理裸 `:ok` 与混合 `with` 形状。
- [Backend 非 Commands 写入口审计](./backend-non-command-write-entry-audit.md)：在已完成的
  Accounts/Messaging 21 个显式 Command 之外，记录 job、maintenance、workflow、facade 与 transaction
  owner 的简化决策；默认保留现有 owner，只迁移真正的顶层业务 Command。
  Command 化分类已收口；新增授权、状态、错误与事务边界的定点复核要求，不恢复全仓证明型 manifest。
- [Article Binding 命名与存储重构](./article-binding-naming-and-storage.md)：统一
  `ArticleBinding`、`ArticleView`、`Articles.Bindings` 命名，收拢 FrontDesk 路径边界，并规划物理表重命名。
- [Backend Read / Write Owner 命名与职责修复](./backend-read-write-owner-naming-fix.md)：已完成禁止含糊
  `Read` / `Reader` / `Write` / `Writer` 名称的 gate；`Profiles.Read` 与 Interaction Projection 的职责拆分是
  文档中的后续目标，不应误读为全部完成。
- [Profile ViewTracker](./profile-view-tracker.md)：Profile view 显式 mutation、稳定 actor identity、
  滑动窗口去重、同步计数、有界清理和旧 ProfileVisit Job 删除的实施记录；当前合同见
  [`feature/view-tracker/profile-view-counting.md`](../feature/view-tracker/profile-view-counting.md)。
- [PR 594 review remediation](./pr-594-review-remediation.md)：本次架构重构 review 问题的核实、
  长期修复方式、验证证据与远端收敛状态。
- [Alias 与 Strict Null 修复记录](./alias-and-strict-null-remediation.md)：记录后端 alias 规则归属修正、
  前端 `strictNullChecks` 启用与清零结果，以及 React Doctor、Credo 和 GraphQL 合同的后续批次。
- [Backend Direct Repo Boundary](./backend-direct-repo-boundary.md)：盘点 96 个受保护边界中的直接 Repo finding，
  并按 Support、resource resolution、Persist ownership 与 Comments replay 拆分迁移。
- [Backend Cyclomatic Complexity](./backend-cyclomatic-complexity.md)：26 个复杂函数已按一致性/副作用、
  查询、校验与 seed 分批完成具名拆分；22 个文件的 `CyclomaticComplexity` finding 已从 26 个降至 0。
