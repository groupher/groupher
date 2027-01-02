# Change validation guide

Use this guide to select checks for a change. Commands are starting points, not a guarantee of coverage: trace the affected behavior and consumers, then include the relevant tests and contracts. Run commands from the repository root unless a different directory is specified. Current scripts and workflow configuration remain authoritative.

## Matrix

| Change                                  | Start with                                                                                                                                                                                                                                              | Expand when needed                                                                                                                                                                                                                                                                                  |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Frontend application or shared Core     | Run the owning workspace's `lint` and `type-check`, and focused Vitest tests for changed behavior. For example, `pnpm --filter @groupher/frontend-core run type-check` and `pnpm exec vitest --config frontend/core/vitest.config.mts run <test-file>`. | Trace shared Core consumers and check affected hosts. Validate meaningful UI, routing, responsive, and interaction changes in a browser; use `/home/xx` for data-dependent community flows and put screenshots under `.playwright/`. Route generation may change generated files: review that diff. |
| Phoenix API and CMS                     | From `backend/api`, run focused `mix test <test-file>`, `mix compile --warnings-as-errors`, `mix lint.style`, and `mix lint.context`; check formatting of changed Elixir files.                                                                         | Include affected callers, authorization, persistence, concurrency, and GraphQL tests as appropriate. The backend CI also checks pipeline inventories and fresh-database migrations and runs the broader test suite.                                                                                 |
| GraphQL Schema、调用方或执行合同        | 根据[实质改动范围](#graphql-验收矩阵)选择专项检查。                                                                                                                                                                                                     | 追踪受影响的 Schema、操作、变量、身份及调用方。                                                                                                                                                                                                                                                     |
| Documentation or architecture rules     | Run `pnpm run docs:check` when its documentation or architecture checks apply; review links and changed text.                                                                                                                                           | For a changed scanner, run its focused tests and distinguish report-only inventory from a strict check. `docs:check` aggregates several architecture checks, not just documentation.                                                                                                                |
| Dev Hub local runtime and configuration | Run `pnpm --filter @groupher/local-dev-hub run test` and `pnpm --filter @groupher/local-dev-hub run type-check`; keep real Hub and Portless smoke checks manual.                                                                                        | Cover migration safety, managed environment precedence, service startup contracts, and canonical HTTPS routing.                                                                                                                                                                                     |
| Other workspace or service              | Inspect that workspace's `package.json`, README, and relevant workflow; run its applicable lint, type-check, and focused tests.                                                                                                                         | Include shared contracts and dependent services when their behavior changes. Python and Elixir services have their own toolchains.                                                                                                                                                                  |

For Gate or Lifecycle changes, consult `.agents/skills/gate-lifecycle/SKILL.md` for the additional flow and test boundaries. For frontend work, consult `.agents/skills/fe/SKILL.md`.

For retryable CMS writes, start with the [Command API and ownership](../../architecture/cms-command.md). Apply the [Confirmation recovery scenarios](../../architecture/cms-command-confirmation.md#10-可观测性与验收) when identity or result recovery changes, and the [Outbox failure scenarios](../../architecture/cms-outbox.md#8-测试合同) when effects or delivery change. These documents own the domain-specific acceptance requirements.

For repeatable Community browser acceptance, use the [feature map](acceptance/README.md). Its initial journey verifies reading a prepared published Post through the list, preview and detail UI; it does not establish publishing-UI or draft-editing coverage. Record the journey result, evidence and fixture cleanup separately from static checks.

## 业务场景验收

用 [统一场景验收](acceptance/scenarios.md) 按业务 ID 选择 E2E、SSR、SQL、Bundle 和定期 Load。涉及共享 Query、Fragment、依赖与预算时，核对计划命中、实际样本和报告来源。

## GraphQL 验收矩阵

按受影响的行为选行执行。GraphQL Contract CI 的完整步骤见[工作流](../../../.github/workflows/graphql-contract.yml)。

| 改动范围                                        | 工作目录与检查                                                                                                                                                                                                                                                                                                                                                                                                     | 核对内容                                                                                                                             |
| ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------ |
| SDL、操作选集或生成合同                         | 仓库根目录运行 `pnpm run contract:graphql` 和 `pnpm run contract:graphql:generated`。Schema 变更用 `make be.gen.schema` 刷新 SDL，操作或类型变更按需运行 `pnpm run graphql:codegen`。                                                                                                                                                                                                                              | 审查 SDL 和生成差异，运行受影响调用方的类型检查与专项测试。                                                                          |
| 执行路径、调用方迁移或入口扫描器                | 仓库根目录运行 `bun test --timeout 120000 scripts/check-graphql-endpoints.test.mjs` 和 `pnpm check:graphql-endpoints`。                                                                                                                                                                                                                                                                                            | 核对实际执行地址、配置覆盖及旧入口分类。盘点阶段可先用 `pnpm report:graphql-endpoints`。                                             |
| 分页字段或成本回调                              | 在 `backend/api` 运行 `mix graphql.check_pagi_complexity`，按需运行 `mix test test/groupher_server_web/query/pagi_cost_test.exs`。                                                                                                                                                                                                                                                                                 | 核对编译后 Schema 的 `PagiInput` 覆盖、默认来源和代表性计分。涉及选集或成本时加跑严格回放。                                          |
| 客户端、SSR、内部服务、开放操作、预算或回放工具 | 仓库根目录运行 `pnpm check:graphql-complexity`。清单或门禁有变时再运行 `bun test --timeout 120000 contracts/graphql/scripts/graphql-complexity.test.mjs`。                                                                                                                                                                                                                                                         | 对照真实选集、变量、成功峰值与原生边界拒绝。排查差异时可用 `pnpm report:graphql-complexity`。                                        |
| HTTP 身份、Token 或请求格式                     | 在 `backend/api` 按变更选择 `mix test` 目标，例如 `test/groupher_server_web/graphql_transport_test.exs`、`test/groupher_server_web/credentials_test.exs`、`test/groupher_server_web/context_service_auth_test.exs`、`test/groupher_server_web/middleware/browser_csrf_test.exs`、`test/groupher_server_web/graphql/complexity_limit_test.exs`。IDE 路由用 `test/groupher_server_web/graphql_playground_test.exs`。 | 核对对应身份、正常请求、拒绝优先级、Token 边界和拒绝时的业务副作用。                                                                 |
| 会影响数据库访问的 GraphQL 变更                 | 在 `backend/api` 用隔离夹具运行相关 HTTP 或 Resolver 专项。现有分页对照可用 `GRAPHQL_COST_MEASURE=1 mix test test/groupher_server_web/query/cms/tickets_test.exs --only graphql_cost_measurement`。                                                                                                                                                                                                                | 记录同输入前后的 SQL 次数和耗时，以及离线计分、请求执行、拒绝路径各自的 SQL。按[后端 SQL 与性能验收](#后端-sql-与性能验收)选择样本。 |

## 后端 SQL 与性能验收

后端改动先按 [SQL 与性能验收标准](backend-sql-performance.md) 审查受影响入口的数据库访问。对实际执行的 SQL 核对调用次数、业务理由和耗时，区分请求、关联加载和后台任务。热点、事务锁、批量读取或调度变化再做同负载对照；纯内存改动记录无数据库调用影响的依据。实施和复核从 [后端 SQL 与性能 skill](../../../.agents/skills/backend-sql-performance/SKILL.md) 进入。

## Hooks and CI

`pnpm run report:salon-props` is a report-only frontend inventory for direct `useSalon(...)` bindings passed intact as JSX props. Findings are candidates for review and do not fail the command; parse or scan errors do. It does not follow aliases or object spreads and is not a comprehensive data-flow check. It is not currently connected to hooks or CI.

`lefthook.yml` defines the current local hooks. Pre-commit formats staged JSON/Markdown and frontend files, lints staged frontend files, checks selected TypeScript workspaces, and runs query-invalidation and backend-context checks. Commit-msg runs commitlint. The manually invoked `full-check` runs format, lint, and documentation checks; it is not a test suite. There is currently no pre-push job in that configuration.

Hooks do not cover all tests or all workspaces. Formatter and lint jobs use `stage_fixed`, so inspect `git diff --cached` and `git diff --cached --check` before a commit, particularly for partially staged files. CI runs separately: see `.github/workflows/` for commands, path filters, and target matrices. For example, frontend type-check CI expands Core changes to several hosts; backend CI runs on its configured paths. Do not assume an unrelated workflow ran or that a local hook proves CI passed.

## TypeScript 类型检查

各 workspace 的 `type-check` 使用 Bun 1.5.0 的 `bun check`，运行整项目检查，并保留路由树、Worker 类型等已有生成步骤。TypeScript 继续提供编译产物和工具所需的编译器接口。`TYPECHECK_PARITY=1` 可以在同一入口依次运行原生 TypeScript 与 Bun，核对诊断位置、错误编号、消息及成功状态。 [Typecheck parity](../../../.github/workflows/typecheck-parity.yml) 在检查器实现及依赖版本变更的 PR 上检查所有 workspace，也支持手动触发。

验证类 Workflow 使用 PR 与 dev/main push 避免同一 feature 分支提交重复执行；PR 由统一可信 Planner 入口选择领域与目标，原有五个必需检查名称由独立 Coverage 核销后给出结果。独立发布仍沿用自身路径边界。

## 前端质量与 Vitest CI

[前端 CI 模块指南](../../../scripts/ci/FRONTEND.md)记录统一质量命令、构建与 Worker dry-run 复用、收据、分片和独立重跑方式。[Frontend quality](../../../.github/workflows/frontend-linter.yml)按受信计划选中的应用各安装一次依赖，依次执行 `lint`、`format:check` 和 `type-check`。其中一项失败仍执行其余项，并保留每项退出码、耗时和原检查映射。React Doctor 保留受影响应用的独立诊断与产物。质量与诊断各限制最多两个并发目标，减少短任务抢占长链准备。原 `frontend-typecheck.yml` 的全部检查与 dev/main push 范围合入质量入口，质量入口也支持手动全量运行。

[Frontend Vitest](../../../.github/workflows/frontend-vitest.yml)由统一 PR 计划调用，保留 dev/main push、夜间与手动全量入口。受信计划允许可靠的独立测试直接选择文件；受审计的应用生产源码使用 Git 双侧静态依赖闭包，并把所有未知依赖的原生测试消费者强制纳入必跑集合。共享配置、缺失分析证据或无法核对完整原生根清单时回退全量，不能忽略生成、动态或文件读取缺口。容量规划按两个 worker 的历史执行成本和准备成本分配 1–2 片，完整执行与覆盖核销始终以本轮原生文件清单为准。

每片两个 worker。汇总核对计划、提交和本轮实际文件身份，要求选中文件恰好执行一次；失败、漏采、重复、缺片与不一致计划均失败。受信计划为 `full-suite` 时要求完整原生清单，局部计划必须与授权文件逐项相等。原生 changed 结果与独立 TestGraph 探针继续保留候选集合和漏选失败报告；不能独立授权免检。成功且采集完整时发布下一轮历史。

[Frontend Vitest CI experiment](../../../.github/workflows/frontend-vitest-report.yml)保留独立手动 1/4/8 片对照。历史观测只能支持调度取舍，当前动态矩阵、准备复用及最终 PR 墙钟必须以同一集成版本的运行证据验收；工作树实现不代表已通过 CI。

## Browser 服务与业务快照

业务选测和服务需求分别核销：完整 Browser 入口仍覆盖 20 个原生文件、41 个场景 key，服务按声明闭包分组。一个场景可以声明多个原生文件；分片启动前逐文件验证 spec、fixture、启动配置、registry 和布局源码的身份摘要，独立复算 `runtimeDigest` 与服务集合。缺声明或未知基础设施输入扩大服务，不能仅凭 PR 自己声明服务不需要。

`service-processes.jsonl` 保留真实 child PID、端口、run、head 与退出记录；准备收据要求实际启动集合恰好等于计划，汇总再次核对摘要、缺失、重复及退出。Community-only 片不能借用已有 Workspace listener。Home 次数来自公共入口全流程观测，恢复前开始，覆盖探针、测试、fixture 清理与服务退出，闭合并核对原始 ledger 后才签收；pending 或缺证失败。

本地 Dev Hub 隔离库运行与 Actions 原生启动、Docker PostgreSQL 版本及 artifact 传输分别记录，不把本地等价场景或离线成本模型写成真实 CI 通过。

本地私有成员 fixture 的 ID 仅从授权 Dev Hub `dbinspect` 只读观测取得，核对 active run、owner 社区、member alias 和 login；公开 User 返回契约不增加 ID。sharedAuth 的本地域从实际受管 Auth Cookie 配置取得，并核对 secondary 身份及目标域，错误 checkout、域或 Auth 配置均拒绝。CI 继续使用原用户返回和既有六旗标守卫，不调用本地 dbinspect 或放宽隔离。

## Reporting

Group evidence by affected behavior: record the commands or user actions, observed results, and remaining coverage gaps. For a fix, include the before and after; identify boundaries replaced by mocks. For lint or contract checks, confirm the loaded configuration, covered paths, and failure conditions, and distinguish report-only findings from enforced checks. Record the checks actually run and their results. Identify failures caused by pre-existing work or environment limits separately, and state any relevant validation not run. Do not claim full-suite or CI success from a focused check.

### High-risk changes

Changes to authorization or state transitions, database constraints or indexes, result recovery, external side effects, resource budgets (timeouts, retries, concurrency), or shared contracts require a brief PR or handoff explanation:

- What behavior changes, including affected entry points and consumers.
- The key failure or concurrency scenarios and the resulting data and side-effect state.
- Supporting validation evidence and coverage gaps, reported as above.
- How to recover if the change fails; reverting code may not undo data changes or external effects.

Scale the explanation and checks to the risk. AI advice alone is not evidence; this requirement does not mandate a full suite for every change.

## 后端提交检查

- 提交前可从仓库根运行 `bun scripts/check-backend-staged.mjs`。它读取暂存版本，普通提交按 HEAD 对比 lib 和 test 的新增原生 SQL；真实合并期间自动比较 HEAD 与 MERGE_HEAD，每个调用只取两父各自已有数量的最大值，仍拒绝重复增加或全新 SQL。同时对变更文件检查跨行内联 `do:`、模块 directive 与 alias。scripts 只参与模块检查。部分暂存时，工作区修改不会改变这一步读取的源码。
- 在 `backend/api` 运行 `mix lint.style` 检查工作区。SQL 增量默认相对 HEAD，包含未跟踪的应用和测试文件。审查分支已提交的改动时使用 `RAW_SQL_BASE=<review-base-sha> mix lint.style`。CI 使用 PR 基线或推送前的版本。另跑 `mix lint.context` 核对跨 Context 调用，该检查覆盖工作区。提交 hook 直接使用等效的 `pnpm check:backend-context-v2`、`pnpm check:cms-query-boundary` 和 `pnpm check:cms-facade-boundary`，保留相同检查与失败传播，静态检查不加载 Mix 数据库配置。
- 测试隔离问题参考[清理范围与整表删除清单](../../../.agents/skills/grstack/references/backend-test-isolation.md)。后台调度改动按[派发验收矩阵](../../../.agents/skills/backend-sql-performance/references/background-dispatch.md)选择场景。

### Agent 日常使用 TestGraph

在当前工作树确认根 package.json 提供 `verify:affected`、[入口脚本](../../../scripts/verify-affected.mjs)识别 `--testgraph` 且[本地实现](../../../scripts/testgraph/daily.mjs)可用。按既有要求准备本工作树的独立测试库。执行验证需已有任务授权，查询已有状态不启动验证。

- 本地后端日常使用 `pnpm verify:affected --backend --testgraph`，默认复用本树的 `default` 周期。每次优先回放失败，再反馈直接相关测试。没有可信候选时全量回退。用 `node scripts/testgraph/continuous.mjs` 只读查进度。反馈退出 0 仍可能为 `pending`。
- 交付执行 `pnpm verify:affected --backend --testgraph --finalize`，按首次基线核对累计输入及完整后端身份。确认退出 0 且状态查询 `acceptedCurrent: true`，另外兑现 SQL、场景和 CI 义务。失败时修复后在同周期重试。默认周期完成后下一次执行自动开始新周期。并行任务每轮和交付都指定同一个独立的 `--continuous <名称>`，使用 `node scripts/testgraph/continuous.mjs <名称>` 查询。显式命名周期完成后必须换新名称。
- 单次加 `--no-continuous` 使用原有 TestGraph 范围，独立全量使用 `--full`。两者均不结清默认周期。前端、混合入口、原生 Mix 和正式 CI 不默认进入连续模式。详见[周期与退出](../../../scripts/testgraph/README.md#本地连续反馈)。
- 手动验收连续开发流程可运行 [五步对照](../../../scripts/testgraph/continuous-check.mjs)（`node scripts/testgraph/continuous-check.mjs`）。在临时 Git 仓库中用真实 Mix 分别跑无档案和已有档案两组，每组对比日常验证与连续模式。第三步引入错误，第四步改动另一模块，第五步修复并核对三项测试。统计命令墙钟，已有档案组不计预热。小项目结果仅验证流程，不能外推业务收益。
- 未接入或观测路径异常时，下一次获授权的验证去掉 `--testgraph` 及周期参数，保留原范围，交付时显式加 `--full`。若没有 `verify:affected`，沿用该分支既有后端验收入口。已执行的失败仍须处理，不因收据缺失或 Hub 离线重跑，不用局部通过覆盖失败。正式 CI、独立对照、真实数据库和 SQL 性能要求不变。
- 查询实时进度时，使用启动时打印的 `verificationId` 和 `attempt`，或用 `node scripts/testgraph/read.mjs active` 确认本树对应的 `id` 和 `attempt`。用 `node scripts/testgraph/read.mjs <verificationId> <attempt> summary` 查摘要，按需将末项换为 `impact` 或 `diagnostics`。重试后重新核对，运行目录名不能当作 verificationId。
- 验证结束后再查本树 `.playwright/testgraph/<运行 ID>/result.json`。stale 或规划回退可能没有 V3 计划，此时以本地终态收据为准。已有 Dev Hub MCP 时按[只读工具说明](../../../.agents/skills/dev-hub/SKILL.md)查询同一工作树、验证 ID 和尝试次数。离线时查本地收据，过期、漂移或缺失不能签收。
- 连续改动后核对缓存命中、预测墙钟和原生范围。正常全量结束或发生漏选、归属不明、失败、跳过、排除时，按[观察期指南](../../../scripts/testgraph/README.md)复核 `shadow-review.json` 和 `dev-cost.json`，异常再读事前 `shadow.json`、分批原始事件与探针收据。采集完整、本轮预测核对、长期授权独立判断。影子结果不得缩小正式范围，L3/L4 不放行，未配对不报告净收益。
