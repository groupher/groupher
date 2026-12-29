# Groupher Public Contract V2.1 执行计划

> 本地实施和验收进度见[逐批记录](evidence/public-contract-v2.1-validation.md)。接续 [V2](public-contract-v2.md) 的 P9，基线为 `docs/mcp-capability-design` 的 `8db53e73d`。[V2 验收](evidence/public-contract-v2-validation.md)记录已完成的行为。下文的现状描述以该基线为准，线上切换须另行执行。

## 重复授权发生在哪里

以 [analysisActiveVisitors](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex#L547) 的成功 MCP 请求为例。API 当前只放行 reporting 读取，使用 [analysisTrendsOverview](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex#L534) 可检查相同的中间件组合。

1. [PublicAdmission](../../backend/api/lib/groupher_server_web/graphql/public_admission.ex) 检查实际根字段、参数和选集。API 可含多个根字段，MCP 一次一个根字段。
2. [Schema](../../backend/api/lib/groupher_server_web/schema.ex#L132) 在业务中间件链前插入 基线中的 AuthorizeApiField。它从 [Actor](../../backend/api/lib/groupher_server/auth/actor.ex#L15) 的预加载列表中找社区 Grant，记录审计信息，调用 `CMS.community_passport_scope` 和 `Passport.allowed?`。成功时返回 resolution，未传递已加载的 Scope。
3. [M.Passport](../../backend/api/lib/groupher_server_web/middleware/passport.ex#L106) 再定位社区，调用同一 Scope 加载和权限判断，将结果存入当前字段的 `resolution.private`。[Passport.Permissions](../../backend/api/lib/groupher_server/passport/permissions.ex#L35) 已检查凭据归属、社区、动作依赖及实时权限。两次调用的 thread 参数也可能不同，不能只保留第一次。
4. 每次 [community_scope](../../backend/api/lib/groupher_server/cms/gate/passport_access/store.ex#L125) 分别读取 [全局权限](../../backend/api/lib/groupher_server/passport/store.ex#L27)和[社区成员](../../backend/api/lib/groupher_server/cms/gate/passport_access/store.ex#L99)。Grant 查找本身不发 SQL。

V2 本地 HTTP 采样记录如下。按单请求表访问计数，仅作定位依据。复验时用[凭据测试](../../backend/api/test/groupher_server_web/credentials_test.exs)和 `GRAPHQL_CONTRACT_SQL_EVIDENCE=1`，固定 actor、社区、凭据、选集和夹具，分开记录字段准入、资源查询及事务阶段。

| 场景                      | 总 SQL | global_passports | communities_admins |
| ------------------------- | -----: | ---------------: | -----------------: |
| McpAnalysisActiveVisitors |     10 |                2 |                  2 |
| McpAnalysisWebSummary     |     11 |                2 |                  2 |
| McpCommunityLogsSummary   |     15 |                2 |                  2 |

[原有退出条件](../architecture/passport-request-scope.md#middleware-顺序与错误)已要求字段内只加载一次。V2 审查了声明共享和允许、拒绝结果，SQL 验收只比较请求总量，未把字段守卫也计入同一次授权。两份读同一声明的代码仍能执行两次。以上结论针对成功经过两层检查的字段。本人身份、只有 public_access 的字段、浏览器会话及提前拒绝路径需分别验证。

## 目标链路与职责

已有完整业务授权和资源语义的普通根只需额外加 `meta(:open, true)`。它只决定能否对外提供。未标记默认关闭，已标记仍须授权。不增加渠道列表、`public_read`、独立权限表、View 或新的请求上下文。已开放字段的嵌套可见性继续按业务 Schema 明确控制。

```text
API / CLI / SDK ── API 凭据 ─┐
MCP SDK ───────── MCP 凭据 ─┴→ Auth.Actor → PublicAdmission ┐
浏览器 ───────────────────────── 原有会话或匿名路径 ─────────┴→ 业务 GraphQL
    → 已有参数解析与 FrontDesk 资源定位 → M.Passport → Resolver → Gate / Lifecycle / Command
```

图中顺序表示依赖。只按字段实际需要定位资源。协议、凭据模式、OAuth 只读和请求预算在接入层处理。**外部请求的业务权限统一由 Passport 裁决**。Resolver、CMS 和工具不得自行读取 Grant、判断渠道、拼权限名或实现角色例外。事务内需要复核时仍调用 Passport。

| 已有模块                         | V2.1 改动与边界                                                                                           | 必须能证明                                                         |
| -------------------------------- | --------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| Auth、Actor                      | 验证凭据及模式，提供可信身份和 Grant。签发、工具发现与实际执行复用 Passport 的动作依赖规则                | 身份来自服务端，凭据不能换模式，发现结果不代替执行时检查           |
| PublicAdmission、Schema          | 按实际选集检查开放根、嵌套字段和参数，复用导出的可见性规则。API 多根查询逐字段执行准入                    | 未开放根、缺少准入结果均拒绝，同请求合法兄弟字段仍可返回           |
| FrontDesk、现有资源定位函数      | 从 slug、filter、文章或评论路径取得实际社区和 thread。复用已定位资源                                      | 参数社区与实际归属冲突时拒绝，不能靠请求参数选一个有权的社区       |
| M.Passport、Passport.Permissions | 对社区操作在同字段内计算凭据授权、依赖和实时权限的交集，沿用 `resolution.private`。本人操作只绑定可信身份 | 缺 Grant 的 Lord 也拒绝，跨社区、缺依赖、已撤权均不能进入 Resolver |
| CredentialFieldAudit             | 消费实际准入和授权结果，记录响应路径、动作、可用的 Grant 和拒绝原因。早退也要记录                         | 别名、部分失败与无 Grant 可逐字段归因，审计不再请求授权            |
| Gate、Lifecycle、Command         | 处理资源关系、可见性、状态和事务锁。写入锁定后复核实时权限，重放按当前权限和选集返回                      | 公开路径不泄露草稿。撤权后拒绝重放。事务复核独立于字段准入         |

`AuthorizeApiField` 中的 Field 指 GraphQL 字段。名称沿自 API 凭据入口，V2 的 MCP 请求也经过这里。当前 API 未入目录的根可能在准入阶段留下空结果，靠这个中间件最终拒绝。先把逐字段拒绝和审计接到上表的模块，再移除其权限判断和 Schema 注入点。最终删除该模块，不增加 `AuthorizeMcpField`。若提前删除，未开放字段可能直接落到业务链。

同一字段只加载一次同一组授权事实。别名、兄弟字段、不同 thread、事务加锁后和 Receipt 重放分别求值。不能把缺失的 Scope 当作公开可读。浏览器原有匿名读取继续可用。凭据读取公开资源也必须有对应授权，且不能继承凭据所有者的预览能力。

### B0 必须记录的可见性规则

[PublicContract.declaration!](../../backend/api/lib/groupher_server_web/schema/public_contract.ex) 目前把仅有 Passport 的根推为 community，[PublicSchema.visible?](../../backend/api/lib/groupher_server_web/graphql/public_schema.ex) 又用 community 放行 internal。删除 public_access 前，先断开这个推导。open 只决定是否入目录，Passport 作用域只决定用哪组权限事实。字段可见性由业务 Schema 决定，具体记录与版本由 Gate 和业务查询决定。

| 根示例         | Passport 依据             | 供导出和运行时共用的可见性来源                                                                 |
| -------------- | ------------------------- | ---------------------------------------------------------------------------------------------- |
| ticket         | 社区 ticket.read          | 普通查询默认公开，只取已公开版本                                                               |
| ticketInternal | 社区 ticket.read_internal | 复用业务 Schema 的 visibility，在内部根显式标记 internal，绑定已有内部查询和对应 Passport 声明 |
| updateTicket   | 社区 ticket.update        | 从 Mutation 和已声明动作得到现有 command 范围，只返回该命令允许的字段                          |
| sessionState   | 可信本人                  | 从现有本人身份校验推导。若不能唯一识别，复用根 visibility 显式标记 identity，仅绑定本人        |

把现有 visible? 中的 community 分支逐项改用明确的内部读取语义，保持 public、read、command、按动作限定的 command 及 restricted 类型的原边界。普通公开查询禁止 internal 和 command 字段。导出器和准入共用同一计算，生成 SDL 的类型并集不能直接用于放行。缺少必要授权、内部标记和实际查询不符、本人标记无身份保障、声明冲突均阻断导出。不得从名称后缀推断。B0 对四例只记录现状证据、目标声明示例、预期差异与测试设计。B2 实现推导和回归测试，逐根核对全部 59 项，未经审查的扩大一律阻断。

### 同请求的不同根

身份属于请求，授权决定及有效数据范围属于根和它的子树。API 和 MCP 复用 PublicAdmission，保留请求 Actor。移除按单一 public_operation 删除全局 cur_user 的做法。先对选定操作做静态准入，检查每个根语法上可达的完整选集，禁止用 @skip 或 @include 隐藏禁选字段或非法参数。再按变量与条件指令确定实际执行的根，以响应键合并合法重复选集。只沿本根可达的内联与具名片段递归检查，片段复用时分别判断。不要按 Schema 字段名合并不同别名。

- 复用已有 public_operations 存放本次准入结果，按响应路径的首个响应键取回对应根声明。嵌套列表索引不改变根。授权事实只在根的 private 内复用，子字段不依赖 private 继承。由根查询返回已裁剪的业务数据。需要再查库的子字段通过现有字段路径和父资源归属调用共享 Gate，公开路径只用公开读取参数，禁止直接使用整次请求的管理员身份读取草稿。缺失路径拒绝。批量加载或缓存须区分社区、实际资源、版本与有效读取范围，否则禁止共享。
- 文档语法、类型、变量、互斥选集冲突等 GraphQL 校验失败时整体拒绝。合法文档中的未开放字段、禁选字段和权限不足在对应根执行前拒绝并审计，合法兄弟根按 GraphQL 非空传播规则返回。请求总预算超限整单拒绝。
- B1 用测试 Schema 覆盖同工单公开、内部和本人三根混查，交换顺序，独立片段、共用片段、跨社区同名别名、嵌套延迟加载、可空及非空错误、非法文档零执行。B2 在实际业务根的测试管线复验，B5 再走正式 API HTTP。不得为测试提前扩大产品范围。

## 目录与权限名称

按[产品决定](../product/workspace.md#集成凭据)共用正式目录。现有 113 个 Action 中社区 76、全局 21、文章 16。先对照 [59 个操作](../../packages/contracts/operations/operations.generated.json)及全部相关调用方按可独立授权的行为划界。默认公开读取用 `资源.read`，内部读取用 `资源.read_internal`。名称不改变默认拒绝策略。Article 表示跨文章类型，Comment 表示评论，Artiment 仅在同一能力确实同时作用于文章和评论时使用。监控对象是 MCP 或 API 时可保留对象名称。

现有 `mcp.content.read` 覆盖下列 24 项。下表为 B0 审查候选，最终按独立授权需求定组。

| 对象       | 现有根字段                                                              | 候选动作                                                     |
| ---------- | ----------------------------------------------------------------------- | ------------------------------------------------------------ |
| 社区与标签 | community、communityTagGroups、communityTagStats                        | community.read、community_tag.read、community_tag.stats.read |
| 文章       | post、postPage、blog、blogPage、changelog、changelogPage、doc、docPage  | post.read、blog.read、changelog.read、doc.read               |
| 文档结构   | docPublicTree、docCover                                                 | doc.read，沿用文档可见性                                     |
| 统计       | articleStats                                                            | article.stats.read，核对实际 thread 的读取授权               |
| 评论       | commentBody、commentPage、commentReplyPage                              | comment.read，检查父资源                                     |
| 工单       | ticket、ticketPage、ticketKanban、ticketTimeline                        | ticket.read                                                  |
| 反馈及来源 | ticketBoardFeedback、ticketFeedbackSources、ticketFeedbackSourceTickets | ticket.feedback.read，检查来源可见性和反向关联               |

余下 35 项沿用下列分组。表格用于迁移核对，运行时只读生成产物。

| 现有动作             | 根字段                                                                                                                                                                              | 处理                                                 |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------- |
| analysis.web.read    | analysisActiveVisitors、analysisTrendEnvironment、analysisTrendLocation、analysisTrendPages、analysisTrendSources、analysisTrendTraffic、analysisTrendsOverview、analysisWebSummary | 两种凭据均可选择这 8 项组成的同一能力                |
| api.monitor.read     | communityApiSummary                                                                                                                                                                 | 保留                                                 |
| identity.read        | authorizedCommunities、sessionState                                                                                                                                                 | 仅本人，不生成社区勾选项                             |
| logger.read          | communityLogsSummary                                                                                                                                                                | 保留                                                 |
| mcp.community.read   | communityMcpSummary                                                                                                                                                                 | 核实监控对象，和调用渠道解耦                         |
| ticket.assign        | setTicketAssignees                                                                                                                                                                  | 保留                                                 |
| ticket.create        | createTicketFromPost、createWorkerTicket                                                                                                                                            | 保留                                                 |
| ticket.link_source   | linkTicketSource、unlinkTicketSource                                                                                                                                                | 保留                                                 |
| ticket.manage_case   | addTicketCaseMember、addTicketCaseWorker、removeTicketCaseMember                                                                                                                    | 保留                                                 |
| ticket.read_internal | postTicketLinksInternal、ticketDependenciesInternal、ticketInternal、ticketKanbanInternal、ticketPageInternal、ticketSearch                                                         | 含 ticketSearch，禁止归入 ticket.read                |
| ticket.transition    | moveTicket、transitionTicket                                                                                                                                                        | 保留                                                 |
| ticket.update        | addTicketUpdate、ensureTicketDraft、setTicketDependency、setTicketFacets、setTicketTags、updateTicket                                                                               | 逐一核实草稿、更新记录、依赖、分类、标签和属性副作用 |

授权对象、资源范围、敏感度及副作用一致且无需独立撤销时复用同一动作。社区与标签默认共用 community.read，标签统计、文章统计和反馈来源须用实际返回数据和独立授权场景证明拆分必要性。不同文章类型、评论、公开与内部工单保持可独立授权。同组操作只要存在需要分别授予的敏感读取或副作用，就在切换前拆分 Action 并补正反例。关联字段不得顺带暴露另一个动作保护的数据。例如只有 comment.read 时可以检查父文章可见性，不能据此返回受限文章正文。普通公开评论只要求 comment.read 和父资源可见，不授予父文章正文权限。需要受限父内容的其他操作用既有 requires 或 requires_thread 显式声明依赖，无法确定所需 thread 时拒绝。动作名、作用域和依赖只在[动作目录](../../packages/contracts/permissions/actions.contract.json)维护一次。业务字段使用生成的 Passport 声明，导出器从声明推导，不从字段名猜权限。

### 权限来源与管理员迁移

以下为保守实施默认值，B0 对每个动作补齐角色、模板、可分配性、可签发性及执行反例。复用 Passport 现有 Root、Lord、社区权限和依赖判断，签发还要满足既有凭据管理资格。任何角色使用凭据均受 Grant 限制。

| 能力                 | 用户资格及签发上限                                                                                 | 执行时另查                                                            |
| -------------------- | -------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| post.read 等公开读取 | Root、对应社区 Lord 或被明确授予动作及依赖的管理员。普通成员浏览权和文章管理权均不自动授予委托资格 | 当前 Grant、实时资格、Gate 公开可见性。转私有后禁止继续按公开路径取数 |
| ticket.read_internal | 现有社区内部读权限及依赖                                                                           | Grant、实时资格、实际社区和资源范围                                   |
| ticket.update 等写入 | 对应业务动作和依赖                                                                                 | Grant、实时资格、事务内锁定后复核                                     |
| identity.read        | 认证本人，无社区授权项                                                                             | 本人和当前凭据范围                                                    |

管理员面板按目录展示可分配动作。B0 盘点角色模板、种子及存量管理员授权。B5 移除旧 mcp.content.read，不自动分配拆出的权限，管理员由有权者逐项重新授予。无关权限保持不变。验证普通成员、仅文章管理、显式读取、Lord、Root、撤权和社区转私有，覆盖候选、签发、执行三段。

## 实施批次

按 B0 → B1 → B2 → B3a → B4 → B5 → B6 → B7 进行。B0 可直接开始。B1 至 B4 保持现有渠道范围。B3b 是独立的破坏性类型迁移，在 B4 生成链就绪后独立验收，不阻塞授权重构。B5 和 B6 各自以完整的提供方、生成物、消费者和权限变更为切换单位。每批把基线提交、命令、场景、结果及未通过项追加到实施时新建的 `docs/migrations/evidence/public-contract-v2.1-validation.md`，保留 V2 验收记录。

### B0　冻结事实，只出报告

- 用现有 contracts:report 和 V2 审查快照核对 43 Query、16 Mutation。逐根记录开放标记、Passport 声明、实际中间件顺序、社区和 thread 来源、可达敏感字段、现有与目标动作、依赖、限制承接点和测试位置。逐一核对 113 个动作的用途与签发消费者，标注保留、拆分、移除及理由。未开放的管理权限不能因可生成而自动进入目录。
- 用同一夹具复测上面三个请求。分别记录字段阶段 Scope 加载次数、权限求值次数、SQL、耗时和事务内复核。记录浏览器匿名、本人、缺 Grant、API 混合根的对照结果。
- 退出条件为 59 个根无遗漏，54 个带 limits 的根逐参数有去向，113 个动作均有结论。发现基线漂移先记录差异，禁止自动更新审查快照。

### B1　先消除可复现的重复授权

- 先给 analysisTrendsOverview 加 API 与 MCP 的 HTTP 回归，再覆盖表中三个 MCP 请求。修改 Schema、PublicAdmission、AuthorizeApiField、CredentialFieldAudit 和现有 Passport。已具有完整 Passport 链的根移交裁决，未迁移根继续受原守卫保护。禁止通过动作名白名单挑选试点。
- 补上未开放根、无准入结果、跨社区别名和同请求一成一败的测试。逐字段核对审计，拒绝路径断言 Resolver 未运行。
- 退出条件为成功试点每字段准入一次 Scope、一次 Passport 裁决，两个权限表各一次读取。SQL 总量与耗时单列，对不可比夹具说明原因。事务内复核不得算作重复删除。

### B2　补齐所有根的授权依据

- 分三组迁移。已有 Passport 的根直接复用。公开资源和仅在 Gate 内判断的根补齐既有 Passport 对凭据的处理及 FrontDesk 路径解析。sessionState、authorizedCommunities 复用可信身份，只返回本人和当前凭据范围。不得给普通访客增加登录要求。
- 让业务 Schema 导出与运行时读取同一份声明。缺动作、定位冲突、一个根有多个无法消歧的动作均使导出失败。逐根移除 public_access，删除 AuthorizeApiField 及注入点。逐个检查 Resolver 中按 API、MCP 或凭据切换的分支，把身份、授权、资源可见性分别归回表中模块。
- 退出条件为每个社区根均有允许和拒绝用例，本人根有越权反例。用同一份含未发布修改的工单验证公开、内部、浏览器预览、片段与别名。16 个写根均不得选取 Ticket.plainText。覆盖 plainText @skip(if: true)、具名片段 @include(if: false) 和变量控制，均须拒绝且零副作用。moveTicket 非法选集首次无 Receipt、版本不变，合法后同号非法重放仍拒绝。

### B3a　共享输入校验与 SDK 适配

| V2 例子                                | 承接位置                                                                                           | 删旧限制前的断言                                                                     |
| -------------------------------------- | -------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| commandId、postId                      | 保持 ID 类型，复用共享 UUID 校验，B3b 再换 Scalar                                                  | 字面量和变量都测，错误值不执行命令，社区内编号保持原语义                             |
| title 200、digest 2000                 | 先核对业务 Changeset，统一长度单位及空值规则。GraphQL 透传字段错误，需要提前拒绝时复用同一校验函数 | 以上为旧值。逐个测试边界前、等于、超出和中文字符，浏览器、API、MCP、直接业务调用一致 |
| 分页、嵌套列表、树、封面、Markdown     | 现有分页、复杂度和输出预算                                                                         | 负数、默认值、超限、别名累积成本、20,000 字符截断标记均有断言                        |
| addTicketUpdate 的 INTERNAL 和版本限制 | 共享命令校验及 Passport 授权                                                                       | 禁止修改生命周期版本，直接调用也不能绕过                                             |

- 按 B0 清单逐项替换 public_limits。保留 GraphQL 类型、默认值和错误路径，禁止增加校验 DSL。同步检查浏览器变量声明、生成客户端及自定义 Scalar 的序列化。
- 在 `backend/mcp/src/{public-contract,server,tools}.ts` 核查 registerTool、handler 和 client。保留 Zod 作为 MCP SDK 的输入适配，从 SDL 推导。SDK 已解析的同一输入不重复 safeParse，独立直调入口仍需校验。测试工具发现、默认选集、合并片段、非法指令零传输和字段错误定位。
- 退出条件为 54 个根的每条原限制都有承接测试，按 B0 逐项证明已有凭据可接受的参数和有效能力未扩大。等价替换后删除对应 public_limits。可能放宽限制或无法证明等价的条目保留原约束并列入 B5，在失效和切换完成时一并替换清零。SDK 与直接调用都不能绕过服务端规则。

### B3b　独立迁移 UUID Scalar

逐参数确认实际 UUID 语义，排除社区内编号和不透明 ID。复用或定义共享 UUID Scalar。把 [浏览器建单源文档](../../backend/api/priv/create_ticket_from_post.graphql) 和所有调用文档的变量从 ID! 同步改到对应新类型，运行 mix graphql.export_ticket_operation、浏览器 GraphQL Codegen、合同和 SDK 生成。不得手改 ticket-operation.generated.ts。对照验证旧 ID! 即使传合法值也应被类型校验拒绝，新变量和字面量均能工作。记录由业务错误变为 GraphQL 类型或输入解析错误的阶段、路径及错误码变化，其他参数和默认值不变。B3b 同样禁止提前扩大有效能力，涉及扩权时执行下文完整失效流程。提供方与全部消费者同步交付，无法同步时保留 B3a 结果，不加兼容分支。

### B4　统一声明和生成，保持开放范围

- 根标记切为 `meta(:open, true)`，删除旧开放标记。此批保留现有渠道准入，API 仍只有原 reporting 入口。准备目标动作目录和消费方差异，涉及授予范围变化的改动随 B5 生效，不双注册。
- 根 package.json 的 contracts:generate 和 contracts:check 分别先跑 generate:gate 和 generate:gate:check，再导出 SDL、操作元数据、浏览器工单文档和工具目录。接入 mix graphql.export_ticket_operation 及其 --check。审查快照单独批准。CI backend-tests.yml 从干净输入只读检查，不得先生成。
- 退出条件为旧凭据有效范围不变，二次生成无差异，分别篡改各生成物均能被只读检查发现。

### B5　权限迁移、前端与 API Query

- 按 B0 定稿同步切换管理员权限、动作目录、生成物和消费者。移除普通 public_profile、reporting/delegated 筛选。API 开放正式查询，B6 前仍整体拒绝 API 写入和写权限签发。MCP 维持已有写策略。实验隔离、只读、独立预算。CLI、SDK 按实际凭据模式处理。
- 签发、编辑、授权候选、tools/list 和执行共用生成目录及 Passport 依赖。按用户实时权限、凭据和接入限制过滤。
- 全面检查 `frontend/core/unit/DsbThread/ThirdPart/Credentials` 的 CredentialForm、GrantAdder、GrantEditor、GrantCommunity、McpDrawer、index 和 API 详情，以及 Admin/PermissionChecklist。创建、添加、编辑、锁定项、详情共用已有权限展示和中英文文案。删除 analysis.web.read 分支，核对 logger.read、logger.user.read 等特例，把真实业务依赖归回目录，保留依赖锁定行为。禁止组件内维护权限名单。
- 更新凭据单测、`workspace-api-tokens/lifecycle.spec.ts`、`workspace/monitor.live.spec.ts` 和产品、架构、MCP 使用文档。删除“API 只能看分析”的旧断言。相同用户、社区和查询条件下读取候选及文案一致，分别勾选不同动作，签发、编辑和撤销一张不改变另一张。

#### B5 与 B6 每次切换都执行

1. 按凭据、社区、模式和授权类型对比切换前后可调用操作、参数、可选字段、数据范围、依赖及副作用。覆盖同名扩权如 analysis.web.read、旧动作拆分及未来恢复用户权限后可能激活的旧 Grant。无法证明等价的列入失效清单，记录数量和原因，不记录密钥。
2. 先暂停受影响的调用、签发、编辑和 OAuth 刷新，排空在途请求，复算增量。复用已有撤销和缓存清理，使受影响凭据、会话及刷新链失效。验证旧令牌、刷新和缓存命中均不能恢复权限。未完成则维持关闭。
3. 在流量关闭期间同步更新管理员授权、提供方、消费者和生成物，确认所有实例退出旧版本，禁止新旧版本混合承接请求。验证旧授权不可用、无关授权未变，再恢复签发、重新授权并小范围验收，最后恢复流量。失败按文末回滚，失效授权不复活。

隔离演练和授权后的切换使用同一个任务。在完整仓库的 backend/api 下执行 `mix public_contract.cutover B5`，把 JSON 保存到受控目录。任务在运行时读取仓库内 V2 和 V2.1 两份审查快照，须使用与目标版本一致的完整仓库。核对目标数据库、凭据编号、模式、类型、每个社区的动作及管理员权限。B5 处理全部未撤销 API 凭据，包括零 Grant，因为本人查询新增可达。MCP 处理旧内容动作及可激活新读动作的凭据。B6 使用 `mix public_contract.cutover B6`，核对已有写动作的 API 凭据。两批均按存量授权判断，包含当前用户失权的情况。

关闭入口与签发并确认在途调用结束后，使用 `mix public_contract.cutover B5 --apply 清单文件` 或对应 B6 命令。事务内重新比对清单并通过 Accounts 撤销，记录管理审计。B5 删除管理员旧键并递增 revision。清单变化或复查仍有待处理项时回滚。复查相同批次返回零后，等待委托失效，验证旧 OAuth 刷新拒绝、未受影响授权可用，再按业务动作重新授权。禁止恢复旧授权。清单只在受控目录保存，禁止归档密钥。

整版切换时，最终代码同时包含 API 查询和写入。必须在同一次停流窗口内依次完成 B5、B6 的清单生成、审查、执行和零项复查，期间保持签发关闭。两批通过后才恢复签发和流量。恢复签发后禁止重新生成 B5 清单并执行，否则会撤销新签发的 API 凭据。

B5 退出条件为普通业务 public_limits 清零、43 个 Query 按资格可达，API 写入仍为零，混合根 HTTP、两种凭据独立撤销、旧权限失效和中英文 UI 均通过。

### B6　单独开放 API Mutation

- 接通 API Mutation 的参数、字段准入、命令和 `extensions.command`。本期按以下默认方案验收。API 查询支持多根，MCP 保持单根。写请求只接受一个有效根响应键，以匹配单份命令状态。静态准入先检查所有分支，包括条件跳过的写根。再计算有效响应键，两个实际执行的写别名须在首个副作用前整体拒绝。MCP 工具继续在传输前拒绝条件指令。API 写按自身授权执行，手动 MCP 写仍需客户端与服务端双开关，OAuth 只读。
- 复用 B5 切换顺序，再开放 API 写授权和 16 个写根。请求中无有效写根或有多个响应键均在执行前拒绝。覆盖重复同键片段、两个别名、指令、断连、冲突、并发重试、撤权、事务复核、审计及提交后非空失败。验证开关与 OAuth 负例。
- 退出条件为每个写根均有 API 和 MCP 允许及拒绝证据，同一命令最多产生一次副作用，全部正式能力按同等条件展示和授权。

### B7　端到端验收与交付

与 B0 对照每个普通操作的维护成本。额外开放声明一行，权限和参数规则各一个人工来源，同字段相同授权事实一次加载，手写工具、手写 Zod、渠道权限名单、Resolver 渠道判断、新独立权限框架均为零。列出新增模块及其无法由现有模块承担的理由。未达到目标时回到对应批次修正。

| 场景                                                                               | 预期                                                                                                                        |
| ---------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| 两张凭据同社区，一张只有 post.read，一张只有 comment.read                          | 各自能读已授权对象，交叉请求、跨社区和零 Grant 拒绝。换凭据模式拒绝                                                         |
| 同一用户授权同一动作                                                               | API 与 MCP 的业务数据、字段可见性和拒绝语义一致。浏览器匿名及管理员行为保持基线                                             |
| API 多根、别名、片段、缺准入结果                                                   | 合法查询返回，拒绝项有独立路径和审计。多写命令拒绝时零副作用                                                                |
| API 与手动 MCP 分别建单、更新                                                      | 同号改选集只写一次，异参冲突，断连可重试，部分错误和非空失败能区分已提交状态，撤权后拒绝                                    |
| OAuth、实验、手动 MCP 任一开关关闭                                                 | 对应只读限制生效。实验不进入正式目录，API 不依赖 MCP 开关                                                                   |
| 临时接入公开查询、内部查询、嵌套社区定位查询、已有 Command 与 Receipt 的写入各一项 | 在完整业务声明上只加 open，生成后 API、工具发现、默认和自选字段可用。无需手写 Zod、注册工具或改前端权限表。移除夹具后无残留 |

从工作树根执行。第一组用于 B0 和后端各批定向复验。数据库使用本树独立测试库，先核对连接目标。后端改动完成后按项目流程在干净隔离库执行一次全量。

```sh
pnpm contracts:report docs/migrations/evidence/public-contract-v2-reviewed.json
(
  cd backend/api &&
  GRAPHQL_CONTRACT_SQL_EVIDENCE=1 mix test \
    test/groupher_server_web/credentials_test.exs \
    test/groupher_server_web/api_observation_test.exs \
    test/groupher_server_web/credential_actions_test.exs \
    test/groupher_server_web/middleware/passport_test.exs \
    test/groupher_server_web/schema/public_contract_test.exs \
    test/groupher_server_web/schema/passport_action_contract_test.exs
)
```

提供方变更后本地执行 `pnpm contracts:generate`，用第一组报告审阅差异。批准快照后对比两次生成结果。当前检查以 [V2.1 快照](evidence/public-contract-v2.1-reviewed.json)为准。只读验收从待交付文件直接开始。

```sh
pnpm contracts:check
pnpm check:graphql-complexity
pnpm --filter @groupher/mcp-server test
pnpm --filter @groupher/mcp-server build
pnpm --filter @groupher/mcp-server test:oauth
pnpm --filter @groupher/mcp-server test:codex
pnpm test:core
pnpm --filter @groupher/frontend-workspace type-check
(cd backend/api && mix test --exclude skip_ci --max-cases 8 --no-color)
pnpm docs:check
git diff --check
```

按[场景验收指南](../infra/tooling/acceptance/scenarios.md)通过本树 Dev Hub 在 /home/xx 跑真实浏览器凭据生命周期与监控场景。记录环境、耗时、SQL、通过、跳过和未跑项。无法运行的场景标记阻塞，不能引用 P9 代替本轮结果。

交付时附 B0 对照表、逐批证据、生成差异审查和重授权清单。若出现越权、重复写或审计丢失，停止开放受影响入口，整组撤回提供方与消费者变更。已失效凭据保持失效，禁止恢复旧授权作为回滚手段。
