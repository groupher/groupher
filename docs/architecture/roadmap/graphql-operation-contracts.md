# Phase 0 · 后端统一导出 GraphQL 操作合同

> 状态：提案，尚未实现。基线为 dev 的 `48a907c69`。先交付本阶段，再进入 [MCP Batch 0](../../mcp/roadmap/capability-discovery.md)。现行规则见[跨运行时 Contracts](../contracts.md)和 [CMS 多入口边界](../cms-multi-entry-boundary.md)。

## 要解决的具体问题

新增一个可跨端使用的业务操作时，后端已经知道字段、参数和返回类型，但前端仍要选择字段，MCP 也要写查询、输入校验和工具定义，Phoenix 还要认得同一份固定请求。今天靠跨端测试发现差异。目标是让开发者只维护一次共享事实，由构建流程生成各端需要的部分，测试继续独立验证真实行为。

以「按渠道查看访问来源」为例，下面四个名字各有用途。用户输入的业务名不能当成 GraphQL 文档执行。

```text
community_analysis_sources      business capability
             |
             +-- McpAnalysisTrendSources     fixed document name
                          |
                          +-- analysisTrendSources   Absinthe root field
                                       |
                                       +-- status, items, error   projection
```

如果后端为返回类型增加内部字段，前端和 MCP 的已批准投影都保持不变。若删除已选字段，生成阶段指出受影响的渠道、操作和字段路径，阻止发布失配产物。

## 当前链路与改动位置

```text
today
  Absinthe -> schema.graphql + authored documents -> Codegen -> frontend types
  MCP manifest -> GraphQL client ---------------------------> Phoenix allowlist
        |                                                         |
        +-> tools JSON + monitor JSON        cross-runtime tests <-+
  Widget client -> operation ID -> Phoenix-owned document

target (build time)
  Absinthe -> SDL --------------------+
  backend operation declarations ----+--> validate and export
  reviewed channel projections ------+          |
                                                v
                                  GraphQL Operation Contract
                                                |
                +----------------+--------------+---------------+
                v                v              v               v
          Phoenix API        frontend          MCP            Widget
          allowed docs       documents         bindings       ID map
          variable rules     typed client      tool schemas   result types
```

现有 [Codegen](../../../codegen.ts) 已消费后端 SDK 文档和前端 Core 文档。[仓库检查](../../../contracts/graphql/README.md)管理静态文档、SDL 引用和接线。[MCP 生成器](../../../backend/mcp/test/generate-tools-contract.ts)从 TS manifest 生成工具与监控合同。[跨端测试](../../../backend/api/test/groupher_server_web/mcp_manifest_contract_test.exs)已经把真实 TS 请求交给 Phoenix 校验。Phase 0 只改变试点操作的定义来源和生成方向，保留这些检查。

## 一份事实由谁维护

| 事实                                                                 | 唯一维护位置                                   | 派生或验证                                                              |
| -------------------------------------------------------------------- | ---------------------------------------------- | ----------------------------------------------------------------------- |
| 根字段、参数、枚举、可空性、默认值、返回类型                         | Phoenix Absinthe                               | 导出 [SDL](../../../backend/api/schema.graphql)，生成变量类型并校验选集 |
| 业务标识、Query 或 Command、支持渠道、权限引用、额外输入限制、选择器 | backend/api 所属领域的操作声明                 | 导出渠道清单，校验权限引用与操作类型。未声明渠道默认关闭                |
| 字段投影、固定操作名、变量绑定                                       | 后端持有跨端固定选集，浏览器私有片段按下文引用 | 生成固定请求和结果类型。相同选集复用，不将各渠道字段取并集              |
| 协议常量、错误码和公共格式                                           | packages/contracts 现有领域 JSON               | 继续按现行规则生成 TS 与 Elixir 表示，操作声明引用这些标识              |
| 工具描述、关键词、展示方式、示例                                     | MCP 展示配置                                   | 与后端允许集合按业务名关联。可缩小展示范围，不能增加权限、字段或渠道    |
| 当前用户能否操作具体资源                                             | Phoenix 既有授权与领域实现                     | 每次真实执行复核。生成器不推断用户权限、事务或重试策略                  |

