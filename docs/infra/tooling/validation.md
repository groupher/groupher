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

## 前端 Vitest CI 分片观测

[Frontend Vitest CI experiment](../../../.github/workflows/frontend-vitest-report.yml) 使用共享 Vitest 配置，在同一候选提交、同一 Bun/Vitest 版本和每个 job 两个 worker 的条件下，先运行全量并收集原生 JSON 与每文件的环境准备、setup、收集和测试耗时，再按最长耗时优先分配 4 片和 8 片。普通 PR 的既有验证入口继续执行。该实验只在相关观测代码变更或手动触发时运行。

汇总报告记录最长 job、runner minutes、依赖安装时间、每文件状态、重复与漏采、分片和全量失败差异。受影响测试先使用 Vitest 原生 changed 分析和宿主 workspace 扩张；共享 Core、锁文件、配置、生成文件、不明路径和动态引用保守选择全量。将候选集合与全量失败核对，漏选或首次缺少数据时继续报告并补样本。真实 PR 获得可比数据并完成漏选核对后，另行决定是否启用正式筛选或调整并发数。

首轮 Linux x64、4 CPU、Bun 1.5.0 / Vitest 5.1.2 观测（[运行报告](https://github.com/groupher/groupher/actions/runs/50583554116)）的全量为 385 文件、1,807 项。4 片最长 job 75s、总 4.33 runner minutes，8 片最长 57s、总 6.67 runner minutes；单 job 190s、总 3.17 runner minutes。两组均无漏采、重复或全量失败差异。该 PR 修改公共工具，因此保守筛选 385 个文件；尚需覆盖普通业务 PR 的窄范围筛选样本。4 片作为下一轮优先观测的并发数。

## Reporting

Group evidence by affected behavior: record the commands or user actions, observed results, and remaining coverage gaps. For a fix, include the before and after; identify boundaries replaced by mocks. For lint or contract checks, confirm the loaded configuration, covered paths, and failure conditions, and distinguish report-only findings from enforced checks. Record the checks actually run and their results. Identify failures caused by pre-existing work or environment limits separately, and state any relevant validation not run. Do not claim full-suite or CI success from a focused check.

### High-risk changes

Changes to authorization or state transitions, database constraints or indexes, result recovery, external side effects, resource budgets (timeouts, retries, concurrency), or shared contracts require a brief PR or handoff explanation:

- What behavior changes, including affected entry points and consumers.
- The key failure or concurrency scenarios and the resulting data and side-effect state.
- Supporting validation evidence and coverage gaps, reported as above.
- How to recover if the change fails; reverting code may not undo data changes or external effects.

Scale the explanation and checks to the risk. AI advice alone is not evidence; this requirement does not mandate a full suite for every change.

Backend `mix lint.style` checks new raw SQL calls and statement fragments in Elixir application code and tests, including untracked files. The local baseline is HEAD. Use `RAW_SQL_BASE=<review-base-sha> mix lint.style` for committed branch changes. Backend CI sets the baseline to the pull request base or the previous push revision.
