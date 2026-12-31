# Contracts 文件命名与统一生成、检查入口

> 状态：current
>
> 本地实现；CI 配置已接入，远端运行结果另行核对。

[跨运行时规则](contracts.md) · [包说明](../../packages/contracts/README.md) · [可执行清单](../../packages/contracts/scripts/registry.mjs)

维护者在工具侧清单登记一次，由[统一入口](../../packages/contracts/scripts/contracts.mjs)选择生成器、包内生成检查和完整检查。领域脚本继续拥有格式与语义，清单不从运行时包导出。

## 跨模块职责与稳定引用

本节定义 Contracts 的职责与引用规则；下游规划只引用本节，不另建合同目录或消费者清单。

| 维护方                       | 拥有的声明与结果                             | 与 Contracts 的关系                                              |
| ---------------------------- | -------------------------------------------- | ---------------------------------------------------------------- |
| Contracts                    | 跨运行时协议、输入、生成器、输出及一致性检查 | 清单描述协议维护任务，不承担业务执行、测试选测或发布编排         |
| Phoenix 领域与 GraphQL 专项  | 领域声明、GraphQL Operation 导出及多阶段构建 | Phoenix 导出公开 SDL、操作元数据、监控元数据及 Ticket 浏览器操作 |
| 产品 MCP Capability Registry | 渠道能力的暴露、发现与准入声明               | 公开操作经渠道配置与 manifest 派生工具目录，Workspace 消费该目录 |
| TestGraph                    | 静态、构建与已验证运行时依赖证据             | 向 V3 提供影响依据，不在 Contracts 手抄全部消费者                |
| V3 Planner                   | 合并合同必测、场景与影响证据，决定执行范围   | 通过稳定合同及任务身份接入，不复制生成命令                       |
| Evidence                     | 版本、输入快照、结果、时效和复用判定         | Contracts 本次执行结果仍须核验版本后才能用于 V3 签收             |
| Dev Hub MCP                  | 解释已有 impact、verification 与 diagnostics | 查询共享证据，不建 Contracts MCP，不接管 CLI 或 CI               |
| Seed Catalog 与场景配置      | 场景、资源准备、状态和清理要求               | 场景选择及资源生命期由所属配置维护，不写入 Contracts             |

合同身份使用 registry 的稳定 `name`，例如 `notice`、`mcp-tools`；任务身份使用 `<合同 ID>:<检查名>`，例如 `notice:freshness`、`public-cache:elixir`。跨模块计划、结果和引用使用这些 ID。文件路径是可变的定位信息，命令字符串是执行信息，均不得充当身份。文件移动或执行入口调整时保留原有语义 ID；语义变化应显式调整身份和引用，不引入旧路径别名或兼容层。

稳定 ID 只回答“哪份合同、哪项检查”，不证明版本或执行有效。版本、输入摘要、环境与原生运行身份由 Evidence 绑定。源码消费者通过静态与构建证据获取；隐式依赖、业务场景和发布触发条件由所属工具、场景或 CI 配置维护，Contracts 不手工汇总全部调用方。CI 触发仍应核对真实消费路径。

## 文件与归属

保留现有领域目录。根目录八份业务 JSON 使用短文件名。工程配置、样本和 GraphQL 文档继续按各自规则维护。包导出、协议值与运行时模块名不变。

| 身份                                                               | 来源与检查                                                                                                                                                       |
| ------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| auth、content-publish、notice、gate-error、community-article-trash | 根目录 JSON 生成 TS 与 Elixir，两端都要一致                                                                                                                      |
| review-ai、view-counting                                           | 根目录 JSON 生成 TS                                                                                                                                              |
| gate                                                               | [权限动作](../../packages/contracts/permissions/actions.contract.json)与后端配置生成 TS 和 Elixir                                                                |
| public-operations                                                  | [Phoenix 导出](../../packages/contracts/scripts/export-operations.mjs)核对公开 SDL、操作及监控元数据、浏览器 Ticket 操作。另由 `review` 核对已审查的公开签名基线 |
| mcp-tools                                                          | MCP 从公开 SDL 与操作元数据派生[工具目录](../../packages/contracts/mcp/tools.contract.json)，不负责 Phoenix 监控元数据                                           |
| public-cache                                                       | 模板、共享样本和双端实现相互验证，无生成物                                                                                                                       |