GraphQL Operation Contract 是一次构建得到的操作清单。无需再手写一份 SDL 或在 TS 中重建业务目录。仅有 SDL 时不能推断该开放给谁、允许读哪些字段、哪些参数应由宿主注入。以上信息由操作声明显式给出。单页私有选集仍由前端维护，只有确认跨端复用的操作才纳入导出。

### 文件与依赖方向

```text
backend/api
  Absinthe + domain declarations + approved selections
       |
       +-> schema.graphql
       +-> Phoenix fixed operation registry
       +-> export metadata + documents to build workspace
                    |
contracts/graphql/  |  validate and generate per consumer
                    +-> frontend/core -> existing GraphQL Codegen
                    +-> backend/mcp -> local documents + typed bindings
                    |                  + presentation configuration
                    |                         |
                    |                         +-> packages/contracts/mcp/
                    |                         |     tools.contract.json
                    |                         +-> backend/api/priv/
                    |                               mcp-call-contract.json
                    +-> Widget ID / root field pairs (later)
```

- 复用现有目录，不新建 GraphQL package。跨端规则和检查留在 contracts/graphql，导出器随 backend/api 维护。Phoenix 编译从后端声明构建固定表，不依赖 TS 先启动或回传允许清单。监控 JSON 不参与操作准入，但属于 Phoenix 编译输入，见下方两次构建顺序。
- [packages/contracts](../../../packages/contracts/README.md) 只收无副作用的协议数据。原有手写 JSON 保持权威。MCP 工具 JSON 现已由脚本生成，迁移时在现行合同指南中显式登记为只读派生产物。可执行文档始终留在应用或构建目录。
- 先在构建时传递操作清单。如出现需要独立读取映射的第二个消费者，再生成 `packages/contracts/mcp/operations.contract.json`，只存稳定标识和映射元数据。禁止引入第二份人工维护清单。
- MCP 工具合同位于 `packages/contracts/mcp/tools.contract.json`。生成器与 Workspace 的 [Tools](../../../frontend/workspace/src/features/mcp-insights/Tools.tsx) 和 [Feedback](../../../frontend/workspace/src/features/mcp-insights/Feedback.tsx) 共用此路径。Phoenix 入库合同保留在应用 priv 目录。

### 如何从全新 checkout 构建

[Monitor.Call](../../../backend/api/lib/groupher_server/monitor/mcp/model/call.ex) 在编译期读取 monitor JSON，并将工具名、摘要与 Feedback 清单固化在模块内。采用两次构建。提交可启动的完整快照，包括监控 JSON、SDL、生成的浏览器操作源码及 MCP 绑定。缺件直接报错，禁止以空清单启动。根目录 postinstall 运行的 Codegen 只读取已提交快照，不能代替最终验证。

```text
committed snapshot -> Phoenix build A -> SDL + operation export
                                            |
                                channel generation + monitor JSON
                                            |
                       clean Phoenix build B + frontend Codegen
                                            |
                           parity tests -> release candidate
```

1. 在隔离构建目录执行 make be.gen.schema，首次编译只用于导出。导出逻辑只读领域声明和 Schema，不能从 Monitor.Call 或 TS 产物反推权限。首次接入同批提交所需快照。
2. 生成渠道文件和监控 JSON 后，在新的 MIX_BUILD_PATH 和新进程中重新编译 Phoenix。用 B 再导出一次，校验 SDL、操作清单与 A 一致；用 B 的真实监控校验入口逐项验证工具、摘要、枚举与 Feedback，增加工具变动后旧编译模块不能通过的样本。只允许 B 进入测试和发布。
3. 写入模式更新快照。CI 的只读检查在临时目录重建并与提交内容比较，任何漂移均失败。make be.gen.schema 会写 SDL 和 Mock 链接，不能直接在待检查的源码树中运行。覆盖干净 checkout、旧快照变更、缺件和二次生成稳定性。前端依赖安装若触发提前生成，也须以干净基线核对，禁止先覆盖再比较。

## 第一条纵向验证：流量来源查询

下面是导出记录示意。projectionRef 指向后端审查过的选集。变量类型从 SDL 读取，额外限制来自现行 [MCP 授权合同](../../mcp/authorization.md)。示意只列 MCP 渠道，前端可用相同选集做隔离代码生成测试，不能因此取得新入口。

