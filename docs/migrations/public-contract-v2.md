# Groupher Public Contract V2 架构与重构计划

> 状态为 P0 至 P8 本地实施及验收完成，P9 终审修复已完成本地回归。基线为 `docs/mcp-capability-design` 的 `911e70c76` 及该工作树的 MCP 未提交改动。见 [P0 审计矩阵](evidence/public-contract-v2-p0.json)、[当前差异基线](evidence/public-contract-v2-reviewed.json)、[验收记录](evidence/public-contract-v2-validation.md)、[Contracts](../architecture/contracts.md)、[MCP](../mcp/README.md) 和[授权合同](../mcp/authorization.md)。

后续实施见 [V2.1 执行计划](public-contract-simplification.md)。本页保留 V2 当时的设计与验收边界。

**一个业务接口只在提供方定义一次。API 和 MCP 共用接口定义，各自签发凭据、按社区勾选权限、独立撤销。** 消费者按需选择 GraphQL 返回字段。业务开发者无需维护第二套操作清单。

不做历史兼容。以目标合同一次切换受影响的提供方和消费者，不保留旧字段别名、旧参数分支、双注册表、旧格式解析或失败回退。不得将旧授权自动扩大为新能力。历史证据仅用于识别差异。

## 开发者需要维护什么

以[从帖子创建工单](../../backend/api/lib/groupher_server_web/schema/cms/mutations/ticket.ex)为例。沿用已有 `createTicketFromPost`、`postId`、Resolver 和 CMS 命令。所有渠道使用相同的帖子标识。若某个上游查询缺少建单所需标识，修正共享查询及其消费路径，不再增加按渠道命名的 Mutation。

对已有完整授权声明、能够确定资源范围的普通接口，只新增一行 `meta(:public_contract, true)`。缺少授权依据的接口先按下文补齐。

```elixir
@desc "从帖子创建工单"
field :create_ticket_from_post, :ticket do
  meta(:public_contract, true)

  arg(:command_id, non_null(:id))
  arg(:community, non_null(:string))
  arg(:post_id, non_null(:id))
  arg(:title, :string)
  arg(:digest, :string)

  middleware(M.Authorize, :login)
  middleware(M.Passport, action: Action.ticket_create())
  middleware(M.FrontDesk, :community)
  resolve(&R.CMS.Tickets.create_from_post/3)
end
```

| 谁维护     | 内容                                                                                                               |
| ---------- | ------------------------------------------------------------------------------------------------------------------ |
| 业务开发者 | Schema、业务描述、Resolver、Context 实现、资源授权和业务测试。新增权限时才修改动作目录。建单已存在 `ticket.create` |
| 平台维护者 | 提供方导出器、渠道策略、凭据流程、动态请求构造、通用校验、预算和监控采集规则                                       |
| 自动生成   | 操作名、读写类型、描述、参数、返回类型引用、Passport Action、TS 类型、工具参数及普通工具注册                       |
| 消费者     | 前端页面选集与交互、模型需要的字段、必要的工具说明覆盖。后续 CLI 与 SDK 复用合同                                   |

一次建单可以只取 `id`，另一次可以取 `id title status`。选集变化不改变业务命令身份。相同 `commandId` 和业务参数重试不得重复创建工单。重放也要重新校验当前读取权限。

## 合同生成与消费

```text
permissions/actions.contract.json → 生成 Elixir / TS Action
                                            ↓
Absinthe Schema + public_contract + Passport 声明
        ├── 完整 SDL → GraphQL Codegen + 页面文档 → 前端
        └── 编译后的外部合同视图 ──→ Phoenix 外部请求准入
                  ├── public.graphql → 标准 GraphQL 工具链
                  └── operations.generated.json → 权限与操作限制
                      两份产物 → MCP 工具与 Workspace 目录 / 后续 CLI、SDK

各渠道请求 → 身份与渠道准入 → GraphQL 校验与预算 → 字段授权
          → 共享 Resolver → 所属 Context Facade → 业务结果
```

