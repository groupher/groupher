# Change validation guide

Use this guide to select checks for a change. Commands are starting points, not a guarantee of coverage: trace the affected behavior and consumers, then include the relevant tests and contracts. Run commands from the repository root unless a different directory is specified. Current scripts and workflow configuration remain authoritative.

## Matrix

| Change                                  | Start with                                                                                                                                                                                                                                              | Expand when needed                                                                                                                                                                                                                                                                                  |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Frontend application or shared Core     | Run the owning workspace's `lint` and `type-check`, and focused Vitest tests for changed behavior. For example, `pnpm --filter @groupher/frontend-core run type-check` and `pnpm exec vitest --config frontend/core/vitest.config.mts run <test-file>`. | Trace shared Core consumers and check affected hosts. Validate meaningful UI, routing, responsive, and interaction changes in a browser; use `/home/xx` for data-dependent community flows and put screenshots under `.playwright/`. Route generation may change generated files: review that diff. |
| Phoenix API and CMS                     | From `backend/api`, run focused `mix test <test-file>`, `mix compile --warnings-as-errors`, `mix lint.style`, and `mix lint.context`; check formatting of changed Elixir files.                                                                         | Include affected callers, authorization, persistence, concurrency, and GraphQL tests as appropriate. The backend CI also checks pipeline inventories and fresh-database migrations and runs the broader test suite.                                                                                 |
| GraphQL schema or client contract       | Run `pnpm run contract:graphql` and `pnpm run contract:graphql:generated`; run relevant server and client tests and type-check affected consumers.                                                                                                      | If generated output needs updating, use `pnpm run graphql:codegen`, then review its diff. Check the schema, operation, and consumer together.                                                                                                                                                       |
| Documentation or architecture rules     | Run `pnpm run docs:check` when its documentation or architecture checks apply; review links and changed text.                                                                                                                                           | For a changed scanner, run its focused tests and distinguish report-only inventory from a strict check. `docs:check` aggregates several architecture checks, not just documentation.                                                                                                                |
| Dev Hub local runtime and configuration | Run `pnpm --filter @groupher/local-dev-hub run test` and `pnpm --filter @groupher/local-dev-hub run type-check`; keep real Hub and Portless smoke checks manual.                                                                                        | Cover migration safety, managed environment precedence, service startup contracts, and canonical HTTPS routing.                                                                                                                                                                                     |
| Other workspace or service              | Inspect that workspace's `package.json`, README, and relevant workflow; run its applicable lint, type-check, and focused tests.                                                                                                                         | Include shared contracts and dependent services when their behavior changes. Python and Elixir services have their own toolchains.                                                                                                                                                                  |

For Gate or Lifecycle changes, consult `.agents/skills/gate-lifecycle/SKILL.md` for the additional flow and test boundaries. For frontend work, consult `.agents/skills/fe/SKILL.md`.

For retryable CMS writes, start with the [Command API and ownership](../../architecture/cms-command.md). Apply the [Confirmation recovery scenarios](../../architecture/cms-command-confirmation.md#10-可观测性与验收) when identity or result recovery changes, and the [Outbox failure scenarios](../../architecture/cms-outbox.md#8-测试合同) when effects or delivery change. These documents own the domain-specific acceptance requirements.

For repeatable Community browser acceptance, use the [feature map](acceptance/README.md). Its initial journey verifies reading a prepared published Post through the list, preview and detail UI; it does not establish publishing-UI or draft-editing coverage. Record the journey result, evidence and fixture cleanup separately from static checks.

## 后端 SQL 与性能验收

后端改动先按 [SQL 与性能验收标准](backend-sql-performance.md) 审查受影响入口的数据库访问。对实际执行的 SQL 核对调用次数、业务理由和耗时，区分请求、关联加载和后台任务。热点、事务锁、批量读取或调度变化再做同负载对照；纯内存改动记录无数据库调用影响的依据。实施和复核从 [后端 SQL 与性能 skill](../../../.agents/skills/backend-sql-performance/SKILL.md) 进入。

## Hooks and CI

`pnpm run report:salon-props` is a report-only frontend inventory for direct `useSalon(...)` bindings passed intact as JSX props. Findings are candidates for review and do not fail the command; parse or scan errors do. It does not follow aliases or object spreads and is not a comprehensive data-flow check. It is not currently connected to hooks or CI.

`lefthook.yml` defines the current local hooks. Pre-commit formats staged JSON/Markdown and frontend files, lints staged frontend files, checks selected TypeScript workspaces, and runs query-invalidation and backend-context checks. Commit-msg runs commitlint. The manually invoked `full-check` runs format, lint, and documentation checks; it is not a test suite. There is currently no pre-push job in that configuration.

Hooks do not cover all tests or all workspaces. Formatter and lint jobs use `stage_fixed`, so inspect `git diff --cached` and `git diff --cached --check` before a commit, particularly for partially staged files. CI runs separately: see `.github/workflows/` for commands, path filters, and target matrices. For example, frontend type-check CI expands Core changes to several hosts; backend CI runs on its configured paths. Do not assume an unrelated workflow ran or that a local hook proves CI passed.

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
