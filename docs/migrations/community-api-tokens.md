# 社区 API token 与 GraphQL 开放方案

状态：初版五批及后续三批重构已实现，本地验收覆盖范围见下表。实施前基线为 `5eee1b0bc`。社区 Lord 将能在 Dash 为自己的社区集成签发多枚可独立撤销的 token，选择 Passport 能力，供脚本通过现有 GraphQL 字段读取数据。[Passport grant item ↔ GraphQL 字段清单](community-api-tokens-inventory.md)

当前分支只对外开放 `analysisTrendsOverview`，凭据存放在 `account.api_tokens`，请求使用 `Auth.Actor`。前五批记录初版实现及其验收口径。以 PR #627 的初版实现为重构基线，改动与验证记录见文末的[三批重构计划](#后续三批重构)。内部工单字段准入和对外范围见第三批权限行为表。

## 初版合同与首批范围

浏览器使用用户当前的 Passport。API token 绑定一个用户和一个社区，使用时取用户当前权限与 token 所选能力的交集，并继续执行资源范围和 Lifecycle 检查。用户的浏览器权限独立于 token 的创建、轮换和撤销。token 属于 Alice 时，业务操作的用户仍是 Alice，审计还应能识别具体 token。

```text
/graphql      -> 浏览器会话或匿名访客  --+
                                       +-> GroupherServerWeb.Schema -> resolver
/api/graphql  -> 已验证用户和社区 token --+       |
                                                +-> API 凭据只可调用声明 api.action 的字段
```

首版选两个只读字段验证不同授权路径：

| 字段                     | 可勾选的能力           | 授权位置                                                                    |
| ------------------------ | ---------------------- | --------------------------------------------------------------------------- |
| `analysisTrendsOverview` | `analysis.web.read`    | 字段已有 Passport middleware。resolver 消费已解析的社区和查询参数。         |
| `ticketPageInternal`     | `ticket.read_internal` | Ticket Gate 向 Passport 取 SQL 权限条件。分页列表和总数共享同一条受限查询。 |

