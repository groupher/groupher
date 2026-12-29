# Phase 0 · 后端统一导出 GraphQL 操作合同

> 状态：现有 53 项 MCP 工具已完成本地分批验收，远程 CI 和生产发布待验。详见[合同补全与验收](#合同补全与验收)。以下 P0.1 至 P0.4 保留 dev `48a907c69` 时的设计与当时仅五项只读工具的验收目标。后续已进入 [MCP Batch 0](../../mcp/roadmap/capability-discovery.md)。现行规则见[跨运行时 Contracts](../contracts.md)和 [CMS 多入口边界](../cms-multi-entry-boundary.md)。

> 后续改造以 [Public Contract V2](../../migrations/public-contract-v2.md) 为准。下文保留固定文档方案与 C1 至 C4 的验收证据，C5 至 C7 不再独立推进。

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

现有 [Codegen](../../../codegen.ts) 已消费后端 SDK 文档和前端 Core 文档。[仓库检查](../../../contracts/graphql/README.md)管理静态文档、SDL 引用和接线。[MCP 生成器](../../../backend/mcp/test/generate-tools-contract.ts)从 TS manifest 生成工具与监控合同。`跨端测试`已经把真实 TS 请求交给 Phoenix 校验。Phase 0 只改变试点操作的定义来源和生成方向，保留这些检查。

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

图中省略各渠道独立的身份、名单与限流步骤。Widget 保留[服务端选文档](../../../backend/api/lib/groupher_server_web/widget/operations.ex)和空变量要求。MCP 保留`源站验证`。合同发布不改变任何用户的 Grant。SDK、CLI 可在后续复用生成类型，当前不要求接入。

## 实施顺序与交接

| 阶段                                                 | 交付                                                                      | 验收                                                                                      |
| ---------------------------------------------------- | ------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| [P0.1 盘点](graphql-operation-contracts-baseline.md) | 按渠道列出现有操作、选集归属、权限、生成物与消费者，记录现有五项 MCP 基线 | 仅报告差异，区分有意的渠道差异、漏登记和无法生成的约束                                    |
| P0.2 查询                                            | 实现后端导出与 TS 消费，跑通来源分析。以相同机制覆盖其余四个现有只读工具  | 五项工具名称、参数、结果、权限、Feedback 与监控合同保持一致，所有固定操作通过真实跨端测试 |
| P0.3 写入                                            | 用 CreateTicketFromPost 验证 API 与前端生成，MCP 保持关闭                 | 浏览器成功及失败样本通过，MCP 清单与源站均拒绝该写入                                      |
| P0.4 收口                                            | 完成 mcp/ 路径迁移、消费者切换、只读 freshness 检查和 CI 接线             | 连续生成两次字节一致，手改产物可被检出，删除重复定义，无旧路径依赖                        |

先执行已有的 `make be.gen.schema`，随后执行待实现的导出与渠道生成步骤，再运行 `pnpm graphql:codegen`、`pnpm contract:graphql`、`pnpm contract:graphql:generated` 和 `pnpm --filter @groupher/mcp-server test`。生成步骤提供只读 `--check`，差异报告列出渠道、能力、操作、字段和产物路径。先核对报告，再对已验收范围启用严格检查。

按[验证指南](../../infra/tooling/validation.md)对实际消费者运行类型检查，在隔离库运行 `MCP 跨端测试`和两条业务路径的授权、SQL 与耗时验收。阶段切换前记录基线与产物差异。若不等价，停止切换并回退该批声明、产物和消费者，禁止以放宽源站校验或运行时双读解决。

**交接给 MCP**：P0.1 至 P0.4 完成后，[Batch 0](../../mcp/roadmap/capability-discovery.md) 使用已生成的五项绑定和基线。0A 评估扩展规模，0B 派生注册与发现视图，0C/0D 实验按需发现。无需等待 Widget、SDK、CLI 或全站 GraphQL 迁移。

## 合同补全与验收

**目标是新增一个获准开放的业务操作，只维护一次共享事实，各获准渠道自动获得对应的基础能力。** 开放渠道仍须明确批准。生成产物不授予权限。

补全起点为 `911e70c76` 及工作区未提交扩展。已登记 53 项显式业务工具，默认 37 读，本地手动凭据双开关启用 16 写。托管 OAuth 只读。发现实验与可选 Feedback 单列。原 P0.3 的禁止写入条件仅适用于当时试点，当前必须验证默认关闭、手动显式启用与托管拒绝。未实现接口、扩大写入范围、全站 GraphQL 迁移和生产上线均留待后续。

P0.5 盘点时，`导出器`已统一固定文档与权限列表。各领域工具定义仍手写 TS 参数和返回字段，[执行器](../../../backend/mcp/src/tools.ts)只检查部分响应。即使`跨端测试`通过，也只能证明样本匹配固定操作。完整授权须走真实请求。

### 维护边界

- Phoenix 领域声明拥有 capability、operation、固定选集、渠道、授权、额外输入限制和特殊结果处理引用。按身份、分析、公开内容、公开工单、内部工单、工单命令、监控划分。Operation 统一校验固定请求与目标，拒绝重复归属、未知引用、操作读写类型不符和漏登记。领域 Gate、Lifecycle、Command 与 Receipt 继续在执行时裁决。
- 从 SDL 与固定文档解析变量类型、默认值、枚举、空值、选集和片段。渠道只补充更窄的约束。Phoenix 与 TS 消费同一约束声明。不得将 UTF-8 字节上限描述成字符上限。省略、显式 null 和空白分别测试。特殊业务规则保留具名实现，禁止第二套手写通用规则。
- MCP 按领域组合描述、关键词、展示、摘要、语义校验和映射。Registry 只装配和验证。先校验完整响应，再执行状态校验和映射，最后校验公开结果并交付解析后的值。原样结果从选集派生字段，映射结果从公开 Schema 派生。Feedback 最后附加 callRef。不得直接切换到现有不完整的解析结果导致丢字段。
- 静态目录展示支持渠道与开关要求，SDK 按当前模式注册。监控只接受允许的摘要。Workspace、发现实验和监控同步消费新合同。禁止从 permissions 数组长度或顺序推断权限。沿用上文两次构建和只读检查。

### 批次与放行条件

各批依次实施。原实现会话负责代码、测试与现行指南，复核会话独立检查差异和证据，未通过退回本批。保留工作区既有改动，不以重置整个工作区回退。每批记录起点、变更文件、可复验命令、结果和未覆盖项。涉及数据库时记录隔离库、实际 SQL 与耗时。

1. **[P0.5 盘点](graphql-operation-contracts-p05.md)**。先交付只读报告，逐项对照 53 项的名称、操作、领域、输入、输出、权限与可用渠道。标出派生、重复维护、映射、差异和未知，保存可比较的基线。复现中文长度、空更新、无效游标类型和手动写渠道差异。此批不启用严格门禁。
2. **P0.6 拆分**。按上述领域拆分两端，统一注册结构。固定文档、工具名、权限、默认注册与结果保持等价。对照基线验证 37/53 两种模式和重复、漏项负例。
3. **P0.7 授权**。显式导出 scope、effect、requiredActions、允许渠道、开关与适用的 oauthScopes。手动凭据不要求虚构的 OAuth 写 scope。验证身份、社区、撤权、错误社区、两个开关分别关闭、手动双开及托管拒绝。静态目录不得暗示托管可写。
4. **P0.8 输入**。迁移所有已登记操作的共享约束。至少验证 41 个汉字搜索、1334 个汉字进展、UTF-8 边界、空白、分页、枚举、UUID、版本、日期与 update_ticket 至少一个变更字段，保留清空排期语义。相同边界样本比较 TS 与 Phoenix。
5. **P0.9 输出**。覆盖全部选集、分页类型分支、可空字段与两个映射工具。数字 endCursor 必须失败，合法游标和统计不得丢失。覆盖无效会话、分析状态、错误响应和 Feedback。用真实工具返回值串联公开帖子与内部关联、建单，复核标签归属。已有指派、标签、分类和内部进展写入须可确认变更并用相同 commandId 恢复，避免扩大公开投影。
6. **P0.10 收口**。逐项核销差异与例外，更新消费者和指南。用隔离夹具分别只改一次输入约束、返回选集、权限声明，证明对应两端行为及目录同步变化。增加普通只读样例，证明无须重抄类型、字段和权限。检查手改产物、重复生成、干净构建与 CI。仅对已核准范围启用严格门禁。

验证从上文命令和[验证指南](../../infra/tooling/validation.md)选择。自动生成的预期值不能替代独立样本。最终报告分开列出合同覆盖、真实调用覆盖和未验证行为。

### P0.6 领域拆分验收

从 `911e70c76` 加原有未提交的 53 项工具和 P0.5 快照继续。当时的 Phoenix 领域模块拥有固定文档和现有变量规则，`源站注册表`按操作名装配。MCP 领域模块由 `registry.ts` 依既有顺序组合。`mcp_content.ex` 通过 CMS 门面复用现有领域函数。

上述固定操作目录已在 V2 移除。现行实现见 [Phoenix 合同导出](../../../backend/api/lib/groupher_server_web/graphql/public_schema.ex)和 [MCP 工具派生](../../../backend/mcp/src/public-contract.ts)。

```sh
bun backend/mcp/test/report-contract-baseline.ts > /tmp/groupher-p06.json
cmp /tmp/groupher-p06.json docs/architecture/roadmap/graphql-operation-contracts-p05.json
(cd backend/api && MIX_ENV=test mix mcp.export_operations --check)
(cd backend/mcp && bun run type-check && bun run test)
pnpm docs:check
```

报告与 P0.5 快照字节一致。固定文档和权限导出无漂移，工具目录和监控 JSON 无漂移。SDK 默认及 HTTP 仍注册 37 项，开启本地写入后仍注册 53 项。负例覆盖重复归属、错误操作类型、未登记请求和 TS 缺失绑定。

隔离库凭据、合同、Passport 和 OAuth 定向回归通过 52 项，MCP 测试通过 65 项。`docs:check` 通过，原 15 项 CMS 边界命中降为 0。单夹具 SQL 采样中，公开评论正文为 10 条、约 42 ms，Docs 树为 11 条、约 44 ms，公开工单详情为 17 条、约 24 ms，均为请求端到端耗时。业务调用覆盖以定向用例为准。

### P0.7 授权声明验收

在 P0.6 验收通过的同一 worktree 中，`Phoenix 授权声明`成为固定操作导出和源站渠道准入的共同入口。`scope`、`effect`、`requiredActions` 和 `channels` 随绑定导出。MCP 注册和执行使用渠道及客户端开关，发现读取 `requiredActions`，Workspace 区分业务权限与渠道要求。托管 OAuth 保留 `mcp:read`。手动写入需要客户端和源站两个开关，并且源站凭据必须是手动类型。MCP 源站的 Grant、实时 Passport 和领域 Gate 维持原有职责。

运行 `bun backend/mcp/test/report-contract-baseline.ts` 可复查 53 项声明。与 P0.5 比较时移除两版各自的授权字段，工具名、固定操作名、输入、输出投影、结果检查覆盖与注册模式一致。默认及 HTTP 各 37 项，本地开启写入后 53 项。该报告只覆盖固定操作准入和注册，真实 OAuth 与授权证据来自测试。

- `mix mcp.export_operations --check`、MCP 生成物检查、`pnpm contract:graphql`、`pnpm contract:graphql:generated` 和 `pnpm docs:check` 通过。
- MCP 65 项、Phoenix 隔离库定向回归 65 项通过。TS 覆盖客户端关闭和托管拒绝；Phoenix 覆盖源站关闭、手动开启、错误社区和撤权。真实签名的托管委托能读身份，带写 Grant 且开启源站写入时仍无法创建工单，未生成 Receipt。
- Workspace 复用 pnpm 离线缓存安装缺失的目标 worktree 依赖后，`pnpm --filter @groupher/frontend-workspace type-check` 通过。未执行浏览器验收。
- 启用 SQL 采样的单夹具请求中，流量来源允许为 9 条、约 210 ms，撤权为 7 条、约 19 ms；手动创建工单为 91 条、约 521 ms，同命令重放为 40 条、约 189 ms。时间为请求端到端样本。

### P0.8 输入约束

```text
固定文档变量 AST ---+
可执行 GraphQL SDL -+--> Phoenix InputContract --> 固定操作准入
领域额外限制 -------+             |
                                  +--> TS 绑定 --> SDK 运行校验
                                               +--> 静态工具合同
                                               +--> 发现实验参数
```

`输入合同编译器`读取变量 AST 与 Absinthe 类型，派生字段、列表、标量、枚举、必填项和默认值元数据。各领域只声明 SDL 无法表达的 MCP 限制，例如 UTF-8 字节范围、分页字段子集和 UUID。可选变量默认允许省略。显式 `null` 由领域标注，目前只用于清空工单排期。GraphQL 默认值继续由源站应用。

具名规则包括分页二选一、更新至少一个字段、UTC 时间窗顺序及长度。日期接受带秒的 UTC 时间，可用 `Z` 或零偏移，比较保留微秒精度。分页可省略，提交时必须选择一种合法形态。工单仅接受 offset 分页。源站原先容许的空分页对象以及空文章标签现在与既有 MCP 工具输入约束一致。工单标题搜索和进展按原始 UTF-8 字节计量，正文内容保持原样，标题搜索的业务层继续去除首尾空白。

评论模式是工具入口默认值。旧分析工具和 `current_user` 仍在工具入口丢弃未知参数，固定 GraphQL 变量输入始终拒绝未知键。独立实验的发现查询参数及 Feedback 自有参数归各自入口；`run_query` 复用已登记业务查询的输入。

`独立边界样本`声明期望后分别检查 TS wire schema 与 Phoenix 的真实固定操作准入。`跨端合同测试`另核对全部 53 个实际处理器发出的请求。

验收基线为 `911e70c76` 与已验收的 P0.7 工作区。交付涉及 Phoenix 领域声明、准入和导出，MCP 输入装配、执行验证和目录生成，以及两端边界测试。

```bash
(cd backend/api && MIX_ENV=test GRAPHQL_CONTRACT_SQL_EVIDENCE=1 mix test \
  test/groupher_server_web/{mcp_manifest_contract,credentials,context_service_auth}_test.exs \
  test/groupher_server/monitor/mcp_call_contract_test.exs)
(cd backend/api && MIX_ENV=test mix mcp.export_operations --check)
pnpm --filter @groupher/mcp-server test
bun backend/mcp/test/report-contract-baseline.ts
```

- Phoenix 定向通过 63 项，MCP 通过 65 项。65 个固定请求样本覆盖 53 项工具，49 组边界样本在两端均符合独立期望。静态目录的 53 项输入校验与注册器一致。与 P0.7 对照，固定文档、返回字段及渠道覆盖数据一致，默认、手动开启和托管分别注册 37、53 和 37 项。
- 测试使用同一 worktree 的 Dev Hub 隔离库 `groupher_mcp_design_689bade57e8b718e_test`。真实手动请求设置排期后以显式 `null` 清除，保留优先级，同一 `commandId` 可重放。单夹具端到端样本中，设置及清除排期各执行 50 条 SQL，分别约 9.8 ms 和 10.2 ms。流量来源允许和撤权分别执行 9 条和 7 条 SQL，约 5.7 ms 和 5.4 ms。
- 生成物只读检查、MCP 类型与格式检查、GraphQL 合同和文档检查通过。53 项的覆盖指固定请求与输入合同，真实数据库效果按定向样本取证。

### P0.9 输出验收

Phoenix 领域声明拥有工具名和特殊输出处理引用。固定选集与可执行 SDL 生成完整响应投影，MCP 从这个投影校验、去除未选字段，并在身份映射后校验公开结果。Feedback 只在业务结果通过校验后附加反馈引用。分页回归覆盖合法游标、数字游标拒绝以及 offset 统计保留。

MCP 的 `create_ticket_from_post` 和 `list_post_ticket_links` 使用公开文章工具返回的社区内 `innerId` 作为 `postNumber`。Phoenix 在授权后解析内部标识，公开文章投影维持原有边界。真实请求覆盖公开文章、建单和关联查询。指派、标签、分类、内部进展以命令返回值和内部详情分别读回，并用同一 `commandId` 重放，确认只生成一份 Receipt。跨社区标签和错误板块标签均被拒绝。

隔离库定向套件 63 项、MCP 67 项通过。单夹具 SQL 采样中，建单与重放分别为 95 和 44 条，约 71 和 38 ms。指派、标签、分类和内部进展分别为 55、54、53 和 51 条。重放测试核对了即时恢复，未验证后续编辑之后的历史响应重建。

### P0.10 收口

跨端合同测试添加一项仅在测试中存在的普通只读操作，分别变更输入长度、返回选集和权限声明。测试在 Phoenix 生成描述，并将同一份描述交给 MCP 验证运行时和目录字段。CI 的 MCP 测试校验两份 JSON 产物，Phoenix 导出检查覆盖固定操作绑定，第一分片同时从源码构建 MCP。

本地 MCP 67 项测试、格式、类型检查及空输出目录构建通过。独立夹具可在不连接数据库的情况下运行，输入、选集与权限三个变体通过。同一 Phoenix 导出器重复生成的 TS 绑定逐字节一致。完整 Phoenix 验收需要 Dev Hub 隔离库。远程 CI 与生产发布另有各自的验证记录。

隔离库恢复后，完整定向套件通过 64 项，其中跨端合同套件 6 项。分别手改 TS 绑定和工具目录，两个只读检查均拒绝漂移，恢复原始字节后通过。GraphQL 合同检查及文档检查通过。

## 现有 MCP 合同收敛

P0.10 的隔离夹具验证了解释器和目录派生，尚未完整覆盖注册、真实导出、SDK 调用和字段授权。本轮仅实施 C1 至 C4，覆盖既有 53 项。保持默认与托管各 37 项只读、手动双开关 16 项写入。每批先核对产物和独立负例，再放行下一批。原实现会话维护代码和测试，复核会话记录结论。不得以自动扩大开放清单消除差异。

### C1 至 C4 实施与验收

1. **C1 授权一致性**。逐项对照实际 Absinthe 根字段 Passport、Operation 声明、Gate Catalog 及 MCP 允许签发集合。保留领域授权和渠道批准两个决策。身份、特殊字段和显式差异给出原因，未知或不一致时检查失败。用故意改错的 Action、未开放 Action、渠道不匹配做负例，验证真实授权与撤权。
2. **C2 变量透传**。普通操作直接使用通过 wire 校验的变量。协议 intent 只留在协议层。仅真实转换允许具名映射。检查省略、显式 null、默认值、非法字段及新增可选字段穿过 handler 后的真实请求体。
3. **C3 共享投影**。优先提取重复的工单命令结果，逐组评估监控、评论、分析及内部工单选集。仅共享业务含义与披露范围一致的部分。固定文档仍独立可执行，禁止扩大选集。对照迁移前后的全部归一化 AST、返回字段和授权，验证特有字段保留及共享修改的影响范围。
4. **C4 完整链路**。隔离普通只读夹具经过实际 Registry、Exporter、生成绑定、SDK tools/list 与 tools/call、Phoenix 固定准入和真实 Passport。分开改变输入、选集、权限，分别验证目录、请求与实际结果或拒绝。错误权限声明须被 C1 识别。测试夹具不得进入正式工具目录。保留独立期望值，接入现有 CI 并记录本地与远端验证边界。

### C5 至 C7 后续规划

- **C5 监控字段策略**。允许显式选择有界整数、枚举等摘要类型，从输入合同派生范围。新增获准字段无需修改生成器分支。验证正文、搜索词、凭据、内部 ID 不进入摘要。
- **C6 处理器与解释器**。由 Phoenix 指定处理器引用，TS 声明所需结构与语义，减少反向名单。保留特殊映射严格绑定。检查未知约束、非法引用和两端边界判定，采用固定种子的差异测试。
- **C7 静态类型**。从现有操作合同派生 TS OperationInput 和 OperationOutput，区分 GraphQL 投影与最终映射结果。验证新增字段自动推导、错误输入编译失败，避免额外手写类型表。

### C1 授权一致性验收

基于 `911e70c76` 和 P0.10 工作区，`授权检查`在导出与 `--check` 前执行。现有 CI 第一分片运行该检查。51 个社区操作的实际 Passport Action 与固定声明逐项匹配，并在 Gate Catalog 中均为可授予的社区权限。两项身份例外及固定别名见[授权指南](../../mcp/authorization.md)。手动渠道覆盖 12 个动作，托管覆盖其中 6 个读取动作。批准集合与各渠道声明双向核对，源站开关继续控制手动写入的实际签发与执行。

```sh
cd backend/api
MIX_ENV=test mix mcp.export_operations --check
MIX_ENV=test GRAPHQL_CONTRACT_SQL_EVIDENCE=1 mix test test/groupher_server_web/{mcp_authorization_contract,mcp_manifest_contract,credentials,context_service_auth,mcp_oauth_e2e}_test.exs
```

隔离库 `groupher_mcp_design_689bade57e8b718e_test` 定向测试 67 项通过。错误 Action、实际字段匹配但未批准的 `ticket.manage_visibility`、写操作声明托管渠道、未知根字段和额外身份例外均被拒绝。真实授权覆盖签名委托、手动写开关、撤权后仍有 Grant 的拒绝和身份读取。单夹具流量来源允许为 9 条 SQL、约 6.9 ms，撤权后拒绝为 7 条、约 3.6 ms。手动建单与重放分别为 95 和 44 条 SQL，约 136 和 57 ms。上述为本地请求样本，远程 CI 尚未运行。

### C2 变量透传验收

在 C1 工作区中移除各领域的手写变量函数。SDK 应用工具默认值并提取 Feedback 的 `intent`，[处理器](../../../backend/mcp/src/tools.ts)通过 wire schema 校验后直接交给 GraphQL 客户端。现有 53 项均使用该路径。旧分析工具与 `current_user` 在 SDK 入口丢弃未知参数，处理器的 wire 校验拒绝额外字段。

`HTTP 请求体测试`只在测试模块替换概览绑定，新增可选布尔变量 `sample`。SDK 调用后 HTTP 请求体保留 `sample: false`，省略的 `days`、Feedback 的 `intent` 和额外参数均未发送。非法参数在发送前被拒绝。评论列表补上 `REPLIES`，更新工单保留显式 `plannedStartAt: null` 且省略 `plannedEndAt`。新变量仅用于隔离测试，真实源站验证覆盖现有合同。

```sh
pnpm --filter @groupher/mcp-server test
pnpm --filter @groupher/mcp-server type-check
pnpm --filter @groupher/mcp-server format:check
(cd backend/api && MIX_ENV=test mix test test/groupher_server_web/mcp_manifest_contract_test.exs)
```

MCP 70 项、Phoenix 跨端 6 项通过。65 个请求样本覆盖 53 项工具。静态合同、类型、格式和文档检查通过。

### C3 共享选集验收

C2 工作区的 53 项操作作为基线。共享选集在领域模块内展开，导出的每份文档均可独立执行。工单命令共享已获准的手动写入结果摘要，具体动作仍各自校验。指派、标签、分类、进展、来源、排序和排期字段留在各自命令。内部列表与看板共用条目和 offset 分页，关联列表只共享条目，详情保留独立的私有字段。公开工单共用摘要，详情单独保留正文。评论和回复共享分页，环境与位置分析共享相同的维度统计。

日志、API 和 MCP 汇总分别受不同权限约束，保留独立声明。页面、来源和流量分析的指标、错误信息及粒度不同。公开工单看板、列表与反馈的分页分支或条目语义不同。内部工单与公开工单的披露范围不同，独立维护。

逐项解析 C2 绑定和当前文档，递归去除位置与结构体标记后比较 AST，另比对授权、输出合同及实际根字段检查。53 项全部一致，TS 绑定、工具目录和监控合同与 C2 逐字节相同。临时模块逐个在共享选集前插入 `__typename`，核对受影响的操作数依次为工单命令 16、评论分页 2、内部条目 4、内部分页 3、公开工单摘要 3、分析维度 2。去除测试字段后文档逐字节还原。测试字段只存在于临时模块。

```sh
(cd backend/api && MIX_ENV=test mix mcp.export_operations --check)
(cd backend/api && MIX_ENV=test mix test test/groupher_server_web/{mcp_manifest_contract,mcp_authorization_contract,credentials}_test.exs)
pnpm --filter @groupher/mcp-server test
```

本地隔离库 Phoenix 定向 52 项、MCP 70 项通过。首次导出检查报告过期，独立渲染与 C2 基线逐字节一致，重新运行只读检查通过。远程 CI 未运行。

### C4 完整链路验收

基于 C3 工作区，`Phoenix 测试`用实际 Registry 注册一个普通只读操作，合入内存中的固定注册表，再由正式导出器生成临时 TS 绑定。`SDK 夹具`在独立目录加载这些绑定和生产 MCP 模块，执行 `tools/list`、`tools/call` 与目录生成。临时目录在测试后删除。正式注册表仍拒绝该操作，正式目录中没有夹具。

```text
Registry -> 导出器 -> 临时 TS 绑定 -> SDK tools/list + tools/call
                                         |
                              GraphQL 客户端请求体
                                         |
                           测试进程转交给固定操作准入
                                         |
                      Absinthe -> Passport -> 真实 resolver
                                         |
                               业务响应 -> SDK 结果
```

每次只启用一个变体。基线读取社区 slug。收紧社区输入长度后，SDK 和目录同步显示上限 1，调用在发送前失败，Phoenix 独立拒绝相同输入。增加 title 选集后，目录、请求和真实响应都包含该字段。仅改 Action 时，C1 在导出阶段拒绝错误声明。切换到匹配的分析根字段与 Action 后，原凭据因缺少分析 Grant 被拒绝。撤销用户实时权限并保留原 Grant 时，基线查询同样被拒绝。两次均核对了 Passport 错误码 4353。

```sh
cd backend/api
MIX_ENV=test mix mcp.export_operations --check
MIX_ENV=test GRAPHQL_CONTRACT_SQL_EVIDENCE=1 mix test test/groupher_server_web/{mcp_sdk_contract,mcp_authorization_contract,mcp_manifest_contract,credentials,context_service_auth,mcp_oauth_e2e}_test.exs
```

隔离库定向 68 项通过，文档检查通过。现有凭据测试的真实 HTTP 社区读取为 9 条 SQL、约 5.4 ms，分析允许与撤权分别为 9 和 7 条 SQL、约 3.9 和 2.7 ms。夹具使用 SDK 内存传输及测试进程转交请求，凭据通过真实校验，固定准入后调用 Absinthe。现有凭据与 OAuth 测试另行覆盖真实 HTTP 路由。CI 已安装 Bun 与 MCP 依赖，常规 ExUnit 分片自动收集该测试。远程 CI 尚未运行。

重新编译后导出检查通过，随后两次独立只读检查均通过。与 C3 基线的生成绑定逐字节相同，首次过期提示未复现，原因未确定。

### 分批复核结论

C1 至 C4 本地通过。复核了授权检查的根字段与身份例外、变量透传的三项独立测试、隔离注册及真实 Passport 调用路径。最终复跑 MCP 13 个文件共 70 项通过。与 C1 开始前保存的基线逐项比较，53 份文档通过 SDL 校验，规范化 AST、工具名、返回字段、业务动作和渠道均一致。C5 至 C7 仍为规划。