## 生成与检查

从仓库根目录运行。签名报告和清单报告分别面向公开操作审查与任务发现。

| 命令                                    | 用途                                                                              |
| --------------------------------------- | --------------------------------------------------------------------------------- |
| `pnpm contracts:report`                 | 保留原公开 GraphQL 签名报告。追加审查快照路径可比较差异，`--check` 对照已批准基线 |
| `pnpm contracts:report --json`          | 列出合同清单和任务计划                                                            |
| `pnpm contracts:generate`               | 先检查写入前提，按登记顺序生成并核对产物，不更新人工审查基线                      |
| `pnpm contracts:check`                  | 只读验证全部 14 项任务，包括 10 项产物检查、公开签名审查和 Public Cache 三项验证  |
| `pnpm contracts:generate --only notice` | 仅恢复或更新 Notice 产物                                                          |
| `pnpm contracts:check --only mcp-tools` | 使用当前公开快照核对目录，不证明快照与 Phoenix 一致                               |

工具目录仅允许消费 `public-operations` 写入的两份公开快照。全量生成先导出再派生，生成失败停止后续写入。只读检查按项报告阻塞并继续检查其他项目。Phoenix 编译依赖 `backend/api/priv/monitor_operations.generated.json`，若缺失，先从版本库恢复已审查的快照。单项生成 MCP 前若缺少公开快照，先运行 `pnpm contracts:generate --only public-operations`。合同检查允许在内存格式化预期内容，不覆盖源码。MCP 以 JSON 深比较核对内容，生成时才格式化。签名变化需按[公开合同审查](../migrations/public-contract-simplification.md)核实范围与权限。

## 机器可读报告

`pnpm contracts:report --json` 和 `pnpm contracts:check --json` 输出 `schemaVersion: 1`、`producer: "contracts"` 的单个 JSON 对象，支持相同的 `--only` / `--kind` 范围选择。子检查日志不混入 stdout；故障通过结构化原因报告。JSON 不写持久化结果，也不新增 CI 门禁。

| 字段                                    | 含义                                                                                                                                        |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `mode`、`scope`                         | report/check；完整或指定范围、筛选值、合同 ID 与任务 ID 集合                                                                                |
| `contracts`                             | 各合同的稳定 `id`、名称、模式、维护方、输入、输出、`generator` 及检查项；检查项 `id` 是稳定任务 ID，`command` / `cwd` 仅为执行信息          |
| `state`、`verdict`、`freshness`         | 本次计划或执行状态、所选范围结论；任务另用 `status` 表示 planned/passed/failed/blocked。当前 `freshness` 保持 `unknown`，未实现 V3 版本核验 |
| `summary`                               | 计划、通过、失败、阻塞及未运行数量                                                                                                          |
| `contracts[].checks[].reason`、`issues` | 任务原因或整体参数/清单问题；含 `code`、`message`、`files`、`repair`，修复提示可含命令                                                      |
| `exitCode`                              | 本次命令退出码，和进程退出状态一致                                                                                                          |

report 只列计划，`state: planned`、`verdict: incomplete`，不执行检查，也不证明清单有效。check 的任务可通过、失败或因前置条件不满足而未完成；缺环境或输入/产物缺失不得转为通过。缺输入、生成器或产物时任务为 `status: blocked`、`state: planned`；缺环境但已尝试执行时为 `status: blocked`、`state: finished`。产物漂移为 `failed`；整体清单结构错误写入 `issues`，未执行任务仍为 planned。检查失败、阻塞、未知选择及参数/清单错误返回非零退出码。局部检查通过仍只代表 `scope` 指定的集合；完整成功必须核销清单全部任务。

文本与 JSON 共用选择、前置检查、执行和汇总规则，仅渲染方式不同。检查时某条目的输入、生成器或产物缺失只阻塞该条目，其他独立条目继续；结构冲突仍阻止整轮执行。生成入口则在全部所选条目的前置检查通过后才开始写入。