- `packages/contracts` 保存语言无关协议和派生产物。Provider 各自拥有实现。Phoenix 覆盖 CMS、Analysis、Monitor、Accounts 等顶层 Context。其他子应用将来可以独立导出自己的协议，无需借道 CMS 或统一改用 GraphQL。
- `public_contract` 表示纳入正式外部合同。由业务根字段的 `meta(:public_contract, true)` 声明，不再另设 `expose`、`select` 或逐客户端布尔开关。普通浏览器会话继续走原有准入，前端专用查询不必全部对外开放。
- Phoenix 从编译后的 Schema 构建一份外部合同视图，导出与执行共享根字段、参数限制、字段可见性和授权依据。目标产物位于 `packages/contracts/operations/`。运行时直接执行相同规则，直接请求 Phoenix 也不能访问合同之外的字段。
- `public.graphql` 保存过滤后的标准 SDL，是外部类型的唯一来源。按开放根字段遍历可达类型，保留描述、默认值、字段参数、枚举、标量、列表、可空性、递归、接口和联合类型。过滤后检查引用完整性及 Schema 有效性。TS 类型、请求构造和校验优先复用标准 GraphQL 工具。
- `operations.generated.json` 以 `Query.field` 或 `Mutation.field` 为键，只补充 SDL 未表达的授权作用域、Action 与操作限制。例如 `Mutation.createTicketFromPost` 对应 `community` 和 `ticket.create`。禁止复制类型树、参数定义、固定文档或维护第二份手写注册表。
- 业务约束由服务端统一执行。Schema 无法表达的字节上限、互斥、时间窗口等复用通用约束，客户端能派生的校验用于提前报错。对输入对象、枚举及敏感输出变更生成差异报告，防止新增字段无意扩大授权。
- 目标导出命令为 `mix graphql.export_public_contract` 和只读 `--check`。检查两份产物是否对应同一份 Schema、是否过期、重复生成是否稳定。Phoenix 不依赖 TS 反向生成授权规则。
- MCP 只负责身份传输、工具发现、请求构造、结果呈现、Feedback 和观测。Zod 限于当前 MCP SDK 适配层。Workspace 目录描述可选返回类型和默认行为，不承诺每次都返回同一组字段。

## 权限勾选与执行

### 当前实际路径

[创建凭据](../../frontend/core/unit/DsbThread/ThirdPart/Credentials/CredentialForm.tsx)和[编辑授权](../../frontend/core/unit/DsbThread/ThirdPart/Credentials/GrantEditor.tsx)按 `mode` 与社区读取选项，使用权限勾选列表。后端[凭据 Resolver](../../backend/api/lib/groupher_server_web/resolvers/credentials.ex)按模式分发。API 从 `PublicContract` 读取已标记的字段，MCP 从 CMS 的渠道名单取值。当前仅 `analysisTrendsOverview` 使用 API 标记。

手动 MCP 可以只建立身份、不绑定社区。当前[托管 OAuth 签发](../../backend/api/lib/groupher_server_web/controller/mcp_authorization.ex)按绑定信息选择仅身份或指定社区的 `analysis.web.read`。不能把工具列表中的全部读取能力都视为已授予，也不能把手动凭据的多选界面描述为当前 OAuth 同意页行为。

### V2 必须满足的规则

1. API 和 MCP 共用 Action 名称。凭据按 `mode` 区分 API 与 MCP，按 `type` 区分手动与 OAuth。每条 Grant 绑定具体凭据和社区。勾选的是权限动作，同一动作可对应多个获准操作。
2. Workspace 分别展示 API、MCP 的可授权动作。候选项来自统一合同，经过渠道策略、权限依赖和操作者可授予范围过滤。创建、添加社区、编辑、撤销都由后端复核，不能只靠前端隐藏选项。
3. 凭据不可跨模式使用。新增合同不自动勾选任何权限。已有 Grant 是否覆盖新增操作按下节审查。手动 MCP 写入须同时满足客户端开关、源站开关、获准操作、该社区的 Grant 与实时业务权限。托管 OAuth 继续只读。
4. 每次调用按实际根字段、实际社区和当前 actor 校验。社区授权取该凭据的 Grant 与实时权限交集，并检查依赖和资源可见性。仅身份操作限制为本人授权范围。公开读取仍需遵守外部凭据政策，不能改变浏览器匿名访问语义。
5. 渠道策略归接入层。凭据签发、存储与撤销通过身份和凭据所属 Context。Passport 判断权限事实及依赖，CMS 保留社区成员事实与业务资源授权。业务 Context 不按 MCP、CLI、SDK 分支处理业务。
6. 无法映射到目标权限的旧授权停止生效，需要时重新授权。不得靠旧 Action 别名或默认全选维持调用。

