---
name: grstack
description: 在 Groupher 做跨模块开发、排查故障、修改共享契约或执行端到端验收时使用。按任务选择对应的领域 skill 和验证步骤。为已有 worktree 准备 pnpm、Mix 依赖和构建缓存时也使用。
---

# GrStack

评估定位、功能取舍或跨模块体验时，先读[产品总览](../../../docs/product/README.md)和对应专题，再按当前工作树核对模块合同、实现与交付证据。涉及迁移时分开说明产品名称、现行行为和发布状态。

评估和实施都遵循[仓库协作约定](../../../AGENTS.md)。动手前先看目标文件已有的改动，以便交付时辨认本次修改的差异块。

CMS 门面与 Passport 命名遵循[命名规则](../../../docs/rules/naming.md)。公开门面及 Passport 全模块（含私有函数、宏、委托）禁用 `get_` 和 `load_` 前缀。直接写 `Passport.global_scope/1` 和 `CMS.community_passport_scope/2` 等资源名，按条件查询用 `community_by_slug/1`。改名同步调用方、seed 和测试，运行 `pnpm check:cms-facade-boundary`。

## 先复用共享基础设施

跨入口改动先按[共享入口原则](../../../docs/architecture/contracts.md#共享入口的设计原则)追踪声明、生成、执行与消费者。已有能力不足时优先改进原设施，避免为客户端新增平行的 Schema、权限表、校验 DSL 或 View。授权审查从 Schema 注入的首个守卫算起，按[字段内复用检查](../../../docs/architecture/passport-request-scope.md#凭据入口的复用检查)核对同一字段读取权限事实的次数，保留事务内复核。

## 优先跑通验收路径

- 根据用户要求，找出能证明目标已达成的最短流程及其环境前提。先跑通主流程，再查异常情况。验证写入时，从真实产品入口操作，然后以预期读者的身份刷新页面或重新读取，确认改动已保存。无关发现另行记录。
- 从需求中明确核心流程和完成条件。每次增加检查或扩大调查前，说明它对应哪个交付条件、失败会有什么具体影响。可选发现留待后续处理。
- 核心流程通过后，修复直接影响约定交付的问题，处理相关 CI 失败和有效的评审意见，完成用户要求的交接。尊重已经明确暂缓或排除的事项。
- 运行耗时验证前，记录待验版本的提交 SHA。若有未提交的改动，记录基准 SHA 和本次验证的完整补丁，包括相关新文件。验证结果须对应到这个版本。
- 扩大调查前，指出受阻的验收步骤、一个可检验的原因，以及能把它与另一种合理解释区分开的最小检查。说明哪种结果值得继续深挖。如果检查只能重现已知症状，就换一种能区分原因的检查，或先推进已获授权的独立交付项。
- 汇报进度时，说清新证据改变了哪个判断或排除了哪种可能、哪个验收步骤仍受阻，以及什么结果会改变下一步决定。指出仍可推进的交付项。提交前，单独核对本次要交付的改动，排除工作区里无关改动的干扰。
- 重跑全量测试前，说明哪项改动或新证据使上次结果不足，以及为什么针对性检查回答不了当前问题。迭代中运行针对性测试，在最终待验版本上运行要求的测试套件。

## 并行处理独立任务

只有用户明确要求使用子代理时，才判断哪些子任务适合并行。先确定共享契约。如果两个子任务无论哪个先完成，最终行为都一致、各自的检查都有效，就可以并行。给每个子代理明确的交付物、互不重叠的写入范围和验收检查。授权和 worktree 使用遵循仓库协作约定。

除了文件，还要考虑共享运行状态。例如，两项检查都要重置同一个测试数据库时，应隔离数据，或让检查依次执行，同时继续可并行的实现工作。出现新的依赖时，由主代理协调，其余工作继续。最后由主代理集成结果，端到端验证用户最初要求的流程。

<a id="prepare-worktree-dependencies"></a>

## 准备 worktree 依赖

为新建或已有的关联 worktree 准备开发、测试或 Dev Hub 运行环境时，先检查目标目录已有的依赖和可复用的缓存，再决定是否安装或编译。复用 pnpm store 和兼容的后端缓存；workspace 链接及可写构建产物归目标 checkout 自己使用。禁止把运行中的 checkout 指向其他 checkout 的可写构建目录。按[依赖准备流程](references/pr-integration.md#reuse-caches-without-mixing-checkouts)确认目标环境实际加载的是自己的代码，并说明复用了哪些缓存、哪些依赖或产物需要重新安装或编译以及原因。创建或切换 worktree 仍须遵循 AGENTS.md 的授权要求。

## 按任务选择项目指引

根据要验证的行为选择领域 skill，仅在符合触发条件时阅读相应流程。

| 任务                                                               | 入口                                                                                                                                                                                         |
| ------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 维护模块指南、版本历史、问题或想法                                 | [模块文档](../module-docs/SKILL.md)                                                                                                                                                          |
| 修改前端组件、路由或共享 Core                                      | [前端](../fe/SKILL.md)                                                                                                                                                                       |
| 新增或修改后端 Context API 或 GraphQL resolver                     | [后端规则](../../../docs/rules/be.md)、[Context 模块布局](../../../docs/rules/be-context-module-structure.md)、[resolver 边界](../../../docs/architecture/graphql-resolver-boundary.md)      |
| 修改 GraphQL 执行入口、身份或预算                                  | [GraphQL 执行入口与请求预算](../../../docs/architecture/graphql-execution.md) · [验收矩阵](../../../docs/infra/tooling/validation.md#graphql-验收矩阵)                                       |
| 新增 GraphQL 分页字段或修改调用方选集                              | [分页合同](../../../docs/architecture/pagination.md) · [GraphQL 开发维护](../../../docs/architecture/graphql-execution.md#开发维护)                                                          |
| 核对后端改动实际执行的 SQL、事务耗时与热点性能                     | [后端 SQL 与性能验收](../backend-sql-performance/SKILL.md)                                                                                                                                   |
| 验证 A、B 两个环境的并行开发                                       | [双 worktree 验收流程](../../../docs/infra/tooling/acceptance/two-worktrees.md)                                                                                                              |
| 设计、修改或排查任一 Context 的 Passport、准入、读取范围或状态转换 | [Gate 与 Lifecycle](../gate-lifecycle/SKILL.md)                                                                                                                                              |
| 修改可重试的 CMS 写入或其副作用                                    | 按需查阅 [Command 契约](../../../docs/architecture/cms-command.md)、[确认与恢复](../../../docs/architecture/cms-command-confirmation.md)、[Outbox](../../../docs/architecture/cms-outbox.md) |
| 处理资源归属或内容发布                                             | [CMS 资源](../cms-assets/SKILL.md)或[内容发布](../content-publisher/SKILL.md)                                                                                                                |
| 导入单条内容或审核并应用 Docs 数据集                               | [内容导入](../import/SKILL.md)                                                                                                                                                               |
| 处理本地服务、浏览器登录身份或测试资源                             | [Dev Hub](../dev-hub/SKILL.md)、[本地登录诊断](../dev-hub/references/local-auth.md)、[测试数据](../seed/SKILL.md)                                                                            |
| 在克隆数据库上演练 schema 迁移及恢复                               | [数据库迁移演练](../db-migration-rehearsal/SKILL.md)                                                                                                                                         |
| 验收 Community 用户流程或回收本轮资源                              | [浏览器验收](references/verify-community.md)、[资源清理](references/test-cleanup.md)                                                                                                         |
| 验收 PR 指定版本、按要求分批提交或审查源码文档                     | [PR 验收](references/pr-integration.md)、[分批提交](references/commit-split.md)、[源码文档审查](references/codedoc-audit.md)                                                                 |

## 围绕契约设计

用 CodeGraph 追踪真实入口，找到已有能力、有代表性的调用方和对应测试。开发功能时，优先在职责匹配的现有 API 上扩展。修复缺陷时，从受影响的入口复现。重构时，列出需要保留的可观察结果、错误行为及受影响的调用方。只有当前需求能说明一项共享抽象的职责时，才引入它。新增或移动模块、引入依赖前，明确所属运行环境、业务归属和调用方可使用的入口。遵循目标目录的局部约定和文件放置规则。遇到生成文件，找到生成它的源定义。按需查阅[应用边界](../../../docs/architecture/apps.md)、[后端 Context 布局](../../../docs/rules/be-context-module-structure.md)和[跨运行时契约](../../../docs/architecture/contracts.md)。

修改共享契约时，说明值由谁产生、在哪里转换、各调用方如何使用。给出最小改动，以及能发现调用方误解契约的检查。仅当方案选择会改变行为或职责归属时，才展开比较。

## 数据库列命名

分类列命名为 `type`，需要领域限定时使用 `*_type`。数据库列名的任何位置、任何大小写都不得包含 `kind`。直接重命名列，并在同一次切换中更新所有读写方；不保留别名、双写或回退读取。参见[命名规则](../../../docs/rules/naming.md)。在当前 checkout 所属且已完成迁移的数据库上，从 `backend/api` 运行 `MIX_ENV=test mix lint.db_columns`。CI 检查 API 和 Press 的最终 PostgreSQL catalog、Press schema 测试及 D1 migrations。已应用的历史迁移须保持可重放。

## 数据库访问

后端应用代码和测试禁止手写原生 SQL。读写、准备测试数据和断言都使用 Ecto schema、查询、changeset 和事务。判断与写入必须原子执行时，使用 Ecto 行锁。禁止向 `Repo.query`、`Repo.query!` 或适配器查询函数传入 SQL 语句，也不得在 `fragment` 中嵌入完整语句。数据库时钟等数据库专有的标量表达式，只放在确实需要它的最小 Ecto 表达式内。变更 schema 使用 Ecto migration DSL。若 DSL 无法表达所需操作，实施前在迁移计划中列出具体 DDL。

全局报表、后台领取和测试清理按[后端测试隔离](references/backend-test-isolation.md)核对。用 `pnpm report:backend-test-deletes` 盘点疑似整表删除。

<a id="reproduce-at-the-reported-entry-point"></a>

## 从报告问题的入口复现

记录原始输入、观察到故障的入口、预期和实际结果。修复前，用针对性测试或可重复的运行时操作复现。如果只在内部探测中观察到失败，先验证真实入口是否能产生相同的前置条件，再判定为产品缺陷。修复后，用相同输入重做原始操作，核对结果。

调试本地应用时，用 Dev Hub 确认正在运行的 checkout 和服务状态，管理受影响的服务并获取产品的规范 HTTPS 地址。在同一环境比较不同角色时，每个角色使用独立的浏览器配置文件。验证 A/B 环境的 cookie 隔离时，则在同一个浏览器配置文件里用两个不同账号分别登录两个环境。从 A 登出后刷新 B，确认 B 仍是原用户；重新登录 A，再从 B 登出并刷新 A，确认 A 仍是原用户。若验证 OAuth 本身，要走相应服务提供方的登录或回调流程。

验证权限边界时，让持有所需授权和缺少该授权的用户对同一资源执行同一操作。如果请求被拒绝，先核对操作者、资源范围和操作，再更改授权。服务调用认证失败时，单独追踪服务身份。若验收邀请接受流程，让邀请保持待接受状态，再通过产品界面接受。

回顾历史问题时，已有的失败记录若包含输入、断言和结果，可以直接引用。说明哪些属于历史证据，哪些检查是本次重新运行的。如果无法复现，指出缺失的条件，把推测的原因标为假设。

## 清理本次交付的改动

只有任务产生待交付的差异时才做清理。检查涉及的差异块和新文件，清理未使用的辅助函数、冗余的转换或回退逻辑，以及重复显而易见信息的注释和文字。删除代码前核对调用方及契约要求，保留解释非显然约束的理由。如果职责归属、公开行为、错误语义或副作用发生变化，对照实现检查受影响的模块文档、API 注释和流程图。更新过时说明，遵守相关目录的文档要求。若任务要求全面审查源码文档，按[源码文档审查流程](references/codedoc-audit.md)执行。清理后重跑受影响的检查。

跨 E2E、SSR、SQL、Bundle 或 Load 的入口从[业务场景验收指南](../../../docs/infra/tooling/acceptance/scenarios.md)开始，用 `pnpm scenario:affected` 查看计划，再用 `pnpm scenario:run` 执行所需检查。

## 按行为汇报验证证据

按[验证指南](../../../docs/infra/tooling/validation.md)选择检查并汇报结果。涉及高风险变更时，遵循其中对应的要求。

验证本地权限时，记录本轮运行、用户别名和角色、目标资源，以及每个操作者执行的操作和结果。说明哪些会话已关闭，哪些测试数据或授权仍保留。任务包含清理测试数据时，先预览影响，再执行。报告中不得包含凭据或会话引用。

## Agent 日常验证与只读查询

- 先查本树已有证据。已接入 TestGraph V1 时，获授权的本地后端日常验证默认使用 `pnpm verify:affected --backend --testgraph`，每次复用本树默认周期。用 `node scripts/testgraph/continuous.mjs` 查默认周期，命名周期用 `node scripts/testgraph/continuous.mjs <名称>`。只读查看失败、回放与时效。局部通过仍待验证，不为查状态重跑。
- 最终交付使用 `pnpm verify:affected --backend --testgraph --finalize`。核对 `acceptedCurrent: true`，另外完成任务要求的 SQL、场景和正式 CI。独立任务可在每次命令使用同一个 `--continuous <名称>`，命名周期完成后换新名称。单次退出连续反馈加 `--no-continuous`，原生回退去掉全部 TestGraph 参数，保留范围及未决失败。独立全量 `--full` 不关闭周期。
- 查询实时进度时，使用启动时打印的 `verificationId` 和 `attempt`，或用 `node scripts/testgraph/read.mjs active` 确认本树对应的 `id` 和 `attempt`。用 `node scripts/testgraph/read.mjs <verificationId> <attempt> summary` 查摘要，按需将末项换为 `impact` 或 `diagnostics`。重试后重新核对，运行目录名不能当作 verificationId。
- 验证结束后再查本树 `.playwright/testgraph/<运行 ID>/result.json`。stale 或规划回退可能没有 V3 计划，此时以本地终态收据为准。
- 通过 Dev Hub MCP 查询时先用 `tools/list` 确认工具。`devhub_status` 查服务和活动验证，`devhub_impact` 查范围、优先原因与回退，`devhub_verification` 查进度、首败和时效，`devhub_diagnostics` 查断言预期和实际值。按需用游标或首败 errorId 展开。函数关系用 CodeGraph，业务数据用获授权的产品 MCP。
- 查询不启动服务、不重算、不跑测试。Hub 离线时说明离线，改读本地收据。仅明确要求历史时传 `history: true`。过期、缺失或漂移时报告缺口，身份冲突或越权直接拒绝。采集完整、本轮预测匹配均不能授权 L3/L4 或减少必测项。未接入或观测异常时按[验证指南](../../../docs/infra/tooling/validation.md)恢复原生入口，保留原范围和失败。详见[观察收据与复核条件](../../../scripts/testgraph/README.md)。