```json
{
  "capability": "community_analysis_sources",
  "effect": "read",
  "rootField": "analysisTrendSources",
  "channel": "mcp",
  "operationName": "McpAnalysisTrendSources",
  "projectionRef": "analysis_sources_mcp",
  "variables": { "community": "community", "days": "days", "dimension": "dimension" },
  "constraints": {
    "community": { "minLength": 1 },
    "days": { "min": 1, "max": 90, "allowNull": false }
  },
  "scope": "community",
  "oauthScopes": ["mcp:read"],
  "requiredActions": ["analysis.web.read"],
  "resultValidatorRef": "analysis.breakdown",
  "resultMapperRef": "identity"
}
```

```text
SDL: community String!, days Int = 7, dimension AnalysisTrendSourcesDimension!
       + channel constraints + projection
            |
            +-> API: expected operation, variables and selected fields
            +-> TS:  typed request, input validator, result validator
            +-> MCP: inputSchema, returnedFields, permission references
```

1. 从[当前 manifest](../../../backend/mcp/src/manifest.ts)提取固定选集，在后端登记。按渠道和操作名唯一索引。每个受控枚举分支只能映射到一份批准文档。未覆盖分支、根字段不符、选集越界、未知标量缺少转换规则时生成失败。
2. 校验 MCP 输入时区分省略、显式 null、空值。days 省略沿用默认 7，拒绝 null、0、91。dimension 覆盖 REFERRER、CHANNEL、DOMAIN。现有 unavailable 等业务状态仍由领域合同解释。生成器不从字段可空性猜测状态分支。
3. 对同一授权社区运行旧基线样本与新生成请求，比较变量、响应投影和失败语义。保留独立负例，篡改操作名、增加字段、拼第二条请求或撤权均须被拒绝。即使两端来自同一生成器，这组测试也不能由同一声明重算预期值。

### 权限与返回结果如何装配

scope 表示资源范围。oauthScopes 是渠道要求，requiredActions 是社区业务动作，二者分开校验。后端声明提供两组标识，工具 permissions 按渠道范围在前、业务动作在后稳定去重。OAuth 委托按现行授权链路核验。手动凭据走现有凭据验证，不伪造 OAuth scope。四项分析均要求社区 Grant 和用户当前权限同时覆盖 analysis.web.read 及依赖。current_user 是 identity，工具只展示 mcp:read，requiredActions 为空，Phoenix 仍保留身份操作标识 identity.read。未声明或未知的标识均拒绝生成，不能把空业务列表解释为无须认证。

```text
GraphQL response -> generated structural check -> semantic validator
                 -> channel mapper -> public result check -> optional callRef
```

后端声明通过稳定引用选择校验器与映射器。MCP 在本地维护纯函数注册表，按[现有 handler](../../../backend/mcp/src/tools.ts) 装配。引用缺失、重复、与操作不匹配时生成失败。生成的结构校验只处理投影、类型和空值，领域状态沿用现有语义。returnedFields 取映射后合同，额外的 callRef 由 Feedback 层附加。

- current_user 校验 sessionState.isValid 为 true 且 user.login 非空，映射成仅含 login 的对象。无效会话、空 login 和泄露 sessionState 的结果均不得通过。
- sources 的 identity 映射表示原样保留已验证的投影。breakdown 的 ok 必须有合法 items，unavailable 不伪装成空列表。overview 另有 partial 分支，不能把 partial 用于 sources。对照五项现有返回样本，验证状态与字段不匹配时失败。
- 权限测试分开覆盖仅身份授权、缺少分析动作、Grant 仍在但用户权限撤销、完整授权四种情况。前三种不得获取分析数据，身份仍有效时可读取本人 login。测试手动和托管两种入口。

## 第二条纵向验证：从公开帖子创建工单草稿

选择已有的 [CreateTicketFromPost](../../../frontend/core/schemas/pages/ticket.ts) 和 SDL 中的 createTicketFromPost。先验证浏览器渠道。MCP 目前只有只读工具，不能因为生成器识别了 Mutation 就注册写工具。

```text
browser -> generated CreateTicketFromPost(commandId, community, postId, title?, digest?)
        -> existing GraphQL resolver -> existing domain command
        -> canonical result / recovery -> TicketFields

MCP     -> no approved binding -> no tool, no allowed mutation
future  -> explicit approval -> named command -> same domain entry
```