### 授权依据与能力变更

| 类别     | 必须能从提供方确定的依据                                                                |
| -------- | --------------------------------------------------------------------------------------- |
| 本人身份 | 明确的本人身份约束，有效凭据只能访问本人的获准数据                                      |
| 公开读取 | 明确的公开资源视图和外部凭据要求。若要求社区 Grant，仍须复核实际社区、Action 与实时权限 |
| 社区授权 | 可授予的 Passport Action、社区定位方式与资源授权规则                                    |

优先复用现有声明。无法推导时在提供方补充明确的业务授权依据，缺失或冲突时导出失败，运行时拒绝。禁止从缺少 Passport 推断公开。例如[共享工单详情](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex#L1360)只有登录和社区中间件，[现有 MCP 入口](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex#L864)还声明了 `ticket.read_internal`。迁移前须证明凭据授权与实际资源授权均成立，保持浏览器原有访问语义。

**Action 是最小勾选单位。** 新增根字段、参数值、关联路径或输出字段时，差异报告列出受影响的 Action、渠道与已有 Grant。只有审查确认资源范围、数据敏感度和副作用均未扩大，才能沿用原 Grant。独立新增能力须拆分 Action 并重新授权，不能仅凭 Action 同名放行。无法确认时暂停开放该变化。

渠道策略按作用域、读写效果、凭据模式与类型、依赖和开关判断。普通操作禁止逐项登记渠道名单。确有特殊限制时，在提供方明确限制及理由，签发、发现和执行复用同一依据。

**验收例子**。同一个人、同一社区、两张凭据。API 勾选分析读取，MCP 仅身份。API 可以读分析，MCP 被拒。单独给 MCP 勾选分析读取后两边均可读。撤销 API 的 Grant 后 MCP 仍可读。再撤销该用户的实时分析权限，MCP 也必须拒绝。另测反向勾选、第二社区、凭据互换、同一模式两张凭据及 OAuth 不能写入。

## 动态字段与请求准入

MCP 一次工具调用绑定一个获准的真实根字段。消费者自由选择 `id`、`title`、`assignees.user.login` 等字段。省略选集时由适配层提供有限默认值，禁止自动展开整棵对象树。P0 比较原生 GraphQL 选集与字段路径数组，验证嵌套参数、别名、联合类型、错误反馈和上下文体积。优先验证原生选集，适配层解析并组合 AST，根字段和业务参数由工具绑定。P0 记录取舍，P2 按选定格式贯通。

`public.graphql` 描述所有外部操作可能用到的类型范围。工具目录只提供用途、参数、返回类型与默认行为，按需从同一合同取得当前入口和授权范围内的字段说明，避免每个工具重复携带整份 Schema。类型发现和内省也须遵守可见性规则。本轮不新增发现工具。

1. 服务端根据真实解析结果识别根字段和参数，不能信任客户端自报操作名。检查渠道、社区、Grant、变量和读写开关。禁止一个工具夹带额外根操作或批请求。别名、片段、指令和内联参数不能绕过实际字段检查。
2. 复用 GraphQL 原生类型、参数、选集和复杂度校验。保留[执行预算](../architecture/graphql-execution.md)，普通入口 36,000，API 与 MCP 各 3,000。超限在 Resolver 前拒绝，返回可供客户端缩减选集的错误。保留 Token、分页、额度与限流规则。
3. 对嵌套字段、关联对象、草稿、内部工单、身份数据逐项核对真实授权。复杂度只控制成本。已知禁止的写入选集须在执行前拒绝，依赖具体对象的读取权限仍在解析时检查。区分写入已成功但返回字段解析失败与写入被拒绝，重试使用同一命令标识。
4. 返回解析器按实际请求校验结构，处理 null、部分错误、业务状态及身份映射。监控只采集服务端批准的有限摘要，不自动记录正文、搜索词、凭据或内部标识。

### 共享类型和参数限制

[Ticket](../../backend/api/lib/groupher_server_web/schema/cms/spec.ex#L652) 同时承载公开与内部视图。按入口、实际资源和 actor 约束数据投影及嵌套字段。用同一张含未发布修改的工单分别请求公开详情和内部详情，覆盖 `draftContent`、`publicationPreview`、关联用户与来源。公开路径不得返回内部数据，即使调用者另有内部读取权限。通过别名、片段、直接 HTTP 和重放验证相同边界。确需区分类型时按业务视图拆分，禁止按渠道复制对象或恢复固定选集。

`旧工具文档`固定 `visibility: INTERNAL`，[共享 Mutation](../../backend/api/lib/groupher_server_web/schema/cms/mutations/ticket.ex#L194)还接受 `PUBLIC`。现有内部更新能力必须由服务端强制限制为 `INTERNAL`。验证变量和内联传入 `PUBLIC` 均在写入前被拒，浏览器原有公开发布能力不变。其他固定参数逐项区分业务规则、授权限制和展示默认值，迁入对应层后才能删除旧文档。

### 写入结果与重试

命令提交状态和 GraphQL 字段解析状态分开判断。Phoenix 从命令执行结果或 Receipt 确认提交状态，通过选集之外的响应元数据传递给适配层。不得依赖消费者选择 `id`，也不能仅凭 HTTP 状态、`data: null` 或 `errors` 推断事务是否提交。

| 可确认的结果             | 消费者行为                                                          |
| ------------------------ | ------------------------------------------------------------------- |
| 执行前拒绝               | 展示拒绝原因。准入失败不得产生业务记录、Receipt 或业务副作用        |
| 业务执行失败，确认未提交 | 返回业务错误，按冲突或校验结果处理，不能当作返回字段失败            |
| 已提交，返回完整         | 使用结果                                                            |
| 已提交，返回字段出错     | 保留允许返回的部分数据和错误，可缩减选集，用原 `commandId` 恢复结果 |

客户端遇到断连、超时或缺少提交证据时，结果未知。保留原 `commandId` 和业务参数，按同一命令恢复，禁止换号自动重试。

重放时重新检查凭据、Grant、资源和字段权限。权限收回后不得通过 Receipt 取回受限内容。验证事务提交后非空字段报错导致根结果为 null、响应丢失、改选集恢复及同号异参冲突，核对数据库只发生一次业务写入和对应副作用。

### P9 终审修复

工单 `plainText` 由公开和内部读取视图提供。命令返回的工单可能包含草稿，所有写入口在执行前拒绝此字段，包括别名、片段和重放。MCP 在构造请求时拒绝条件指令，按响应键合并重复字段的子选集。默认读选集按可见性从 SDL 派生，最多三层、24 个字段，写选集只取直接标量。见[验收记录](evidence/public-contract-v2-validation.md)。

## 现有实现处置

| 处置     | 内容                                                                                                                                                                             |
| -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 保留     | Absinthe、GraphQL Codegen、共享 Resolver 和 Context Facade、Passport、Gate、Lifecycle、Command / Receipt、OAuth、stdio、HTTP Worker、限流、Feedback、Insights 和真实权限测试     |
| 删除     | 等价的 MCP 专属业务根字段、Resolver 和 Object，`:mcp_body`、渠道专属标识转换、`@command_result`、整份 AST 等值比较、普通操作手写 Document、重复 Action、逐项 TS 绑定和旧生成格式 |
| 重做     | PublicContract、外部凭据准入、MCP 请求验证、生成器、输入输出解释、工具注册、动态执行、监控摘要与 Workspace 目录。用实际行为验收替代旧文档逐字一致断言                            |
| 单独判断 | 身份与授权社区、发现实验、Monitor 的 MCP 产品关联。检查实际职责，不能仅因名称含 MCP 删除功能                                                                                     |

### 53 个操作的审计范围

| 分组              | 数量 | 重点                                                                                           |
| ----------------- | ---: | ---------------------------------------------------------------------------------------------- |
| 已复用 Query      |   12 | 身份、Analysis、Monitor 的授权和特殊结果处理                                                   |
| 已复用 Mutation   |   15 | 参数与语义，特别核对 `addTicketUpdate` 固定 INTERNAL、版本字段和 `linkTicketSource` 的来源参数 |
| 授权社区查询      |    1 | 仅返回当前凭据有效社区及能力                                                                   |
| 新增工单 Query    |   13 | 原有根字段、权限、分页及关联读取                                                               |
| 新增内容 Query    |   11 | 公开视图、资源定位、数据量与副作用                                                             |
| 新增建单 Mutation |    1 | 统一 `postId` 与共享命令                                                                       |

以下是候选映射，P0 逐项验证。25 个新增根字段和 14 个新增 Object 都需有去留结论。53 是审计基数，最终工具数按业务能力决定。

| MCP 根字段（省略 mcp 前缀）                                                   | 共享入口或核对方向                                                             |
| ----------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| CreateTicketFromPost、InternalPostTicketLinks                                 | `createTicketFromPost`、`postTicketLinksInternal`，两处统一帖子标识            |
| InternalTicket、InternalTicketPage、InternalTicketSearch、InternalTicketBoard | `ticketInternal`、`ticketPageInternal`、`ticketSearch`、`ticketKanbanInternal` |
| InternalTicketDependencies                                                    | `ticketDependenciesInternal`，核对列表上限及截断语义                           |
| PublicTicket、PublicTicketPage、PublicTicketBoard                             | `ticket`、`ticketPage`、`ticketKanban`                                         |
| PublicTicketBoardFeedback、PublicTicketTimeline                               | `ticketBoardFeedback`、`ticketTimeline`                                        |
| PublicTicketFeedbackSources、PublicFeedbackSourceTickets                      | `ticketFeedbackSources`、`ticketFeedbackSourceTickets`                         |
| CommunityInfo、CommunityTags、CommunityTagStats                               | `community`、`communityTagGroups`、`communityTagStats`，核对浏览计数与标签限制 |
| DocsTree、DocsCover                                                           | `docPublicTree`、`docCover`，树拍平等展示转换放在消费侧                        |
| PublicArticle、PublicArticlePage、PublicArticleStats                          | 对应文章详情、分页和 `articleStats`，核对公开版本、Markdown、分页和统计        |
| PublicComment、PublicCommentPage、PublicCommentReplies                        | 评论详情、`commentPage`、`commentReplyPage`，核对父资源、可见性和路径参数      |

## 分批实施与验收

批次按依赖顺序推进。每批记录变更范围、真实入口、允许与拒绝样本、风险及验证结果。旧 C1 至 C4 只作历史证据，C5 至 C7 的有效需求并入下列批次。

### P0　只读审计

输出逐操作矩阵，覆盖上表及 14 个 Object。逐项记录工具名、当前与目标根字段、社区定位、权限依据、可达字段、资源可见性、副作用、消费者、处置和测试。把固定选集、参数别名、固定业务值和授权限制分列，标明每项限制迁往何处。另列 API、手动 MCP、OAuth 的签发与执行范围，追踪业务层渠道耦合。

用现有样本比较两种选集表达，确认类型发现路径和五个试点的允许、拒绝样本。收集真实请求、SQL、延迟、预算和产物基线。先报告，核对可比性后再启用门禁。

### P1　统一声明与独立授权

先确定接入层、凭据所属 Context、Passport 与 CMS 的职责。新路径从此批起遵守边界，P7 清理剩余旧引用。将 `packages/contracts/gate.contract.json` 改为 `packages/contracts/permissions/actions.contract.json`，同步生成器、导入和检查入口。替换旧 API 标记，复用 Passport 提取逻辑。以 `analysisTrendsOverview` 打通签发、编辑和执行，跑通两张凭据验收例子。覆盖三类准入、缺失声明、同 Action 等价新增和扩权拒绝。复核 `mcp.content.read` 的业务含义，保留必要授权边界。验证浏览器匿名和登录路径不变。

### P2　生成合同并贯通首次读取

实现标准 SDL 与薄元数据导出、TS 消费和差异报告。CI 从本批起先运行只读检查，再做任何覆盖生成物的步骤。覆盖默认值、必填、显式 null、列表、递归、枚举、接口、联合类型、自定义标量、引用缺失、错误 Action、生成物过期及重复生成稳定性。验证 UTF-8 字节长度、时间窗口和字段互斥。

以 `analysisTrendsOverview` 贯通导出、工具发现、动态请求、服务端准入与返回解析。先对该入口落实单根、授权和预算检查，再切换入口。通过隔离测试新增一个授权依据完整的普通查询，仅改业务 Schema 和必要业务实现，验证获准后自动出现在 `tools/list`，`tools/call` 可使用两种合法选集。不得手补 TS 工具、Workspace 条目、文档、Action 名单或 Zod 字段。

### P3　公开与内部工单读取

用 `ticketPageInternal` 和 `ticket` 扩展验证分页、关联读取、公开投影与动态字段授权。验证同一操作不同合法选集、字段别名、片段、未授权嵌套资源、额外根字段、错误社区、非法变量、超预算及拒绝时机。核对工具发现与直接 HTTP 请求的访问范围。随对应入口切换移除旧固定文档判断，禁止校验失败后尝试另一套规则。

### P4　写入试点

贯通 `createTicketFromPost` 和 `addTicketUpdate`。验证模型从共享上游查询取得 `postId`，所需读取路径随试点一起交付。验证内部更新限制、版本冲突、双开关、OAuth 拒写、四种已知结果及客户端结果未知时的恢复。核对准入拒绝时没有业务记录、Receipt 或业务副作用。验证改选集重放、撤权、同号异参与数据库写入次数。五个试点通过后再扩大迁移。

### P5　工单迁移

按内部列表与看板、依赖与帖子关联、公开工单与反馈、写操作四组迁移。每组同时切换生产者与消费者，删除重复根字段和 Resolver，验证浏览器原入口。覆盖事务、版本冲突、重复命令、参数冲突、撤权、动态重放、草稿隔离和双开关。记录 SQL、事务耗时与 P0 对照。

### P6　内容和剩余操作

依次迁移社区与标签、文章、评论、Docs、分析与监控、身份与授权社区。逐项验证匿名公开视图、私有数据隔离、统计副作用、分页和正文预算。业务层确有缺失时补通用能力。关闭全部 53 条审计记录，说明合并或删除的业务理由。

### P7　清理职责与监控依赖

移出 CMS 中的渠道名单、签发模式判断和 MCP 专属读取分支。核对 `mcp_product_link` 的 Monitor 归属、事务及 Receipt 所有权。监控摘要由服务端策略派生，解除 `Phoenix → TS → Phoenix` 的监控合同依赖。验证授权社区、反馈、调用追踪、Insights 和 Workspace 目录，确认敏感输入不进入摘要。

### P8　收尾与交付

清除旧导出器、旧文件、旧命名引用、重复处理器及失效快照，更新当前模块指南和 CI。目标入口为 `pnpm contracts:generate`、`pnpm contracts:report`、`pnpm contracts:check`。只读检查先于任何覆盖生成物的步骤。按[验证指南](../infra/tooling/validation.md)执行 GraphQL、后端、MCP、前端、文档和跨端验收，记录当前工作树、CI 和生产状态。

最终要求普通操作无额外业务 Schema、手写 MCP 文档、重复动作、固定返回列表和逐项 TS 注册。用 P2 新增操作试验、P1 权限矩阵、P2 至 P4 五个试点、真实 HTTP、浏览器和数据库证据验收。切换失败时停止开放受影响操作并回退整批发布，不保留线上双实现。

## 范围外

本轮不建设完整 CLI、独立 SDK、多语言客户端或其他 Provider 的全量导出，不迁移全部前端查询，不更换 MCP SDK，不扩展发现实验或新工具，不包含生产开放。后续扩展以 V2 通过验收为前提。
