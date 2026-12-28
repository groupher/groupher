# MCP 授权与字段准入合同

> 状态：第二批本地实现已按本合同落地（2026-12-10），2026-12-11 扩展为五个只读工具；第三批已加入 Edge 转发和Phoenix 源站共享额度，待生产部署验收。入口职责见[模块说明](README.md)，实施记录见[分批方案](roadmap/sdk-and-mcp.md#第二批实施记录)。

## 重构后的凭据与审计归属

本地 C2 已将 Credential、管理审计、访问事件、GraphQL 与 Dash 切到同一合同。以下开放面和查询投影沿用 MCP 专项登记。[跨模块合同](../migrations/observer-passport.md) · [C2 迁移与验收](../migrations/evidence/observer-passport/credential-access.md)

| 专项基线                                       | 目标合同                                                                                           |
| ---------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| type 表示 api/mcp，source 表示 manual/oauth    | mode 表示 api/mcp，type 表示 manual/oauth。访问事件按可信入口记录 mode，无法确认凭据时 type 留空。 |
| account.credentials、account.credential_grants | accounts.credentials、accounts.credential_grants                                                   |
| account.credential_audit_events                | accounts.credential_management_audits，记录签发、授权变更、轮换与撤销                              |
| account.credential_request_events              | monitor.credential_access_events，按准入决策记录。一个请求可包含多个字段决策。                     |
| CMS.Passport                                   | 独立 Passport 复用已有 action 与 Scope，CMS 继续提供领域成员关系及资源准入                         |

工具调用单独按 call_id 计入 monitor.mcp_calls。对外只用 login 和社区 slug。平台读取走浏览器会话与 global 的 mcp.insights.read，社区的 analysis.web.read 只授予相应分析能力。详见[采集范围](roadmap/insights.md#在哪里记录)。

## 第二批开放面

| 工具                          | 允许的 GraphQL 操作                                             | 授权条件                                                                                                                                                                          |
| ----------------------------- | --------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `current_user`                | 固定查询 `sessionState { isValid user { login } }`              | 已验证且有效的 MCP 授权，只返回本次调用者的身份摘要。无需社区 action，也不开放任意用户字段选择。                                                                                  |
| `list_authorized_communities` | 固定查询 `mcpAuthorizedCommunities { slug title capabilities }` | 仅当前凭据。按 slug 排序，只返回 Grant 与实时 Passport 权限交集非空的社区。身份授权返回空列表，拒绝传入额外变量。                                                                 |
| `community_analysis_overview` | 固定查询 `analysisTrendsOverview(community, days)`              | 社区须命中该 MCP 凭据的一条 grant；授权和用户当前权限都须满足 `analysis.web.read` 及 Catalog 定义的依赖。四个分析工具的 `days` 默认 7，显式传入必须是 1 至 90 的整数，拒绝 null。 |
| `community_analysis_pages`    | 固定查询 `analysisTrendPages(community, days, dimension)`       | 同上；`dimension` 只能取 `PATH`、`ENTRY`、`EXIT`、`TITLE`、`QUERY`。                                                                                                              |
| `community_analysis_sources`  | 固定查询 `analysisTrendSources(community, days, dimension)`     | 同上；`dimension` 只能取 `REFERRER`、`CHANNEL`、`DOMAIN`。                                                                                                                        |
| `community_analysis_traffic`  | 固定查询 `analysisTrendTraffic(community, days)`                | 同上；返回 UTC 星期几 × 小时的流量热力数据。                                                                                                                                      |

分析字段已经声明对应的 Passport action，适合用同一字段比较 MCP 与 API 的独立授权。MCP 单独登记允许的操作和返回字段；API 的开放标记、同 action 的其他字段均不自动加入。其余操作默认拒绝，包括管理员邀请及其 mutation。邀请沿用 seed 的业务调用和现有 `admin.invite` 授予规则。[分析字段](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex) · [身份查询](../../backend/api/sdk/gql/user/current_user.gql) · [能力合同](../../packages/contracts/gate.contract.json)

`list_authorized_communities` 按身份范围计入凭据级业务桶。capabilities 返回有效动作键，本批仅有 `analysis.web.read`。工具只接受专用 MCP 路由认证。普通浏览器 GraphQL 请求无法调用该查询。Grant 撤销或当前权限丢失时，下一次调用重新计算结果。

## 固定查询投影

下列查询由 Phoenix 固定操作清单导出给 MCP。当前 MCP 专用客户端使用生成的绑定。修改源站清单后重新生成，并运行跨端合同测试。Phoenix 在 resolver 执行前比对解析后的完整操作结构，校验变量；空白和注释不影响匹配，但字段顺序属于固定结构。一次请求只允许一个登记操作、一个根字段。增加子字段、别名、片段或其他根字段均超出登记范围。

```graphql
query CurrentUser {
  sessionState {
    isValid
    user {
      login
    }
  }
}
```

```graphql
query McpAuthorizedCommunities {
  mcpAuthorizedCommunities {
    slug
    title
    capabilities
  }
}
```

```graphql
query McpAnalysisTrendsOverview($community: String!, $days: Int) {
  analysisTrendsOverview(community: $community, days: $days) {
    status
    range {
      days
      startAt
      endAt
    }
    summary {
      pageviews {
        value
      }
      visitors {
        value
      }
    }
  }
}
```

```graphql
query McpAnalysisTrendPages(
  $community: String!
  $days: Int
  $dimension: AnalysisTrendPagesDimension!
) {
  analysisTrendPages(community: $community, days: $days, dimension: $dimension) {
    status
    items {
      value
      label
      metrics {
        visitors
        visits
        views
        bounceRate
        visitDuration
      }
    }
    error {
      code
      message
      section
      providerStatus
    }
  }
}
```

```graphql
query McpAnalysisTrendSources(
  $community: String!
  $days: Int
  $dimension: AnalysisTrendSourcesDimension!
) {
  analysisTrendSources(community: $community, days: $days, dimension: $dimension) {
    status
    items {
      value
      label
      metrics {
        visitors
        visits
        views
      }
    }
    error {
      code
      message
      section
      providerStatus
    }
  }
}
```

```graphql
query McpAnalysisTrendTraffic($community: String!, $days: Int) {
  analysisTrendTraffic(community: $community, days: $days) {
    status
    timezone
    cells {
      weekday
      hour
      visitors
      visits
      views
    }
    error {
      code
      message
      section
      providerStatus
    }
  }
}
```

分析工具返回统计状态、时间范围、浏览量与访客数或维度分解。分别构造五种语法有效的变体：追加 schema 支持的 `chart { points { timestamp } }`、增加第二个根字段、给字段加别名、用片段表达相同投影、在一个文档内放两个具名 operation 并用 `operationName` 选择其中一个。五种请求均须在 resolver 执行前拒绝。[现有网页分析查询](../../frontend/core/unit/DsbThread/Analysis/WebOverview/server.ts)

## 管理入口准入矩阵

本节签名按专项提交列出。目标合同将表示 API/MCP 的 type 参数统一改为 mode，type 仅表示 manual/oauth。

Dash 保留 `/$community/third-part/api-tokens` 和 `/$community/third-part/mcp-authorizations` 两个入口，二者共用同一套 Credential/Grant 管理组件；前者固定提交 `type: API`，后者固定提交 `type: MCP`。管理操作均经浏览器管理会话调用统一根字段：

- 查询：`credentialCommunities`、`credentialGrantOptions(type, community)`、`pagedCredentials(type, community, status, pagi)`。
- 写入：`createCredential(type, name, expiresAt, grants)`、`addCredentialGrant(id, community, permissions)`、`updateCredentialGrant(id, community, permissions)`、`revokeCredentialGrant(id, community)`、`rotateCredential(id)`、`revokeCredential(id)`。

具体字段、返回结构和错误码以 Credential、Grant 与 Passport（专项提交 `docs/auth/credential-grant-model.md`） 为准。管理操作验证浏览器会话，身份由服务端确定。按操作分别检查 owner 和 Lord。

| 主体或操作                                | 验收条件                                                                                                                                                                                                                                 |
| ----------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 目标社区当前 Lord                         | 可查询候选能力、为本人签发、分页查看本社区授权并撤销本社区 grant。主体取自会话。MCP 支持零 grant 和绑定社区但权限为空两种状态。零 grant 签发仍须在事务内锁定至少一条 Lord 成员记录。提交未知、未开放、本人无权或缺依赖的能力时拒绝签发。 |
| 普通成员、普通管理员、其他社区 Lord       | 仅有普通成员身份不能管理他人凭据。owner 可撤销自己的 grant 或整枚凭据；非 owner 只能管理其任 Lord 社区允许的范围。                                                                                                                       |
| 无管理会话、仅持 API token、仅持 MCP 凭据 | 均不能调用管理操作。专用数据入口也不开放管理字段。                                                                                                                                                                                       |
| 增加或编辑 grant                          | owner 同时具备目标社区 Lord 身份，校验权限上限及依赖。                                                                                                                                                                                   |
| 非 owner 撤销整枚凭据                     | grant 为空时拒绝；存在 grant 时须管理所有关联社区。                                                                                                                                                                                      |
| Lord 交接                                 | 新 Lord 能列出并撤销本社区 grant；列表显示原 issuer。owner 始终可撤销自己的整张凭据，非 owner Lord 仅在 grant 非空且管理全部关联社区时可整枚撤销，不能轮换或编辑。签发与非 owner 整枚撤销按社区 ID 排序锁定所需 Lord 成员行。            |
| 创建和查看                                | 为手动凭据生成 256 位随机 secret，保存 SHA-256 摘要供校验；仅在创建响应返回一次明文。列表只用 prefix 识别凭据，prefix 不能用于认证。                                                                                                     |
| 管理审计                                  | 创建、增加/修改/撤销 grant、轮换和撤销写入 `credential_audit_events`；受保护请求写 `credential_request_events`。日志不含 secret、摘要或完整创建响应。                                                                                    |
| 轮换                                      | 仅手动凭据的 owner 调用 `rotateCredential`：旧 secret 立即失效，grants、issuer、有效期和撤销状态不变；同社区 API/MCP 凭据互不影响。                                                                                                      |

管理会话沿用[社区 API token 管理规则](../migrations/community-api-tokens.md)，密钥存储、空能力和审计按本文及 Credential、Grant 与 Passport（专项提交 `docs/auth/credential-grant-model.md`） 执行。

## 授权与执行

- **签发和撤销**。第二批提供真实可用的创建、查看与撤销入口。由已认证的社区 Lord 为本人签发 MCP 凭据，按社区分别配置 grant。记录可审计的授权 ID、用户、社区、所选能力、授权名称 `name`、列表识别前缀 `prefix`、校验用 SHA-256 摘要 `secret_digest`、有效期与撤销时间；渠道固定为 MCP。允许通过管理入口签发社区能力为空的授权，用于读取本人身份摘要。空集合不授予任何社区能力。对勾选的能力，校验其已对 MCP 开放、可授予且签发人当前拥有，并按 Catalog 校验完整依赖。
- **入口认证**。第二批本地 stdio 调用的 `/mcp/graphql` 使用 MANUAL 来源的 MCP 凭据。Phoenix 在每次请求时核验凭据及其授权的有效期和撤销状态。浏览器会话、普通 API token 和现有服务委托均不能单独取得准入；认证失败即终止请求。
- **字段执行**。Phoenix 仅接受登记的单一操作及其允许的选择集，校验变量和目标社区；由实际操作确定工具及所需 action。身份查询只走上述受限投影。社区查询使用完整受限 actor，通过 Passport 校验凭据上限和用户当前权限，再执行资源范围检查。用户失去社区权限后，原授权不能继续读分析。[Passport 凭据上限与依赖判定](../../backend/api/lib/groupher_server/passport.ex)
- **源站开关**。Phoenix 仅在显式设置 `MCP_GRAPHQL_ENABLED=true` 时开放专用入口，缺省关闭。`prod` 开启时必须提供 Auth 的 HTTPS issuer 与 JWKS URL，`seed_prod` 始终关闭。关闭时直连源站返回 HTTP 503 与 `MCP unavailable`，在凭据验证、使用记录和 Absinthe 执行前终止。网页与 API GraphQL 各走自己的 pipeline。
- **可信执行点**。所有经 `/mcp/graphql` 执行的请求，包括直接访问该路由的请求，都经过相同的操作准入；第三批在同一可信路径执行 MCP 名单及业务调用限流。TS 列出五个工具，执行时按授权校验。计数按 MCP 归桶，每次业务请求只扣一次；公网协议入口可另做连接保护。审计记录 request ID、操作、授权 ID、用户、社区和结果，省略凭据与密钥。

## Actor 与 Passport 上限

统一模型下 Actor 只有“普通用户”和“凭据用户”两种状态；凭据用户由 `credential` + 预加载 `grants` 表达，不再按 API/MCP 分叉。

| actor 状态 | 凭据字段                             | Passport 行为                                                                                                                                                             |
| ---------- | ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 普通用户   | `credential: nil`、`grants: []`      | 按用户当前权限判定。                                                                                                                                                      |
| 凭据用户   | `credential` 有值、`grants` 已预加载 | 先按请求社区找到对应 grant；credential 必须属于 actor.user；grant 的权限映射必须包含 action 和 `Catalog.requirements` 返回的每一项，且值均为 true；随后判定用户当前权限。 |

`/mcp/graphql` 从已验证的 MCP credential 同时设置 `context.cur_user` 和 `context.actor`，保证 `context.cur_user.id == context.actor.user.id == credential.user_id`。登录 middleware 和身份摘要读取前者，Passport 使用后者携带的 `credential` 与 `grants` 上限。专用入口忽略浏览器 cookie，cookie 不参与 actor 凭据判定。仅设置 `cur_user`、缺少可信 credential、credential 类型不是 MCP，均须拒绝。构建 actor 时不得回落到浏览器或现有委托分支。Passport 只在 `credential` 为空时走普通用户分支；`credential` 有值但请求社区没有 grant 时必须拒绝，不能回落到用户的直接权限。上限检查先于 Lord 等用户权限判定。[现有 Passport 判定](../../backend/api/lib/groupher_server/passport.ex) · [字段 middleware](../../backend/api/lib/groupher_server_web/middleware/passport.ex)

现有服务委托也会生成 `credential` 为空的 actor；第二批专用入口拒绝此路径。首个 Publisher 写工具开放前，须明确表示并验证委托身份及原授权上限，避免在转换 actor 时丢失上限。

管理入口由 Web resolver 提供渠道开放的 action 数据，CMS 按 Catalog、用户当前权限及凭据渠道校验 grant。请求入口验证固定操作后，`CredentialFieldAudit` 在 resolver 前关联社区 grant，在根字段结束时记录 Passport 的判定。固定操作或凭据在入口被拒绝时，由入口记录对应事件。访问事件写入 `monitor.credential_access_events`，mode 取可信路由，type 取已经验证的凭据。客户端可以用 `X-Groupher-Client` 和 `X-Groupher-Client-Version` 提供有限长度的诊断标识。MCP 手动凭据请求的 Agent 传输方式无法由源站确认时留空。见[凭据与请求事件](../auth/credential-grant-model.md)。

多社区和 API/MCP 统一凭据已按 Credential、Grant 与 Passport（专项提交 `docs/auth/credential-grant-model.md`） 实施；credential 不再自带社区与权限，MCP 上限由 grant 提供。固定查询、操作拒绝和字段准入合同不变。

## 第二批授权验收

通过管理入口为同一社区的 Lord 分别签发分析授权和仅身份摘要授权。每组独立控制用户权限、凭据上限或凭据状态。

| 场景     | 前提与操作                                                                                                   | 下一次请求的预期结果                                             |
| -------- | ------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------- |
| 正常读取 | 用户当前有 `analysis.web.read`，有效授权也勾选该能力                                                         | 身份摘要与本社区分析均成功。                                     |
| 凭据上限 | 保持同一用户、社区和当前权限，只换成有效的空能力授权                                                         | 身份摘要成功；直接向 `/mcp/graphql` 请求已登记的分析查询被拒绝。 |
| 用户撤权 | 保持分析授权有效且已勾选，完成 Lord 交接并移除原用户剩余的分析权限，以独立 Passport 断言确认其当前权限已失效 | 身份摘要成功，分析查询被拒绝。                                   |
| 凭据失效 | 保持用户当前分析权限，分别使用到期授权和已撤销授权                                                           | 两种凭据的身份摘要与分析请求都在入口认证时被拒绝。               |

前两组同时覆盖 Passport 单测与真实 GraphQL 请求。单测对同一用户和社区分别传入勾选与空能力的 MCP actor，直接断言 Passport 的允许和拒绝结果。请求测试验证入口确实构建受限 actor；隐藏工具或在 TS 客户端拒绝调用不能替代这两项检查。

同源绑定用例同时发送甲的有效 MCP 凭据与乙的浏览器 cookie。身份摘要须返回甲；令甲持空能力授权、乙拥有分析权限，确认分析请求仍拒绝。
再分别使用乙的过期 cookie 和无效 cookie 重复上述请求。甲的有效授权仍能读取甲的身份摘要，空能力授权仍不能读取分析；浏览器侧的 `auth_failure` 不得进入 MCP 请求上下文。

## 远程 OAuth 撤销

每次同意创建一条独立的业务授权。同一客户端可以有多条授权，重新同意不会替换旧记录。首次同意选择身份摘要或一个社区。OAuth 的 `mcp:read` 限定只读渠道，实际可读社区由当前 grant 决定。owner 具备对应社区的 Lord 权限时可以在 Dash 扩大或收回授权，已连接的客户端下一次请求即使用调整后的范围。可通过授权编号、签发时间和上次使用时间区分同名授权。

当前预注册的公开客户端通过表单提交唯一的 `client_id`。Worker 将同一客户端的换码、刷新和撤销交给同一个 Durable Object（专项提交 `backend/mcp/src/token-endpoint.ts`） 串行执行。Provider 负责验证客户端、授权码及令牌归属。刷新先完成时，紧随其后的撤销可使用上一代 refresh token 清理该连接。撤销先完成时，刷新读取已清理的授权。更早的失效令牌无法撤销当前连接。该顺序已在本地 Miniflare 验证，跨节点 KV 可见性仍待验收。工具调用不经过该队列。

- Phoenix credential 是业务访问的撤销权威。OAuth Provider 每次签发或刷新令牌前，使用短时 `mcp:lifecycle` 委托调用 `POST /mcp/authorization`。该检查只读取绑定用户和凭据状态，不加载社区 grants，也不更新使用时间。只有委托验证成功且收到 `410 credential_inactive` 才因凭据失效返回 `invalid_grant`。内部委托 401、未知签名密钥、依赖异常和其他未识别响应统一返回 `503 temporarily_unavailable`，生命周期检查失败时保留授权供重试。
- 断开客户端连接由原生 Provider 处理。有效 refresh token 撤销、授权码重放按库规则清理 Provider grant，不回写 Phoenix。撤销单个 access token 仅影响该令牌。撤销对读取节点可见后，对应连接停止新的委托交换，已签发的查询委托在到期前仍可能有效。Auth 签发时长最多 20 秒，该时长不包含 KV 跨节点传播或并发在途操作，不能承诺全网 20 秒失效。
- 要立即终止业务授权，在 Dash 撤销整枚凭据。提交后下一次 Phoenix 鉴权拒绝旧委托，即使并发刷新已经通过检查。已通过鉴权的请求继续执行。移除社区 grant 仅收回该社区访问，身份摘要和其他有效 grant 保留。Dash 的有效状态只描述业务授权，无法说明客户端是否在线或已断开。
- 首次同意时 Worker 向 Auth 换取专用 `mcp:issue`，将签名委托和浏览器会话一同提交给 `POST /mcp/authorization/issue`。Phoenix 校验同一用户、客户端和唯一授权 ID，按签名范围接受空社区列表或单个社区的 `analysis.web.read`，复查 Lord 与授权上限，仅返回凭据 ID。重复签发同一授权 ID 失败。
- `createCredential` 只创建 `MANUAL`，普通请求不能指定来源。`OAUTH` 仅用于 MCP，无 secret、prefix 或轮换能力。查询委托 `mcp:query` 和生命周期检查均须匹配来源、凭据、用户、客户端及授权 ID，不能使用手动凭据。三个 scope 分开签发，控制端点与查询须指向同一环境。升级后旧 MCP 凭据全部重签，旧连接重新同意。

### 故障与重试

- Worker 对 Auth、Phoenix 的每次请求设置 8 秒超时。工具调用遇到网络故障、超时或上游服务错误时提示稍后重试，遇到限流时传递可用的 `Retry-After` 秒数。
- Provider 的多次 KV 写入没有共同事务。换码返回 503 时，授权码可能已经消费。重试若得到 `invalid_grant`，应重新发起授权。撤销失败时可重试，如需立即停止业务访问，请在 Dash 撤销对应业务授权。
- Phoenix 签发后若客户端未完成换码，Dash 仍可能显示有效授权。它没有独立 secret，可由 owner 撤销或等待到期。

## 源站共享额度

认证、固定 operation 与渠道名单通过后，Phoenix 对每次业务请求执行一次 PostgreSQL UPSERT。按匹配的社区 grant 或 credential 分桶，窗口根据数据库 UTC 时间对齐至每分钟，默认每桶 60 次。名单拒绝优先。认证、operation 和名单拒绝不消耗额度，进入 Passport 与 resolver 后的失败和客户端重试分别计数。直接 API 使用独立额度，Provider 生命周期和工具发现不使用业务额度。

`MCP_REQUESTS_PER_MINUTE` 为正整数。`MCP_ALLOW_CREDENTIALS`、`MCP_DENY_CREDENTIALS`、`MCP_ALLOW_COMMUNITIES`、`MCP_DENY_COMMUNITIES` 为逗号分隔的正整数 ID。允许名单缺省时放行该维度，显式空允许名单拒绝所有请求，空拒绝名单不拦截。无匹配社区 grant 的请求没有社区 ID，配置了社区允许名单时会拒绝这些请求。额度耗尽返回 429 与剩余窗口秒数，计数不可用返回 503。后台按过期索引分批回收超过一天未使用的桶。
