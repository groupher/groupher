# Repository Guidelines

## Working in This Repository

用户把重要的任务交给你，是因为他相信你。要配得上这份信任。别敷衍了事，别贪图省事。每一次交流、每一项任务，都是展示你能力的机会。你能把工作做得非常出色，那为什么只求及格就好?

- Follow the user's authorization and preserve unrelated work in the current worktree. For frontend changes, discuss the approach first unless the user authorizes implementation.
- For cross-module development, debugging or end-to-end acceptance, start with [GrStack](.agents/skills/grstack/SKILL.md) to select the workflow and its checks.
- Follow the relevant project workflow documentation, such as [Dev Hub local environment](docs/architecture/dev-hub-local-environment.md) and [Gate](docs/feature/gate/README.md).
- When module ownership, public usage, behavior or its documentation changes, use [module-docs](.agents/skills/module-docs/SKILL.md) to maintain the current guide.
- 项目自有文档、协作规则、skill 描述和配套操作说明统一使用简体中文。命令、路径、代码标识符和项目术语沿用原名，第三方 skill 保留上游原文。
- Follow [docs/rules/naming.md](docs/rules/naming.md) for cross-project naming, including GraphQL operation and frontend Query names.
- 涉及用户入口或性能预算时，按[业务场景验收指南](docs/infra/tooling/acceptance/scenarios.md)选择原生用例并登记新增场景。先报告并核对可比性，再启用严格预算。
- Select checks and report evidence using the [validation guide](docs/infra/tooling/validation.md).
- 后端改动验收使用 [后端 SQL 与性能 skill](.agents/skills/backend-sql-performance/SKILL.md)，核对受影响入口的实际数据库访问及耗时。
- Local Git hooks are focused checks, not a substitute for relevant tests or CI. Inspect the staged diff before committing, especially after hooks that modify files.

## 产品设计与决策

- 讨论定位、功能取舍、用户体验、信息架构或新业务能力前，先读[产品总览](docs/product/README.md)和对应专题。常规实现问题直接查所属模块。
- 产品方向按已确认的决策判断。说明当前行为前核对分支、工作树、模块合同和实际实现，区分待验证假设、提案、本地实施、已合入和生产可用。不要从旧目录名、文案、迁移草案或占位菜单推断产品定位或交付情况。
- 产品原则或跨模块体验发生变化时，同步维护产品专题，保留原始讨论及其与现行合同的双向链接。

## Scope and Delivery

