---
name: gate-lifecycle
description: 审计、设计、实现或修复 Groupher 各后端 Context（含 CMS、Observer）的 Gate 准入与资源 Lifecycle 的变更。涉及 GraphQL Passport 字段准入、授权、读取范围、类型化 Gate 上下文、生命周期状态、状态转换、阻断条件或它们的职责边界时使用。
---

# Gate 与 Lifecycle

准入取决于执行者（actor），资源自身的状态独立于执行者。分别处理这两类判断。

## 先定位所属 Context

1. 从真实调用方追到资源所属 Context 的公开 Facade，对照[跨 Context 职责一致性](../../../docs/rules/be-context-module-structure.md#跨-context-职责一致性)检查 Gate、Lifecycle、Workflow、Query 与 Persist 的边界。仅有查询需求时不用新建生命周期模块。
2. 分别验证同一目标换执行者、同一执行者换目标状态。检查列表、统计、详情与证据在分页或聚合前应用相同的授权范围。涉及写入时分别覆盖权限拒绝、非法转换和并发冲突。
3. 涉及 GraphQL 时，查[字段内 Passport Scope](../../../docs/architecture/passport-request-scope.md)和实际中间件。验证 actor 与目标绑定、兄弟字段隔离、拒绝路径和权限查询次数。
4. Observer 任务先核对[日志](../../../docs/infra/diagnostics/README.md)和 [MCP](../../../docs/mcp/README.md)。区分检测范围与用户权限，验证社区、全局和归属未知的记录。默认保留字段私有 Scope、Observer.Gate 和 Findings.Lifecycle 是 [V2 目标](../../../docs/migrations/observer-passport-v2.md)，使用前先确认实现进度。

下文针对 CMS 的 Context 构造器、资源类型、测试与命令仅用于对应的 CMS 任务。其他 Context 按自己的入口验证，不依赖 CMS 内部实现。

CMS 门面与 Passport 命名遵循[命名规则](../../../docs/rules/naming.md)。公开门面及 Passport 全模块（含私有函数、宏、委托）禁用 `get_` 和 `load_` 前缀。直接写 `Passport.global_scope/1` 和 `CMS.community_passport_scope/2` 等资源名，按条件查询用 `community_by_slug/1`。改名同步调用方、seed 和测试，运行 `pnpm check:cms-facade-boundary`。

## 按故障现象排查

- 用户意外地看到了某项资源，或可以修改它。用相同的执行者、动作、资源和社区复现。核对该范围内的 Passport 事实、成员关系和资源状态，再各验证一个允许和拒绝的案例。[Passport 作用域](../../../docs/architecture/passport-request-scope.md) · [Gate](../../../docs/feature/gate/README.md)
- 资源进入了错误的状态。从当前状态和请求的转换开始，检查阻断条件，再核对持久化结果和后续读取的可见性。分别验证允许和拒绝的状态转换。[Lifecycle](../../../docs/feature/lifecycle/README.md)
- 写入超时，或重试引发重复副作用。从[Command 契约](../../../docs/architecture/cms-command.md)和受影响领域的工作流开始，按命令标识追踪确认、事务和副作用投递。

## 当前契约

- 先查阅[现行 Gate 指南](../../../docs/feature/gate/README.md)和[类型化 Context 契约](../../../docs/feature/gate/context.md)。
- 涉及 GraphQL 准入时，先检查相邻字段和所属领域的 Gate，再考虑增加元数据、中间件选项或封装。复用现有 `M.Passport` 中间件。对于固定授权项，在 Schema 和 Gate 中使用 `alias GroupherServer.Passport.GateAction, as: Action` 引用生成的授权项，例如 `Action.ticket_read_internal()`。使用 thread 宏时，将每种支持的 thread 绑定到生成的 Action 函数，检查宏展开后的字段清单。分别考虑字段级拒绝与按作用域过滤后返回空结果，说明本次改动影响哪一种行为。[字段声明与授权键](../../../docs/architecture/passport-request-scope.md#graphql-字段如何声明-action)
- Lifecycle 工作从 `docs/feature/lifecycle/README.md` 开始。Community Lifecycle 参考 `contract.md`；Article 或 Doc 状态以对应资源的现行文档为准，例如 `docs/feature/article/working-copy-snapshot-target.md`。
- 当写入路径的职责横跨 Command、Gate、Lifecycle 和持久化时，同时阅读 `docs/migrations/cms-command-gate-lifecycle-persist-boundary.md`。
- 将设计文档中的契约与当前代码逐项核对。各阶段是否已实现，要以实际代码为依据。

## 职责归属

```text
Reader 或查询调用方
  -> CMS.Gate.scope/4
  -> 类型化的 Scope Context
  -> Ecto.Query

Command 管道的 gate 阶段
  -> CMS.Gate.check_in_transaction
  -> Gate Loader + 类型化的 Access Context
  -> 权威资源对象
  -> Lifecycle 状态转换或领域写入
  -> 审计和提交后的副作用
```

- Gate 负责判断执行者能否执行指定动作，综合 Passport、资源关系、Lifecycle、成员关系、内容治理、计费和运维策略提供的权威事实。
- Lifecycle 负责资源状态、允许的转换、阻断条件、能力判断、锁和版本或并发保护。它不判断执行者的角色或权限。
- Scope 构造一条可组合的查询，不执行 Repo 操作。列表和搜索的读取方不得逐行检查 Gate，也不能重复底层对公开读取的过滤。
- 根据事务归属选择 Gate 入口。管道的 gate 阶段在现有事务内检查，将权威结果传给 change 阶段。
- Credential 和 Grant 写入由 Accounts 保持事务，需要校验 Lord 的操作通过 `CMS.lock_community_lord_memberships/2` 获取社区成员锁。保留授权模型中由凭据所有权决定的撤销、轮换等路径。调整多社区凭据写入时，核对社区 ID 排序、Lord 交接与失败回滚。 [凭据与授权模型](../../../docs/auth/credential-grant-model.md)
- CMS Gate 归 CMS 所有。不得引入全局 Gate，或绕过现有 CMS Reader 和管理操作的授权边界。

## 类型与默认拒绝规则

- 保留资源专属的 `Gate.Context.Scope.*` 和 `Gate.Context.Access.*` 类型。不要统一替换为字段均可选的 map。
- 显式传入执行者。`policy_mode` 只改变读取语义，不能作为权限凭据。
- 根 schema 与 Context 不匹配、缺少 Context、thread 未知或分支组合无效时，一律拒绝。
- 即使 Doc 复用了 Article 的查询实现或 loader 分派路径，也要区分 Article 与 Doc 的上下文。
- Versioning、TreeVersioning、快照、发布协调和调度均在 Lifecycle 的状态职责之外。

## 工作步骤

1. 用户尚未授权修改代码时，只读梳理公开接口、上下文构造器、策略与 Scope 的实现、Lifecycle 的职责、调用方、测试及相关文档。
2. 查询符号结构、调用关系和影响范围时优先使用 CodeGraph。查找具体动作、错误码、文档措辞和迁移残留时使用文本搜索。
3. 说明本次需求影响对外准入行为、查询可见性、Lifecycle 状态、错误协议，还是仅涉及内部结构或命名。
4. 对每个变更的动作或状态，从产生它的地方开始，逐层核对 Gate 准入、Lifecycle 转换、Reader/Scope 可见性、GraphQL 或产品入口、测试和文档，使各层契约一致。
5. 明确锁和事务的归属。Gate 准入时取得的锁不能永久冻结资源，实际转换或写入仍要执行自己的当前状态检查和版本保护。
6. 运行相关的 Gate、Scope、Lifecycle 测试及 `mix compile --warnings-as-errors`。读取路径变更可能造成 N+1 检查或重复过滤时，补充对查询次数或 SQL 结构的验证。

## 文档要求

实现改变职责或流程时，同步更新作为契约依据的领域文档、源码模块文档（moduledoc）和 ASCII 流程图，使其与实现相符。不要为了迁就过期文档，继续用已替代的名称描述当前行为。