- 浏览器专用操作允许引用前端私有片段。后端只登记返回类型 Ticket 与片段引用 TicketFields，按引用生成浏览器操作源码，不将片段带入 MCP。TicketFields 唯一定义留在 ticket.ts，递归依赖 FeedbackParticipationFields 留在 [ticketFeedback.ts](../../../frontend/core/schemas/pages/ticketFeedback.ts)。浏览器生成阶段解析完整片段图，缺失、重名、循环或类型不匹配均失败。commandId、community、postId 必填。生成文档替换该试点的手写定义时，确保 Codegen 只见一个同名操作。
- 在 codegen.ts 的 sharedDocuments 显式登记生成的静态 graphql() 源文件，保留上述两个现有文件。ticket.ts 移除手写 Mutation 并从生成文件导出 createTicketFromPost。生成文件只引用 authoring helper，不导入 ticket.ts。对所有引用 TicketFields 的操作进行 Codegen、类型检查与运行时打印验证，确保每份请求均包含恰好一次所需片段且可通过 SDL 校验。
- 验收覆盖首次成功、同一 commandId 重试不重复创建、无权访问来源帖子、跨社区归属不符。以[现有 Command 合同](../cms-command.md)验证恢复路径，不在通用生成器内编排写事务。
- 将来开放 MCP 写入时单独审查凭据范围、确认、投影和结果恢复。高风险写入须显式工具。run_query 始终只读。普通写入按需分发另行评估，不在本阶段实现。

## 运行时仍走原有授权链路

```text
browser session -> browser GraphQL -------------------+
MCP credential  -> /mcp/graphql -> fixed document ----+-> resolver
Widget install  -> operation ID -> registered query --+      |
                                                             v
                                            domain authorization + resource state
                                                             |
                                                     Query / Command
```

图中省略各渠道独立的身份、名单与限流步骤。Widget 保留[服务端选文档](../../../backend/api/lib/groupher_server_web/widget/operations.ex)和空变量要求。MCP 保留[源站验证](../../../backend/api/lib/groupher_server_web/mcp_graphql/operation.ex)。合同发布不改变任何用户的 Grant。SDK、CLI 可在后续复用生成类型，当前不要求接入。

## 实施顺序与交接

| 阶段                                                 | 交付                                                                      | 验收                                                                                      |
| ---------------------------------------------------- | ------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| [P0.1 盘点](graphql-operation-contracts-baseline.md) | 按渠道列出现有操作、选集归属、权限、生成物与消费者，记录现有五项 MCP 基线 | 仅报告差异，区分有意的渠道差异、漏登记和无法生成的约束                                    |
| P0.2 查询                                            | 实现后端导出与 TS 消费，跑通来源分析。以相同机制覆盖其余四个现有只读工具  | 五项工具名称、参数、结果、权限、Feedback 与监控合同保持一致，所有固定操作通过真实跨端测试 |
| P0.3 写入                                            | 用 CreateTicketFromPost 验证 API 与前端生成，MCP 保持关闭                 | 浏览器成功及失败样本通过，MCP 清单与源站均拒绝该写入                                      |
| P0.4 收口                                            | 完成 mcp/ 路径迁移、消费者切换、只读 freshness 检查和 CI 接线             | 连续生成两次字节一致，手改产物可被检出，删除重复定义，无旧路径依赖                        |

先执行已有的 `make be.gen.schema`，随后执行待实现的导出与渠道生成步骤，再运行 `pnpm graphql:codegen`、`pnpm contract:graphql`、`pnpm contract:graphql:generated` 和 `pnpm --filter @groupher/mcp-server test`。生成步骤提供只读 `--check`，差异报告列出渠道、能力、操作、字段和产物路径。先核对报告，再对已验收范围启用严格检查。

按[验证指南](../../infra/tooling/validation.md)对实际消费者运行类型检查，在隔离库运行 [MCP 跨端测试](../../../backend/api/test/groupher_server_web/mcp_manifest_contract_test.exs)和两条业务路径的授权、SQL 与耗时验收。阶段切换前记录基线与产物差异。若不等价，停止切换并回退该批声明、产物和消费者，禁止以放宽源站校验或运行时双读解决。

**交接给 MCP**：P0.1 至 P0.4 完成后，[Batch 0](../../mcp/roadmap/capability-discovery.md) 使用已生成的五项绑定和基线。0A 评估扩展规模，0B 派生注册与发现视图，0C/0D 实验按需发现。无需等待 Widget、SDK、CLI 或全站 GraphQL 迁移。