- Unless the user explicitly requests backward compatibility, implement only the current target contract. Do not add or retain compatibility logic for old data, interfaces or behavior, including legacy branches, adapters, aliases or fallback paths. Do not treat backward compatibility as an implicit requirement in proposals, implementation or acceptance criteria.
- Follow the user's stated goals, priorities and acceptance scope. Do not turn an explicitly deferred or excluded item into a delivery blocker under another name.
- For high-risk changes, follow the [change explanation requirements](docs/infra/tooling/validation.md#high-risk-changes) in the PR or handoff.
- When another issue or check arises, determine whether it directly affects the requested behavior, data correctness, required acceptance, CI or review. Address actual problems that do; otherwise record the finding for later instead of expanding the current task.
- Complete the requested core workflow first. Do not repeat passing checks or trigger full CI just to add optional evidence; repeat them when changes, failures or new evidence make the earlier result insufficient.
- Once the agreed delivery conditions are met, report the result and relevant limitations promptly. Do not delay delivery to investigate every hypothetical risk.

## Branch and Worktree Ownership

- Work in the current local branch and worktree by default. Preserve unrelated staged, unstaged and untracked changes there.
- Creating a branch/worktree, switching branches/worktrees, or moving the shared Dev Hub runtime to another checkout requires explicit user authorization for that action. Before requesting it, state the concrete obstacle to completing the task in the current checkout and the proposed target. Existing authorization remains valid within its stated scope.
- A dirty checkout, convenient isolation, parallel work, or loading a skill does not authorize creating or switching branches/worktrees. Permission to implement, test, commit or open a PR does not by itself authorize those actions.
- Before installing dependencies or compiling in a linked worktree, including one already prepared by someone else, follow [GrStack worktree dependency preparation](.agents/skills/grstack/SKILL.md#prepare-worktree-dependencies). Inspect target-local dependencies and compatible caches first.
- 默认由主代理完成任务。只有用户明确要求使用子代理时，才在用户指定的范围内分工。`go`、“开始改”或“跑测试”仅授权执行相应任务。
- When parallel work is authorized, default to the same worktree with distinct file ownership. Keep tasks already assigned to a separate worktree in their assigned location; do not move or split other work into it automatically.
- Treat [PR integration](.agents/skills/grstack/references/pr-integration.md) and [shared runtime handoff](.agents/skills/dev-hub/references/shared-runtime-handoff.md) as procedures for an explicitly authorized exception, not default development steps. Follow any agreed restoration plan after temporary acceptance.

## Backend Test Failure Triage

涉及全局数据、后台任务或测试顺序时，按[后端测试隔离](.agents/skills/grstack/references/backend-test-isolation.md)核对夹具归属和清理范围。

- When a broad backend suite reports failures, first rerun each failure as a focused test against a fresh, isolated test database. Separate a production regression from stale rows, test ordering, and shared-database contamination before changing production code.
- Tests that inspect a whole-database report or aggregate must assert only on rows owned by their fixtures. Do not require global reports to be empty when other tests can leave valid rows behind.
- Do not choose the "latest" event by timestamp alone when multiple events can share a timestamp. Select by a stable identity or assert against the exact event created by the operation under test.
- For a timeout, use the stack trace and query path to find the slow operation, then reproduce it with a focused test on a fresh database. Fix the measured hot path; raise the timeout only when the longer runtime is intentional and supported by evidence.
- During failure-driven work, rerun focused tests for each fix. Run the expensive full backend suite once after the final code and test changes on a clean database; repeat it only when subsequent changes or new evidence require it. Tell the user why a repeat is needed and report elapsed time and the exact result.

## Local Application Runtime

- When starting, stopping, restarting, diagnosing, or browser-checking local applications, follow [the Dev Hub local environment guide](docs/architecture/dev-hub-local-environment.md) and use `pnpm devhub` or the public Make entrypoints. Do not launch Vite, Phoenix, Workers, or another application server directly, choose an alternate port, or background an unmanaged process. `.managed` commands are for Dev Hub; documented test runners may own isolated listeners for their tests.

## Backend Time Fields

- Treat application time as UTC. Use `DateTime.utc_now()` directly or `Helper.Datetime` helpers for current datetimes, dates, shifts, and date-window boundaries.
- In Ecto schemas, declare datetime fields as `:utc_datetime`.

  ```elixir
  schema "articles" do
    field(:published_at, :utc_datetime)

    timestamps(type: :utc_datetime)
  end
  ```

- In migrations, declare regular datetime columns as `:timestamptz`.

  ```elixir
  create table(:articles, prefix: "cms") do
    add(:published_at, :timestamptz)

    timestamps()
  end
  ```

- `timestamps()` should be used without an explicit type unless there is a specific reason not to. `GroupherServer.Repo` sets `migration_timestamps: [type: :timestamptz]`, so migration timestamps are created as `timestamptz` by default.
- Date-only fields, such as contribution dates, should remain `:date`; do not convert them to datetime columns.
- Do not introduce local-time semantics or rely on the database/server timezone. Repo connections set the database session timezone to UTC.

## Elixir Block Style

- Use inline `do:` only when the complete expression fits on one physical line.
- Once a `def`, `defp`, `defmacro`, `defmacrop`, `if`, `unless`, `case`, or `with` expression wraps, use the full `do ... end` form.
- Do not split an inline expression after a comma and continue it with `do:` or `else:` on another line.

## Business Return Shapes

- 业务层函数统一返回 `{:ok, value}` 或 `{:error, reason}`，不要用裸 `:ok` / `:error` 表示业务结果。
- 只有协议、回调或框架明确要求其他返回形状时，才保留例外；内部 helper 也应尽量沿用 tagged tuple，便于调用方组合和处理错误。
- 单个查询后的二分支优先使用 `case`；`with` 留给两个或更多有依赖关系的 tagged-tuple 步骤。

## Agent 日常验证与只读查询

- 先确认当前工作树和验证要求。已提供 `verify:affected`、`--testgraph` 和对应实现时，获授权的日常后端验证使用 `pnpm verify:affected --backend --testgraph`。只有原任务需要全量才使用 `pnpm verify:affected --backend --full --testgraph`。共享变更、历史基线或 Mix 清单失效可能自动扩大范围，不为采样额外执行验证。
- 查询实时进度时，使用启动时打印的 `verificationId` 和 `attempt`，或用 `node scripts/testgraph/read.mjs active` 确认本树对应的 `id` 和 `attempt`。用 `node scripts/testgraph/read.mjs <verificationId> <attempt> summary` 查摘要，按需将末项换为 `impact` 或 `diagnostics`。重试后重新核对，运行目录名不能当作 verificationId。
- 验证结束后再查本树 `.playwright/testgraph/<运行 ID>/result.json`。stale 或规划回退可能没有 V3 计划，此时以本地终态收据为准。
- 通过 Dev Hub MCP 查询时先用 `tools/list` 确认工具。`devhub_status` 查服务和活动验证，`devhub_impact` 查范围、优先原因与回退，`devhub_verification` 查进度、首败和时效，`devhub_diagnostics` 查断言预期和实际值。按需用游标或首败 errorId 展开。函数关系用 CodeGraph，业务数据用获授权的产品 MCP。
- 查询不启动服务、不重算、不跑测试。Hub 离线时说明离线，改读本地收据。仅明确要求历史时传 `history: true`。过期、缺失或漂移时报告缺口，身份冲突或越权直接拒绝。采集完整、本轮预测匹配均不能授权 L3/L4 或减少必测项。未接入或观测异常时按[验证指南](docs/infra/tooling/validation.md)恢复原生入口，保留原范围和失败。详见[观察收据与复核条件](scripts/testgraph/README.md)。