freshness 检查器使用明确退出信号区分已确认漂移（10）和已确认环境缺失（11）；Elixir adapter 仅在清单显式登记 `failureSignals: "contracts-v1"` 时使用环境缺失信号。原生 Vitest 等普通验证命令退出 10/11 仍属于普通失败，不能冒充合同信号。启动可执行文件时的真实 ENOENT 也属于环境缺失；不根据日志中的 `changed`、`ENOENT` 等词猜测类别。生成器或检查器调用 formatter、Elixir 等子进程时不得把子进程的 10/11 直接冒充自己的合同信号。普通断言、非法权威输入、formatter 失败和生成器异常均为检查失败。只有明确漂移或缺失产物建议 `contracts:generate`；缺输入、缺生成器、环境问题及普通失败应修复对应前置条件或实现后重新检查，不能建议重新生成掩盖错误。

任务稳定 ID 不携带版本有效性。即使 check 报告 `passed`，本批仍不提供 V3 的输入快照、时效或复用证明；接入要求见[Evidence 规划](roadmap/incremental-verification-evidence.md#contracts-任务与复用规划)。

## 运行环境

完整检查需要已安装的 JavaScript workspace 依赖、Bun 和 Elixir。Public Cache 的独立验证还需要 Jason 的 test 环境 beam 文件：

```sh
pnpm install --frozen-lockfile
cd backend/api
MIX_ENV=test mix deps.get
MIX_ENV=test mix deps.compile jason
cd ../..
pnpm contracts:check
```

[独立 Elixir runner](../../packages/contracts/scripts/check-public-cache-elixir.mjs) 直接加载标签实现、Jason 和 [ExUnit 样本测试](../../backend/api/test/groupher_server/public_cache_tags_test.exs)，不调用 Mix test 别名，不加载应用、测试数据库初始化或数据库连接。缺少必要环境时明确失败。失效、清理等数据库相关行为继续由后端测试套件验证。

## Public Cache 双端验证

[模板检查](../../packages/contracts/scripts/check-public-cache-template.mjs)要求模板与样本 `version` 一致、每个模板至少有一个样本、每条样本类型存在。它用 `input` 解析全部占位符，缺少参数或结果与 `expected` 不一致均失败。

[TypeScript 测试](../../packages/contracts/src/public-cache.test.ts)与独立 ExUnit 测试分别调用各自实现，逐条核对同一份样本。两端通过不能替代模板检查。Public Cache 不生成代码，不登记伪造生成器。

## 清单完整性与扩展

新增或变更协议时，在 registry 登记唯一名称、维护方、模式、输入、产物、生成器及检查命令和环境。路径以仓库根目录为基准，生成器复用清单路径；freshness 命令由登记的 generator 派生并添加 `--check`，避免再维护第二份映射。

统一入口核对包根业务 JSON 与登记的本包输入、输出，排除工程配置，不递归扫描样本或跟随符号链接。它还双向核对包内 `generate-*-contract.mjs` 与已登记脚本。新增未分类 JSON、漏登脚本、缺失输入、重复名称、重复产物归属及缺少模式必需检查均失败。外部生成器按明确路径核对；没有包内 JSON 的外部能力仍须由所属模块接入，不能假定包内扫描能发现它。

将来 Live 确实需要跨运行时共享事件名或结构时再登记；连接、重试、React Hook 和业务权限仍由各自运行时负责。

## 包测试、CI 与验收

`pnpm --filter @groupher/contracts test` 核对八个包内生成器、运行脚本回归和 TS 消费测试。[后端 CI](../../.github/workflows/backend-tests.yml)运行包测试与类型检查，在第一分区核对全量合同。[Workspace 构建](../../.github/workflows/build-workspace.yml)和[发布](../../.github/workflows/deploy-workspace-worker.yml)响应目录变化。发布前校验同一版本的工具目录，保留原分支、生产开关和手动确认条件。

## 后续接入边界

已有 [Operation 合同](roadmap/graphql-operation-contracts.md)继续负责专项构建。后续在隔离目录验证引导快照、首次导出、渠道生成与全新进程二次编译。复核二次导出与首次一致，并用实际监控消费者验证。须检出旧上游与旧目录同时过期、声明变化而未刷新、版本混用、引导缺件与旧编译模块。当前固定导出顺序不提供通用依赖图或版本证明。

[V3 接入计划](roadmap/incremental-verification-v3.md#contracts-与场景的后续接入)约定任务证据、Seed 权限和 SQL 可比性。本次未改变 TestGraph 选测范围或增加 MCP 工具。