同一 action 可对应多个字段，逐字段决定是否标记 `api`。首版开放 `analysisTrendsOverview` 和 `ticketPageInternal`。共用 `analysis.web.read` 的分析查询中，仅前者对 API 开放。首版由当前社区 Lord 通过已验证的浏览器会话 cookie 管理 token。通过 Authorization 传入的会话 JWT 只用于既有用户操作，不能签发或管理凭据。每次 HTTP 请求最多执行一个 GraphQL operation。文档若有多个命名操作，调用方用 `operationName` 选择其一。入口拒绝批量 HTTP 载荷。生产 Edge 按所呈现的 token 摘要执行每节点近似限流，阈值为每 60 秒 60 次，每次执行的复杂度上限为 3000。[分析字段](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex#L430) · [Ticket 字段](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex#L888)

## 初版链路命名

资源统一叫 `ApiToken`，Dash 标签显示 **API Tokens**。社区归属通过路由参数 `$community`、操作参数 `community`、数据列 `community_id` 和 Passport scope `{:community, community_id}` 表达。下表中“本次新增”是实施命名，现有字段和 grant key 按原名使用。GraphQL operation 用 PascalCase，根字段用 lowerCamelCase，Absinthe、Elixir 函数和数据库列用 snake_case。[仓库命名规则](../rules/naming.md)

### Dash 签发与管理

| 用途               | GraphQL operation（本次新增） | 根字段（本次新增）     | Phoenix CMS facade（本次新增） |
| ------------------ | ----------------------------- | ---------------------- | ------------------------------ |
| 读取当前可授予项   | `ApiTokenGrantOptions`        | `apiTokenGrantOptions` | `CMS.api_token_grant_options`  |
| 分页列出 token     | `PagedApiTokens`              | `pagedApiTokens`       | `CMS.page_api_tokens`          |
| 创建并返回一次明文 | `CreateApiToken`              | `createApiToken`       | `CMS.create_api_token`         |
| 撤销指定 token     | `RevokeApiToken`              | `revokeApiToken`       | `CMS.revoke_api_token`         |

- **Dash（本次新增）**：`/$community/third-part/api-tokens`，路由组件 `ApiTokensPage`。列表按分页设计，查询变量含 `community` 和 `pagi`。前端 operation 导出与根字段同名；缓存键用 `Q.apiToken.list(community, accountScope, page)` 和 `Q.apiToken.grantOptions(community, accountScope)`。写操作使用 `apiTokenMutationKeys.create` 和 `.revoke`。创建表单从 `apiTokenGrantOptions` 获取可选项，将选中的能力作为 `permissions` 提交。
- **持久化（本次新增）**：`CMS.Model.ApiToken` 对应表 `cms.api_tokens`。`user_id` 表示 token 代表的用户，`community_id` 表示授权社区，`permissions` 存 Passport action 到布尔值的映射，例如 `%{"ticket.read_internal" => true}`。名称、展示前缀、摘要、到期和撤销时间分别用 `name`、`prefix`、`token_digest`、`expires_at`、`revoked_at`。
- **返回类型（本次新增）**：`ApiToken` 表示可列出的元数据；创建结果 `CreateApiTokenPayload` 的 `apiToken` 返回这份元数据，`token` 返回一次性明文。凭据验证后的审计引用用 `api_token_id`。

### 请求入口、resolver 与授权

| 位置               | 命名与职责                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| ------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 共享路由与 Phoenix | 本次新增 `BROWSER_GRAPHQL_ROUTE = '/graphql'`，走 `:api` pipeline；现有 `API_ROUTE.GRAPHQL = '/api/graphql'` 切换给 token 客户端，走本次新增的 `:api_graphql` pipeline。自家调用方随切换显式改用浏览器路由常量。                                                                                                                                                                                                                                                                   |
| Schema 与开放标记  | 沿用 `GroupherServerWeb.Schema`；本次新增字段元数据，例如 `meta(:api, action: "ticket.read_internal")`。`api` 表示该根字段接受 API 入口；授权能力继续用 Passport action key。                                                                                                                                                                                                                                                                                                      |
| Absinthe context   | 本次新增 `context.actor`，类型 `GroupherServer.CMS.Passport.Actor`，在 CMS 内简称 `Passport.Actor`。浏览器登录用户对应 `%Passport.Actor{user: user, api_token: nil}`；API 调用对应 `%Passport.Actor{user: user, api_token: verified_token}`。`api_token` 只带已验证的 ID、归属和权限约束。现有 `context.cur_user` 是用户对象，`context.request_actor` 是访问者分类，`context.delegated_actor` 已用于服务委托。[现有 context](../../backend/api/lib/groupher_server_web/context.ex) |
| Resolver 到 Gate   | 入参统一叫 `actor`。沿用 `CMS.page_internal_tickets/4`、`Gate.scope/4` 和 `TicketContext.internal(community)`。分别用 `actor` 表达本次调用权限、用 Ticket context 表达资源范围。                                                                                                                                                                                                                                                                                                   |
| Passport 与 SQL    | `ticket.read_internal`、`analysis.web.read` 都是已有 action。拟由 `Passport.action_predicate(actor, scope, action)` 承接带 actor 的查询判权，复用现有 `Passport.Store.action_predicate` 生成用户权限 SQL。直接判权由 `M.Passport → CMS.passport_allowed? → Passport.allowed?(actor, scope, action, thread)` 承接。两条入口先执行相同的 token 上限校验，再用 actor.user 进入现有 Store。                                                                                            |

以工单列表为例，目标链上的名字依次为：

```text
/api/graphql  -> :api_graphql -> context.actor
  -> ticketPageInternal -> Resolvers.CMS.Tickets.page_internal/3
  -> CMS.page_internal_tickets/4 -> Gate.scope/4
  -> Passport.action_predicate(actor, {:community, community_id}, "ticket.read_internal")
```

同一平台路径上显式带 `widgetId` 的请求先进入 Widget 公开读取分支。网关拒绝混合凭据，Phoenix 校验安装和 Origin，执行已登记的匿名只读操作。社区 token 的 `api.action` 检查适用于无 widgetId 的 token 请求。[Widget 入口与验收](../widget/README.md)

## 未来接入 MCP 的边界

当前五批只交付 GraphQL API token。实施时将凭据验证留在入口，将凭据对用户权限的限制留在 Passport。resolver 与 CMS facade 传递完整 actor，Gate 根据实际资源确定 action 和社区范围。领域查询和 Command 无需读取 `actor.api_token` 来选择执行路径。这样将来增加一种用户授权凭据时，改动可以集中在入口与 Passport 内。

| 后续接入方式      | 届时增加                                                                                                | 可直接复用的能力                                                                                                                                                                                      |
| ----------------- | ------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 本地 MCP（stdio） | 本地程序把用户选择的工具及参数转换为 GraphQL 请求，从本地配置取得 Dash 签发的 `ApiToken`。              | 已开放的 `/api/graphql` 字段、社区限制和 Passport grants。后端按普通 API 客户端处理。                                                                                                                 |
| 托管 MCP（HTTP）  | MCP 入口、OAuth 授权和工具声明。入口验证面向该服务签发的凭据，将用户、授权社区与获授能力交给 Passport。 | 工具显式关联现有 action，并调用已有授权的领域用例。例如内部工单沿用 `CMS.page_internal_tickets/4` 和 Ticket Gate；若检查目前只在 GraphQL middleware，MCP 入口也须调用同一 Passport 判定后再执行业务。 |

字段的 `api` 元数据声明 GraphQL 对外开放范围及所需 action。未来 MCP 发布哪些工具由工具声明决定；两种入口共用 Passport action key。OAuth、MCP 路由、本地程序包及工具协议留到对应产品批次实施。[仓库的 MCP 与 OAuth 设计](../auth/oauth.md)

## 第一批 · Passport 授权上下文与字段契约

**改动范围**

- Phoenix 在验证凭据后构造受信任的 actor。浏览器 actor 携带真实用户；API actor 同时携带用户和已验证 token 的 ID、所属社区及 grant map。GraphQL 参数和客户端标头不能指定 actor。从已验证 token 绑定的唯一用户同时设置 `context.cur_user` 和 `context.actor.user`，只在后者所属 actor 上携带 token 上限。前者满足现有登录 middleware；后续授权一律传完整 actor。cookie 不能覆盖主体。
- 在凭据验证和服务委托绑定完成后，按下表构造授权用的 `context.actor`。服务认证与委托验证失败时保留原错误路径，不能降级为已认证用户。服务专用入口继续校验服务身份、audience 和 scopes。[Context 的委托绑定](../../backend/api/lib/groupher_server_web/context.ex#L166) · [Passport middleware](../../backend/api/lib/groupher_server_web/middleware/passport.ex)

| 已验证的请求身份                 | 传给 Passport 的 actor                                              | 其他身份信息                                                        |
| -------------------------------- | ------------------------------------------------------------------- | ------------------------------------------------------------------- |
| 浏览器用户                       | `%Passport.Actor{user: cur_user, api_token: nil}`                   | 原有会话约束继续生效                                                |
| 社区 API token                   | `%Passport.Actor{user: token_user, api_token: verified_token}`      | cur_user 同样取 token_user                                          |
| 服务代表用户（含走该路径的 SSR） | `%Passport.Actor{user: delegated_actor.user_actor, api_token: nil}` | 保留 delegated_actor 和 service_actor，用户权限仅取已验证的委托用户 |
| 纯服务，无委托用户               | `nil`                                                               | 保留 service_actor，供服务专用操作判权                              |
| 匿名                             | `nil`                                                               | 保留匿名读取和访客分类行为；cur_user 键维持缺失                     |

- Passport 同时支持直接布尔判定和 SQL 权限条件。对 API actor 先检查 token 的社区、action 和依赖，再按该用户的当前权限判定，包括 Root/Lord 路径。复用现有 Catalog、Store 和 typed scope。使用已加载的 Community scope 时核对用户和社区，仍执行 token 上限。Gate 继续使用现有资源 context。
- 在共享 Schema 确立 `meta(:api, action: "...")` 合同。统计字段元数据和 M.Passport 使用同一 Catalog action；工单字段元数据与 Ticket Gate 的 action 一致。Schema 读取编译后字段的 `api.action` 供入口和 Dash 使用；实际授权继续在 Passport/Gate 检查真实资源。Dash 可选 grants 由已开放字段归集、按 action 去重。首批只接 Community 且可授予的 action。[Catalog](../../backend/api/lib/groupher_server/cms/passport/catalog.ex) · [SQL 条件](../../backend/api/lib/groupher_server/cms/passport/store.ex#L278) · [已有 scope 的传递方式](../architecture/passport-request-scope.md)

**验收条件**

- 通过内部入口构造已验证的服务委托，调用一个现有、未开放给 API 的 `M.Passport` 字段。被委托用户有权时成功、换成无权用户时拒绝，检查服务身份仍可供后续服务校验使用。这项回归覆盖共享 middleware 的行为。
- 纯服务请求与匿名请求均断言授权 actor 为 nil、用户 Passport 字段被拒绝；另验纯服务凭据仍能调用获准的服务专用操作，匿名仍能解析原有公开字段。
- 同一用户、社区和 action，浏览器沿用现有结果；API 仅在用户和 token 都有权时获准。缺 token grant、用户失权、社区不匹配各自拒绝。Lord 签发的窄权限 token 也受限。
- 用 Passport 单测覆盖已加载 scope：加载器取 actor.user 构造用户事实，allowed? 接收完整 actor，先核对 actor ID、社区及 token grants，再执行 Store 中的 Root/Lord 判断。直接判定和 SQL 路径分别验收；错误用户或社区的 scope 无法扩大权限。静态依赖在签发验证，线程依赖按实际资源验证。
- 第一批用两个实际包含开放声明的测试 fixture（middleware 与 Gate 各一个）和一个未标记字段证明解析正确；第三批对两个生产字段断言确切 action，空集合也应使测试失败。契约测试证明每个开放字段都能确定可授予的 Community action，同一 action 下未标记字段不随之开放。[现有 Catalog 测试](../../backend/api/test/groupher_server/cms/passport/catalog_test.exs) · [已加载 scope 测试](../../backend/api/test/groupher_server/cms/passport/loaded_scope_test.exs)

## 第二批 · 后端 token 签发、列表与撤销

**前置**：第一批提供可选 grant 和授权判定。**改动范围**涵盖 Phoenix 持久化、凭据验证及自家管理字段。保存用户、社区、名称、前缀、密钥摘要、grant map、到期及撤销时间。后端生成 256 位随机密钥，以 SHA-256 摘要作索引查找，验证采用常数时间比较。prefix 仅用于列表识别。明文只随创建响应返回一次。管理接口提供可选能力、列表、创建和撤销；每项均核对管理会话及目标社区。服务端重验提交的 grants、签发人可授予范围及依赖。轮换采用先创建新凭据、切换集成、再撤销旧凭据的流程。

**验收条件**

| 管理会话与目标                                   | 管理用例的期望结果                                                                                |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------- |
| 当前目标社区 Lord，本人签发                      | 可读候选项、创建；服务端从会话取 user_id。只能勾选已开放、可授予且本人当前拥有的 Community 能力。 |
| 当前 Lord 查看或撤销前任 Lord 的 token           | 可列出和撤销本社区全部 token；列表显示签发人。                                                    |
| 普通成员、普通管理员、仅在其他社区任 Lord        | 管理用例返回现有权限拒绝；社区与 token ID 必须同时匹配。                                          |
| 无管理会话，或持 API token 调管理 mutation       | 分别按现有未登录、API 字段未开放处理；不得执行 mutation。                                         |
| 有权限管理但提交未知 action、错误 scope 或缺依赖 | 返回相应 Catalog 校验错误，不创建 token。                                                         |

Lord 检查集中在管理用例，四个管理字段共用。首版沿用现有 Catalog 中的 101 个 action。

- 创建和撤销的管理审计记录操作、社区、操作者、原签发人、目标 token ID 及结果。Lord 交接后撤销前任签发的凭据时，分别断言操作者与签发人。已验证身份的失败操作也记录结果；目标尚未创建或无法可信解析时目标 ID 留空。验证审计不含密钥、摘要或完整创建响应。
- Lord 能为所属社区签发和列出 token，创建返回的密钥可验证；列表、持久化记录和日志均无法取回明文。
- 非授权用户、跨社区操作、未开放 grant、Global/Article grant、缺失依赖分别被拒绝。API token 自身不能管理凭据。
- 到期或撤销后下一次请求验证失败。两枚 token 可独立轮换和撤销，用户 Passport、浏览器会话及另一枚 token 保持有效。

## 第三批 · 接入真实 resolver 与下游 Gate

**前置**：第一批授权合同及第二批可验证凭据。本批可直接在后端做集成验收。**改动范围**限于首批两个字段及其调用路径。

- **分析**：给 Dash 正在使用的 `analysisTrendsOverview` 加 `meta(:api, action: "analysis.web.read")`，在已有 `M.Passport` 中使用本次请求的 actor，核对目标社区并复用 `analysis.web.read`。统计 resolver 继续接收已解析的社区。[分析 resolver](../../backend/api/lib/groupher_server_web/resolvers/cms/analysis.ex#L36)
- **内部工单**：给 `ticketPageInternal` 加标记并关联 `ticket.read_internal`。resolver 从 context 取 actor，CMS facade 原位透传，Tickets 入口接收授权 actor。下游保持 `Gate.scope(TicketState, actor, :list, TicketContext.internal(community))`；到 Passport 才解出用户 ID 和委托约束。保留现有直接用户调用的授权语义。[Resolver](../../backend/api/lib/groupher_server_web/resolvers/cms/tickets.ex#L37) · [Tickets 入口](../../backend/api/lib/groupher_server/cms/tickets.ex#L24) · [Ticket Gate](../../backend/api/lib/groupher_server/cms/gate/scope/ticket.ex#L72) · [查询与分页](../../backend/api/lib/groupher_server/cms/tickets/query.ex#L199)

**验收条件**

- Lord 签发且缺少统计 grant 的 token 调用真实 analysisTrendsOverview 必须被拒绝。A、B 两社区均有数据，用户在两处都有权。绑定 A 且只有统计 grant 的 token 能查 A 的统计，不能查 B 或内部工单。
- 绑定 A 且有工单 grant 的 token 能查 A 的工单。撤掉用户自身的有效读取权后，列表、总数及嵌套返回均不泄露工单数据。
- 通过现有 Ticket 测试入口直接调用 CMS facade，传入与 GraphQL 路径等价的受限 actor，对比两条路径的社区范围、条目及总数。此项验证授权可跨入口复用，只用当前的用户和 API token。
- 以浏览器身份跑相同字段，原有业务结果保持一致。核查这两个字段的嵌套 resolver 和私有字段可见范围。[工单 GraphQL 测试](../../backend/api/test/groupher_server_web/query/cms/tickets_test.exs)

## 第四批 · 切换 GraphQL 入口

**前置**：第三批在后端通过。当前浏览器已占用 `/api/graphql`；切换要跨共享路由合同、浏览器 client、Edge Router 与 Phoenix pipeline 协调发布。[共享路由](../../packages/route-contract/src/index.ts) · [Edge 转发测试](../../infra/edge-router/src/index.test.ts) · [Phoenix 路由](../../backend/api/lib/groupher_server_web/router.ex)

**改动范围与切换顺序**

下表给出切换后的目标。正式公布的第三方地址为 `https://groupher.com/api/graphql`。

| 对外入口                     | Phoenix 目标                    | Edge 与 Dev Gateway 的请求策略                                             | CSRF                 |
| ---------------------------- | ------------------------------- | -------------------------------------------------------------------------- | -------------------- |
| 产品同源 `/graphql`          | `/graphql` → `:api`             | 保留 Groupher 登录 cookie，清除客户端 Authorization                        | 沿用浏览器 POST 校验 |
| 平台根域 `/api/graphql`      | `/api/graphql` → `:api_graphql` | 转发 Authorization，清除 cookie；Phoenix 专用 verifier 只接受社区 ApiToken | 按 Bearer 鉴权       |
| 内部服务现有上游 `/graphiql` | 原内部认证路径                  | 逐一核对服务身份与 SSR 调用方，社区 ApiToken 只在专用 pipeline 验证        | 依原调用协议         |

1. 准备浏览器 `/graphql`，保留 cookie、匿名请求和 CSRF 行为。先迁移各产品实际使用的浏览器调用、代理和对应测试，拆分 route-contract 的 isGraphqlRoute 判定，更新 Community、Dash、Apply 的 app-local server route 与共享 proxy；Edge 和 dev-gateway 同步实现两种 header policy。逐项核对 PHOENIX_GRAPHQL_ENDPOINT 和浏览器代理目标，独立验证内部服务仍用其服务身份。确认已发布浏览器客户端切换后再复用旧路径。[应用代理](../../frontend/core/lib/graphql/proxy.ts) · [本地网关](../../infra/dev-gateway/src/proxy.ts)
2. 将 `/api/graphql` 分配给 API token pipeline。先验 Bearer token，再设置可信 actor 并进入共享 Schema。在 Schema 组装阶段，用 `Schema.middleware/3` 仅对 `:query`、`:mutation` 的所有根字段（含未标记字段）前置一个运行时 middleware，保留传入的默认链、现有跟踪及错误格式化顺序。运行时 middleware 根据可信入口上下文分流：API 请求逐字段检查 `api.action`，未标记字段在 resolver 执行前拒绝；浏览器及内部调用继续走原链。[Schema 回调](../../backend/api/lib/groupher_server_web/schema.ex#L95)
3. Cloudflare Edge Router 在转发前调用 Rate Limiting binding。Phoenix 校验来源、凭据和复杂度（上限 3000）。配置 Absinthe.Plug 的 analyze_complexity 和 max_complexity，给分页字段设置最大页大小和随页大小增长的成本，用首批两个真实查询校准边界。日志记录请求 ID、用户、api_token_id、字段和结果。脚本的审计归因取已验证凭据；现有 request_actor 分类由独立统计合同维护。
4. 切换异常时在 Edge 对平台根域的精确 /api/graphql 路由启用临时拒绝规则，并通过 COMMUNITY_API_ENABLED=false 重启 Phoenix，关闭可直达的 API pipeline，保持已验证的浏览器路径；如需回退浏览器路由，Edge、Phoenix 与对应客户端协调恢复，避免同一路径同时承载两种凭据策略。切换和回退时分别经 Edge 和直连 Phoenix 发起请求，验证两条路径都执行对应入口的凭据策略。

**验收条件**

- 在实际 URL 验证浏览器登录、匿名读取和 CSRF；API 入口接受有效 Bearer token，单独使用 cookie、浏览器或服务 JWT、无效及撤销 token 均返回 HTTP 401。混合提供有效社区 token 和他人 cookie，以 token 用户为唯一主体。浏览器入口不能将社区 API token 提升为浏览器会话。
- 用浏览器会话调用有权访问的未标记字段，断言 resolver 正常解析并返回原结果；改用 API token 调同一字段，断言 resolver 未执行。
- 同一次请求含已开放与未开放字段，各字段独立授权，被拒字段产生带字段路径的 GraphQL error，且其 resolver 不执行；验证可空字段和 non-null 错误向上冒泡的响应。直达上游无法绕过入口约束。
- Worker 测试验证同一 token 生成相同摘要、不同 token 生成不同摘要。binding 拒绝时返回 HTTP 429 和 `Retry-After: 60`，且没有发起源站请求。
- 发布时回读生产 WAF 的 `http_ratelimit` 规则，按[规则集和规则 ID](../../infra/edge-router/README.md#第三方-graphql-限流)核对启用状态、精确路径 `/api/graphql`、按节点和来源 IP 计数、阈值 120 次 / 10 秒，以及超限后 `block` 10 秒。
- 回读同一规则的 `action_parameters.response.status_code`。字段缺省时记录“未设置，生效值 429”，显式设置时记录实际配置值（400–499）。将生效值与 SDK 接入说明约定的 429 对照，例如读到 403 即标记验收不通过。[Cloudflare Block 响应码](https://developers.cloudflare.com/waf/rate-limiting-rules/parameters/#with-response-code-for-block-action)
- 核实线上拦截响应时，用客户端响应的 Ray ID 或请求时间关联 Cloudflare Security Events 中该规则的命中记录。记录实际 HTTP 状态、Content-Type 和 `Retry-After`（可缺失），并核对实际状态码与规则生效值一致。2026-12-02 回读生产规则时，规则已启用，动作是 `block`，`action_parameters.response.status_code` 未设置，生效值为 429。真实规则命中的客户端响应样本仍待核实。
- 查询预算内可执行，超预算时在 resolution 前拒绝。生产 Phoenix 拒绝绕开 Edge 的调用。请求 ID 可追踪具体集成，日志不包含密钥。

## 第五批 · Dash 三方集成与端到端验收

**前置**：第二批管理接口与第四批实际 URL 就绪。**改动范围**覆盖 Dash 的 `/$community/third-part/api-tokens` 子路由、同级标签、列表、创建表单和撤销操作。沿用现有三方集成布局、取数方式及权限勾选组件。候选项取自后端，列表显示名称、签发人、前缀、能力、有效期及状态。创建成功时允许复制完整 token；刷新后仅展示前缀。[三方集成布局](../../frontend/dash/src/routes/$community/third-part/route.tsx) · [权限勾选组件](../../frontend/core/unit/DsbThread/Admin/PermissionChecklist.tsx)

**验收条件**

1. 从 Dash 的「三方集成 → API Tokens」为社区 A 创建“报表同步”，仅勾选 `analysis.web.read`，复制凭据后刷新页面核对显示状态。
2. 无 cookie 的脚本能读取 A 的统计；查 B 的统计、A 的内部工单均被拒绝。用户浏览器仍能按自己的 Passport 访问。
3. 单独用没有其他角色放行路径的授权 fixture 验证用户失权后旧 token 也失权；用 Lord fixture 验证 token 缺少 grant 时仍被拒绝。
4. 在 Dash 撤销凭据并刷新列表；脚本下一次请求失败，另一枚 token 和浏览器会话仍有效。

后续每开放一个字段，先更新[字段与权限清单](community-api-tokens-inventory.md)，确认目标社区、授权 action、下游 Gate 及嵌套可见性，再加入开放标记和允许／拒绝测试。已发布内容同步等缺少合适 grant 的能力，按实际用例扩展现有 Passport Catalog。

## 后续三批重构

以下是实施计划。三批独立验收：第一批记录并比对权限映射，第二批迁移同一批凭据，第三批调整工单的产品行为。扩展对外业务字段和接入 MCP 另行规划。2026-12-02 已在该分支登记的隔离测试库执行 `MIX_ENV=test mix test test/groupher_server_web/api_tokens_test.exs`，初版基线 10 项通过。第一批改写前后导出的 100 个带 Passport 的根字段，其根类型、字段、action、thread 逐项相同。本地验收记录如下。

| 批次         | 实测结果                                                                                                                                                                                                                                                                                                            |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 授权声明     | 改写前后比对 100 个字段。生成器校验、AST 拒绝用例及最终 Schema 清单均通过。第三批给内部工单加准入后，清单为 101 项。                                                                                                                                                                                                |
| 凭据与表迁移 | 隔离 PostgreSQL 完成 up → down → up。四条不同状态的记录在迁移和回退后逐字段一致，表在 `cms.api_tokens → account.api_tokens → cms.api_tokens → account.api_tokens` 之间迁移。首次升级和回退后的默认主键分别为 27 和 28，外键、索引和序列归属正确。后续迁移从凭据表移除计数和窗口两列，当前限流由 Edge binding 执行。 |
| 字段与 Dash  | Chromium 在此 worktree 的 HTTPS 域名完成签发、一次复制、统计查询、跨社区拒绝、工单拒绝、撤销及撤销后 HTTP 401。工单列表空态使用真实后端，有数据、无权限和网络错误三态使用受控 GraphQL 响应。管理列表翻页和 Lord 交接由 GraphQL 测试覆盖，尚无浏览器操作记录。                                                       |

**复现后端专项验收**。在功能 worktree 根目录运行下列命令。Dev Hub 为此 checkout 的测试库登记归属，Mix 在连接前校验登记及 PostgreSQL 标记。

```bash
pnpm devhub db create --target test
pnpm devhub db migrate --target test
(cd backend/api && MIX_ENV=test mix test test/groupher_server_web/api_tokens_test.exs)
```

后端专项覆盖签发、分页、Lord 交接、撤销、来源校验、审计和工单准入。运行 `pnpm --filter @groupher/edge-router test` 验证限流及转发。切换后本地后端专项 13 项、Edge 单测 15 项通过。生产配置 dry-run 生成 60 次 / 60 秒 binding；本地 workerd 加载构建产物，使用测试上游，实测触发 429 后另一枚 token 仍能转发。实际生产域名 smoke 放在发布后执行。若本次新建了专用临时测试库，验收结束后可用 `pnpm devhub db drop --target test` 回收。

### 重构一 · 统一 grant 引用并接入 CI

**改动范围**

- 实施前导出编译后的 Schema 清单，每行记录根类型、字段、Passport action 和 thread。包括宏展开的字段。初版 `84f44534a` 有 78 处手写字符串声明、35 个不同 grant，另有 6 处 thread 宏声明；实施时从当前分支重新生成清单。
- Schema 和 Gate 使用 `alias GroupherServer.CMS` 和 `alias CMS.GateAction, as: Action`。字段写成 `middleware(M.Passport, action: Action.ticket_create())`。thread 宏按已启用的 thread 和操作显式绑定生成的引用，覆盖 pin、sink、lock_comment 和对应的 undo。缺少映射时在构建 Schema 时报出 thread 和操作。[权限合同](../../packages/contracts/gate.contract.json) · [thread 宏](../../backend/api/lib/groupher_server_web/schema/helper/mutations.ex)
- `Gate.Const` 当前有两个不同的词汇表：`passport_action` 包含 13 个 grant 字符串，`gate_action` 包含 `:list`、`:read` 等领域操作。沿调用点核对 `Gate.Access.Policy.*` 如何为操作选择 grant，把其中的 `Const.passport_action(...)`、固定字符串和已有的生成函数引用统一到 `Action.xxx()`。迁完调用方再清理重复的 grant 词汇，领域操作继续由 Gate 定义。[Gate.Const](../../backend/api/lib/groupher_server/cms/gate/const.ex) · [Community policy](../../backend/api/lib/groupher_server/cms/gate/access/policy/community.ex) · [字段声明指南](../architecture/passport-request-scope.md#graphql-字段如何声明-action)

第一批迁移期间，`check:backend-context-v2` 曾报告 90 处生成常量跨 CMS 边界调用。现按合同只允许生成的权限常量引用。第一批须同时验证两类用例：Schema 能引用权限合同生成的 `Action.xxx()`，Web 层直接调用 CMS 内部业务模块仍会被拒绝。两项均通过后再验收本批。[现有边界检查](../../scripts/check-backend-context-v2.mjs)

**验收条件**

1. CI 分三层检查：合同生成物是否最新；Schema 的 `M.Passport` 参数、thread 宏和 Gate policy 授权引用点的 AST 是否使用生成引用；展开后的每个字段能否解析出 Catalog 中支持的 grant。分别用裸 key、动态拼接和缺少 thread 映射证明相应检查会失败。
2. 迁移前后的「字段、thread、grant」清单逐项相等。用只获读取权的用户验证能读、不能写，防止合法 key 用错字段。浏览器与 API 的跨社区、缺 grant、工单空页及列表总数按初版合同验收。
3. **权限行为：本批预期零差异。** 给内部工单增加字段准入及撤回其 API 开放标记均留到第三批。

### 重构二 · 迁移凭据表与 Actor

**职责边界**

| 所属模块 | 改动范围                                                                                                                                                                                                                                           |
| -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Accounts | 持有 `account.api_tokens`、Ecto 模型和数据访问，包括摘要查询、撤销及分页。                                                                                                                                                                         |
| Auth     | `Auth.verify_api_token(raw_token)` 验证 Bearer 凭据，通过 Accounts 读取有效记录；GraphQL 入口提交已验证的 token，`Schema.context/1` 统一构造 `%Auth.Actor{user: user, api_token: api_token}`。浏览器及已验证的服务委托按原合同构造用户 actor。     |
| CMS      | 管理用例验证浏览器会话、目标社区 Lord、所选 grant 和依赖，在现有成员锁和事务内委托 Accounts 持久化。CMS 记录 create/revoke 的操作者、原签发人、目标 token 与结果；API 入口负责请求审计。社区 Passport 和 Gate 继续判断当前用户权限及资源可见范围。 |

**请求审计与部署配置**

- 在 Endpoint 的请求日志之前保留一个 `Plug.RequestId`，移除解析请求体后的重复挂载。由这个 plug 选取有效入站 ID 或生成新 ID，并写入响应头和 Logger metadata。`ApiTokenContext` 在同一份 metadata 上追加 token、用户和社区，字段审计沿用其中的 request ID。调整生产日志输出，使请求日志与字段审计都能按该 ID 检索。[Endpoint](../../backend/api/lib/groupher_server_web/endpoint.ex) · [生产日志配置](../../backend/api/config/prod.exs)
- 生产阈值由 Edge 的 `API_TOKEN_RATE_LIMITER` binding 设置（60 次 / 60 秒）。Edge Worker 与 Phoenix 共用部署密钥 `API_TOKEN_ORIGIN_SECRET`，仅用于此路由的来源校验。[Edge 配置与发布](../../infra/edge-router/README.md#第三方-graphql-限流)

**数据库迁移与发布顺序**

1. 核对目标库的 Ecto migration 版本、`cms.api_tokens` 与目标 schema、行数、外键、摘要唯一索引、社区分页索引、ID 序列所有权及目标对象重名。保留初版建表迁移，新增可逆迁移；空库也依次执行两版迁移。发现与预期不符的状态先查清，避免覆盖已有表。
2. 在隔离库演练 `ALTER TABLE cms.api_tokens SET SCHEMA account`。该操作原地移动同一张表，关联索引、约束和列拥有的序列随表迁移，凭据行、ID 和摘要一并保留。核对迁移后旧表名已不存在，外键仍指向原社区和用户；记录原表的 ID 最大值和序列归属。升级后通过 `account.api_tokens` 插入一条省略 ID 的记录并保留返回的 ID；回退后在 `cms.api_tokens` 查回这条记录，再省略 ID 插入一条。两次都须由列默认值分配新的唯一 ID，并核对序列归属、外键及索引。把两个 ID 和各阶段表名记入演练结果。[初版表结构](../../backend/api/priv/repo/migrations/20261202000000_create_community_api_tokens.exs)
3. 切换 Ecto prefix 和分页标识 `account.api_tokens`，验证签发、验证、分页及撤销。[凭据存储](../../backend/api/lib/groupher_server/accounts/api_tokens.ex) · [删除历史计数列](../../backend/api/priv/repo/migrations/20261202020000_remove_api_token_quota.exs)
4. 发布时先排空访问旧表的 API 流量及 Dash 管理操作，确认旧进程不再访问旧表后执行迁移，再切换新版实例、验证并恢复流量。回退按相反方向排空新版、将同一张表移回 `cms`、启动旧版。仅关闭第三方入口仍会留下 Dash 的表访问，发布与回退均须覆盖两种入口。

**验收条件**

1. 空库跑完整迁移；隔离库测试已有凭据的 schema 升级和回退，比对凭据 ID、摘要、权限及归属。Edge 放行后，Phoenix 接受有效凭据，过期或撤销的凭据返回 401。
2. Dash 验证签发、复制一次、分页、撤销及 Lord 交接；普通管理员、其他社区 Lord 和 API token 管理凭据均被拒绝。创建记录尚未生成、失败撤销无法确认原签发人时，审计合同明确相应字段缺失或为 null；已知的有效目标 ID 保留。覆盖成功和失败，并验证日志不泄露密钥。
3. 普通浏览器、服务委托、纯服务、匿名及 API 分别验证 actor。token 只限制社区和 action；行可见性由用户当前 Passport、Gate 和资源条件生成。用户失权、token 缺 grant、访问其他社区时分别验证字段判定和直接领域查询。
4. 用有效 token 分别调用允许和拒绝的字段，各覆盖提供有效入站 request ID 和未提供 ID 两种情况。按生产格式捕获日志，每次请求的响应头、请求日志和字段审计三处 ID 必须相等；有入站 ID 时还须与入站值匹配。Worker binding 触发限流时由 Worker 返回 429 和 `Retry-After: 60`。各节点独立计数。
5. **权限行为：本批按初版结果验收。** 表和模块归属的切换应保留既有凭据、身份、准入及审计归因。

### 重构三 · 统一提取字段 action，明确工单的拒绝行为

**字段声明与接入顺序**

1. 在 Schema 侧用 `Schema.ApiFields.action!/3` 统一解析，输入根字段的 API 标记及已展开的 middleware 链。未标记的字段返回内部字段；对 `meta(:api, true)`，从 `M.Passport` 的参数取唯一 action，并用 Catalog 验证它是可授予的 Community grant。初版统计字段编译后的项形如 `{{M.Passport, :call}, [action: "analysis.web.read"]}`。Schema 装配时使用回调传入的已展开链；从编译后类型读取时区分内联链和 Absinthe shim，先展开再调用同一解析逻辑。缺项、重复或不支持的 action 报出根类型和字段名，合同检查失败；运行时遇到无效声明拒绝执行。
2. 把解析结果用于三个位置：`Schema.middleware/3` 将结果传给运行时根字段守卫；`Schema.ApiFields.grant_options/1` 复用该解析函数汇总已开放字段、按 action 去重供 Dash 展示；创建 mutation 用同一集合重新验证客户端提交。与标记切换同批交付。统计字段只在 `M.Passport` 写 `Action.analysis_web_read()`，`meta(:api, true)` 只表示开放。测试既有运行时守卫和收尾审计的顺序。[Schema 回调](../../backend/api/lib/groupher_server_web/schema.ex) · [运行时守卫](../../backend/api/lib/groupher_server_web/middleware/authorize_api_field.ex) · [共享解析函数](../../backend/api/lib/groupher_server_web/schema/api_fields.ex) · [签发校验入口](../../backend/api/lib/groupher_server_web/resolvers/api_tokens.ex)
3. `ticketPageInternal` 保留根字段类型 `non_null(:ticket_page)`，在普通产品入口通过 `M.Passport` 显式要求 `Action.ticket_read_internal()`，移除该字段的 API 标记。保留领域 Gate、嵌套活动和总数的受限查询。同批更新 [Auth 接入说明](../auth/README.md#社区集成凭据)、[对外字段清单](community-api-tokens-inventory.md)和 Dash 签发选项。实现切换后，将接入说明中的当前开放字段更新为 `analysisTrendsOverview`，示例改为 `meta(:api, true)`；清单保留初版快照，并更新生效状态及源码定位。运行时守卫为 `M.AuthorizeApiField`。[字段定义](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex) · [Ticket Gate](../../backend/api/lib/groupher_server/cms/gate/scope/ticket.ex)

**权限行为变化与产品验收**

| 场景                                                | 第三批验收结果                                                                                                                                                                                                                                                                                                                                                   |
| --------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 已登录但没有内部工单读取权限，通过普通 GraphQL 查询 | 初版可进入 Gate 并得到空页。改造后 resolver 前返回权限错误（4353）；HTTP 200，GraphQL 响应包含 `data: null` 和 `errors[].path` 指向该根字段。用单根查询及包含一个有权兄弟字段的混合查询各验一次，后者整个 operation 的 data 同样为 null。字段使用别名时核对响应路径中的别名。Dash 按查询文档里的响应名匹配根字段拒绝，兄弟字段或嵌套字段的错误走相应的失败提示。 |
| 同一工单操作在 Dash 展示                            | 共享客户端会把 GraphQL errors 转成查询错误。页面针对对应字段的权限错误显示「无权查看内部工单」；在 Case 列表或内部看板受影响的分页区域展示提示，其他独立请求成功的内容继续可用。即使没有缓存数据，也不能把拒绝渲染成「没有匹配工单」。网络或服务错误走加载失败状态；有权限且 entries 为空才显示正常空态。分别用无权、有权无数据、有权有数据及请求失败验收。      |
| 第三方凭据查询内部工单                              | API 根字段守卫在 resolver 前拒绝。用签发的统计 token 验证同一社区的统计查询成功，工单查询返回字段错误并触发 non-null 传播。                                                                                                                                                                                                                                      |
| Lord 创建新 token                                   | 如果工单是该 grant 唯一开放字段，Dash 勾选列表移除该项；手工提交同一 grant 也被签发接口拒绝。同步更新 `api_tokens_test.exs` 的精确候选集合及 Dash 签发表单断言。                                                                                                                                                                                                 |

**Dash 调用方验收**

| 实际调用方                         | 查询链路与验收                                                                                                                                                                                                                                                                                                               |
| ---------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Case 列表                          | `TicketCaseList → ticketQueries.internalPage → PagedTicketsInternal`。分别验证权限提示、正常空页、正常列表及网络失败。[Case 列表](../../frontend/core/unit/KanbanThread/TicketCaseList.tsx)                                                                                                                                  |
| 内部看板分页                       | `useKanbanTickets → Q.ticket.page(internal: true) → PagedTicketsInternal`。在分页区域验证相同四种状态；一次分页请求失败时，独立请求已加载的数据仍可用。[看板分页](../../frontend/core/hooks/useKanbanTickets/index.ts)                                                                                                       |
| 工单选择器与工作台的搜索、关联区域 | 两者的 `ticketQueries.searchInternal` 调用 `ticketSearch`。保留各自的搜索回归，工单列表的权限提示由前两行覆盖。[查询封装](../../frontend/core/query/ticket.ts) · [工单选择器](../../frontend/core/unit/DsbThread/CMS/Posts/TicketActionsModal.tsx) · [工作台](../../frontend/core/unit/DsbThread/Kanban/TicketWorkbench.tsx) |

仓库内唯一发出该根字段的产品 operation 是 `PagedTicketsInternal`，调用方为上表前两项。后端另有直接调用 `CMS.page_internal_tickets/4` 的领域测试，覆盖用户失权的空范围以及 token 缺 grant 时的 Gate 拒绝。自行构造 GraphQL 请求的仓库外调用方应按 `errors[].path` 的响应字段名（含别名）处理整次 `data: null`。

需要独立展示或恢复的 Dash 区域继续单独请求 `PagedTicketsInternal`，避免将无关根字段合入同一 operation。服务端用混合根 HTTP 测试验证 non-null 传播。直接调用工单领域入口时仍由 Gate 限定范围，失权后的列表和总数按空范围验收。[查询文档](../../frontend/core/schemas/pages/ticket.ts) · [GraphQL 客户端](../../frontend/core/lib/graphql/client.ts)

**其余验收条件**

- 用实际编译后的 Schema 测有标记、有 action、未标记及无效声明。统计 grant 只开放显式标记的字段；用两个社区、两种 grant 组合验证入口、Dash 候选项和签发校验一致。
- 将凭据撤销测试迁到仍可签发的统计 grant，用当前可签发的 token 验证工单字段拒绝访问。复杂度测试用允许执行的字段或明确开放的测试 fixture，断言拒绝原因确实是超出预算；保留预算内成功对照。
- Edge 边界测试向 Worker dispatch 同时传 Bearer 和 cookie，断言发往 Phoenix 的路径、保留的 Authorization 及已删除的 cookie。独立的 Dash/Chromium/Phoenix/PostgreSQL 用例验证签发、调用和撤销，其脚本直连 Phoenix。这两组分别提供代理策略和应用生命周期证据；部署后的完整代理链路可另做 smoke。[Edge 转发测试](../../infra/edge-router/src/index.test.ts) · [Dash 生命周期用例](../../frontend/e2e/tests/dash-api-tokens/lifecycle.spec.ts)
