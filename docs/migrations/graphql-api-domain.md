# GraphQL API 域名收口

> 状态：代码实施与验收
>
> 实施基线为 `origin/dev@2ace87572`。独立 Fly 回源 `/health` 返回 HTTP 200。旧 WAF 仍启用，DNS 与 TLS 现状已归档。生产变更等待合并和另行授权。 [生产切换与回滚手册](../deploy/runbooks/graphql-api-domain.md)

## 入口合同

服务端和第三方集成统一调用 `https://api.groupher.com/graphql`。Cloudflare 负责接入和边缘限流，Fly 上的 Phoenix 验证请求凭据、判断权限并执行 GraphQL。API 域名下直接使用 `/graphql`。

| 调用方                          | 目标入口                           | 身份和权限                                                 |
| ------------------------------- | ---------------------------------- | ---------------------------------------------------------- |
| Community、Landing 浏览器       | `https://groupher.com/graphql`     | 同源请求，使用会话 Cookie 或匿名身份，沿用浏览器 CSRF 校验 |
| Dash、Apply 浏览器              | 各自产品域名的 `/graphql`          | 同源请求，由产品入口代理                                   |
| Community、Dash、Apply SSR      | `https://api.groupher.com/graphql` | 转发当前会话，或者以匿名身份取数                           |
| Auth、Assets Hub、Import、Press | `https://api.groupher.com/graphql` | 使用各服务现有的 OAuth Bearer 凭据，按受众和 scope 授权    |
| 使用用户 Token 的 SDK           | `https://api.groupher.com/graphql` | 使用 SDK 现有的用户 Bearer 凭据，按用户权限执行            |
| 第三方社区集成                  | `https://api.groupher.com/graphql` | 使用社区 API Token，按社区、授权字段和当前用户权限执行     |
| MCP 客户端                      | `https://mcp.groupher.com`         | 使用 MCP OAuth 和协议入口                                  |

截至 2026-12-17 的生产探测，`api.groupher.com/graphql` 已经在 Fly 上执行普通 GraphQL。第三方请求走 `groupher.com/api/graphql`，无 Token 时返回 `401`。直连 `api.groupher.com/api/graphql` 缺少 Edge 来源证明时返回 `403`。迁移把第三方 Token 管线接到已有的 API 执行地址。生产调用方和 12 月 16 日普通执行地址的切换记录见 [GraphQL 入口盘点](https://github.com/groupher/groupher/blob/2ace87572/docs/architecture/graphql-endpoint-inventory.md)。

## 凭据优先级与执行策略

API 域名的 `/graphql` 先确定本次请求的身份，再进入对应的执行管线。现行普通 GraphQL 优先读取会话 Cookie，迁移时按下表更新 API 域名的行为。 [现行 Phoenix Context](https://github.com/groupher/groupher/blob/2ace87572/backend/api/lib/groupher_server_web/context.ex#L289-L298)

| 请求携带的凭据                                   | 处理方式                                                                     |
| ------------------------------------------------ | ---------------------------------------------------------------------------- |
| 无 `Authorization` 和会话 Cookie                 | 匿名，按匿名权限执行                                                         |
| 仅会话 Cookie                                    | 验证会话，沿用 Cookie 身份的 CSRF 策略                                       |
| 社区 API Token                                   | 验证 Edge 来源证明和社区 Token，按绑定社区、用户当前权限及已开放字段执行     |
| 服务 OAuth Bearer                                | 验证服务身份、签发方、受众和 scope。需要用户委托的操作继续验证委托凭据及范围 |
| SDK 用户 Bearer                                  | 使用现有用户 Bearer 验证，按用户权限执行                                     |
| 单个 Bearer 与会话 Cookie 同时出现               | 以 Bearer 为唯一身份来源。转发、鉴权和 CSRF 分流按 Bearer 请求处理           |
| 无效、过期或撤销的 Bearer，即使同时带有效 Cookie | 返回 `401`，请求在鉴权处结束                                                 |
| 重复或歧义的 `Authorization`                     | 拒绝请求，在 GraphQL 执行前结束                                              |

`grp_` 前缀只用于选定社区 Token 的验证路径。服务 OAuth 和 SDK 用户 Bearer 分别满足各自的验证契约。Edge 清理外部提供的 `x-groupher-api-origin`，社区 Token 分支通过边缘限流后由 Worker 注入来源证明，Phoenix 在鉴权时验证。

Community、Landing、Dash 和 Apply 的产品同源 `/graphql` 使用会话或匿名身份。各产品代理必须在清理 `Authorization` 之前识别 `Bearer grp_…` 并返回 `403`，提示调用 API 域名。即使同时携带有效会话 Cookie，也在代理处结束请求。现有 Edge 会清理 `Authorization` 并保留会话 Cookie，实施时需在这一步之前接入拒绝逻辑。 [现行 Edge 请求头处理](https://github.com/groupher/groupher/blob/2ace87572/infra/edge-router/src/headers.ts#L65-L71)

| 执行规则         | 普通 GraphQL                        | 社区 Token GraphQL                                                                   |
| ---------------- | ----------------------------------- | ------------------------------------------------------------------------------------ |
| 操作复杂度上限   | 36000                               | 3000                                                                                 |
| Lexer Token 上限 | 2048                                | 沿用现有凭据管线策略                                                                 |
| CSRF             | Cookie 身份的 mutation 沿用现行校验 | Bearer 鉴权                                                                          |
| HTTP 请求体      | 沿用普通入口的单操作规则            | 每请求一个操作，拒绝 HTTP Batch                                                      |
| 日志             | 沿用普通入口策略                    | 保留路由参数日志关闭和 Absinthe 文档、变量调试日志抑制，日志及指标避免记录完整 Token |

在同一 HTTP 入口内复用各自的执行策略。关键实现见 [Phoenix 路由](../../backend/api/lib/groupher_server_web/router.ex) · [社区 Token 上下文](../../backend/api/lib/groupher_server_web/api_token_context.ex) · [GraphQL 预算](https://github.com/groupher/groupher/blob/2ace87572/backend/api/lib/groupher_server_web/graphql/limits.ex) · [凭据请求日志保护](https://github.com/groupher/groupher/blob/2ace87572/backend/api/lib/groupher_server_web/credential_graphql.ex)。

### 错误状态与调用方处理

| 情况                                | API 响应                                                        | 调用方处理                                                                                    |
| ----------------------------------- | --------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| 凭据无效、过期或撤销                | `401` 和对应认证错误码                                          | 按现有凭据生命周期处理。服务凭据确需更新时走现有签发流程。撤销或无效的固定 Token 由使用方更换 |
| 已认证，但服务 scope 或请求权限不足 | 入口拦截返回 `403`。字段和业务权限失败沿用现有 GraphQL 错误合同 | 保留服务授权或业务权限错误，按相应合同提示或处理                                              |
| JWKS 等验证依赖不可用               | `503` 和对应依赖错误码，如现有 `SERVICE_JWKS_UNAVAILABLE` 语义  | 按上游暂不可用处理。服务凭据和用户会话继续适用各自的有效期及撤销规则                          |

Auth、Assets Hub、Import、Press 和 SDK 在切换前分别核对 HTTP 非 2xx 的响应解析和对外错误映射。保留 HTTP 状态，并在有 GraphQL 错误体时读取 `errors[].extensions.code`。逐个调用链验证 `401`、`403`、`503` 最终进入各自的认证、权限和依赖故障处理。现行 Auth 遇到非 2xx 会在解析 GraphQL 错误码前抛出异常，缺少错误码时映射为 `503`。迁移时要让这个分支也能保留上游的具体错误。 [Auth 上游响应处理](https://github.com/groupher/groupher/blob/2ace87572/backend/auth/src/auth.ts#L595-L609) · [Auth 错误映射](https://github.com/groupher/groupher/blob/2ace87572/backend/auth/src/app.ts#L170-L199) · [Phoenix JWKS 错误处理](https://github.com/groupher/groupher/blob/2ace87572/backend/api/lib/groupher_server_web/context.ex#L176-L182)

## Cloudflare 限流

切换前，WAF 按路径 `/api/graphql` 和来源 IP 计数，每 Cloudflare 节点每 10 秒 120 次，超限后拦截 10 秒。Worker 按社区 Token 摘要计数，每节点每 60 秒 60 次。

[新入口的 IP 限流](../../infra/edge-router/README.md#第三方-graphql-限流)仅匹配同时具备以下条件的请求。

- Host 是 `api.groupher.com`，路径精确为 `/graphql`，方法为 `POST`。
- `Authorization` 使用 Bearer scheme，凭据以 `grp_` 开头。scheme 大小写和空格的处理与 Worker 一致。Worker 继续检查完整格式，Phoenix 验证实际凭据。

默认在 API Worker 执行两层限流。社区 Token 分支先用 Cloudflare 提供的客户端 IP 检查 **120 次 / 10 秒**，再验 Token 格式。带 `grp_` 前缀但格式错误的 POST 请求也占 IP 额度，格式合格的请求再按 Token 摘要检查 **60 次 / 60 秒**。同一出口 IP 上的第三方脚本共享 IP 额度，Cookie、服务 OAuth、SDK 用户 Bearer 和匿名请求走各自的普通策略。

社区 Token 的非 POST 请求返回 `405`，并公布 `Allow: POST`。Worker 拦截时返回 `429` 和相应的 `Retry-After`。缺少可信客户端 IP（Worker 承担 IP 层时），或所需限流 binding 无法使用时，社区 Token 请求返回 `503`，并记录运维事件。Worker 的 429/503 响应 `x-request-id` 与结构化日志的 `request_id` 一致，由 Worker 生成。其余身份继续处理。

| 生产 zone 能力                                            | IP 限流落点  | 配置                                                                                                                                                               |
| --------------------------------------------------------- | ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 默认实施                                                  | Worker       | 两个独立的 binding 分别按客户端 IP 和 Token 摘要计数。两层都是节点内近似限流，恢复时间按实测验收。                                                                 |
| 已核实生产 zone 支持请求头匹配，且决定使用 WAF 承担 IP 层 | WAF + Worker | WAF 的匹配表达式同时包含 Host、路径、方法和 Bearer 前缀，计数沿用同一表达式。沿用 120 次 / 10 秒、拦截 10 秒，回读实际响应码是否为 `429`。Worker 负责 Token 限流。 |

Cloudflare 将限流表达式中的请求头匹配列为 Enterprise with App Security 起支持。生产 zone 回读为 Free Website，旧规则和 DNS 基线见发布运行手册。WAF 超限时拦截所有命中匹配表达式的请求，因此第三方条件必须写进匹配表达式。若另设计数表达式，也要带上完整条件。 [套餐能力](https://developers.cloudflare.com/waf/rate-limiting-rules/#availability) · [匹配与计数规则](https://developers.cloudflare.com/waf/rate-limiting-rules/parameters/) · [Worker 限流](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/)

## 用量口径

| 指标               | 计数位置和范围                                                                                                      |
| ------------------ | ------------------------------------------------------------------------------------------------------------------- |
| API 域名流量       | Cloudflare 侧实际到达 `api.groupher.com/graphql` 的请求，包含边缘拦截。产品代理、SSR 和内部服务只在经过该域名时计入 |
| GraphQL 执行请求量 | Phoenix 侧进入 GraphQL 执行管线的 HTTP 请求，涵盖各入口和身份                                                       |
| 第三方 API 用量    | Phoenix 验证社区 Token 成功后、执行单操作限制等准入检查前，每个 HTTP 请求计一次，按社区和凭据 ID 归因               |

第三方用量包含执行成功、字段或社区权限拒绝，以及通过认证后被拒绝的 HTTP Batch、超复杂度请求和其他 GraphQL 请求错误。一个 Batch 请求只计一次。记录相应结果供排查和分析。伪造、过期或撤销的 Token 记为认证失败，Edge `429` 记为限流，均不增加社区用量。用户会话、匿名、SDK 用户 Bearer 和服务 OAuth 也不增加社区用量。边缘计数用于限流，后端计量用于用量统计。

Phoenix 在操作准入前向 `observer.api_requests` 写入一条用量记录，保存凭据 ID、当时绑定的社区 ID 数组和服务端生成的请求 ID。响应发送前更新同一条记录的 HTTP 状态、耗时和执行证实的社区归属。多社区凭据仍按请求记一条。统计某社区用量时，从用量记录中筛选 `credential_id IS NOT NULL` 且目标社区 ID 属于 `community_ids` 的行，并按请求 ID 计数。Observer 的社区请求视图按执行证实的 `community_id` 过滤，展示已完成传输。认证失败保留平台传输观测和凭据审计，只有包含已验证凭据 ID 的记录计入社区用量。用量写入失败返回 HTTP 503 和 `API_USAGE_UNAVAILABLE`，当前请求在准入前结束。响应前更新失败时保留业务响应，并按请求 ID 记录告警。已认证的用量行仍计数，`status IS NULL` 表示响应观测尚未补齐；切换期间按时间窗口检查长时间未完成的行。归属与结果核对在 Observer 和日志中完成，禁止因补齐结果而重放原请求。迁移扩展既有表结构与索引，旧行保持原状。

## 本地与隔离环境证据

在该 worktree 的隔离库运行 76 项 Phoenix 专项测试，覆盖 Widget 公开读写和预检、鉴权、CSRF、普通与第三方预算、拒绝与计量。同步 Observer V2 后，36 项凭据、MCP OAuth、Observer 范围及留存测试通过。计量测试验证每个场景先执行一条用量 INSERT，再更新同一行。相同迁移在隔离测试库完成前滚、回滚和再次前滚；另用带已完成及未完成记录的隔离库确认降级受 NOT NULL 约束保护，失败后记录完整保留。数据库降级的前置条件及实测结果见[生产手册](../deploy/runbooks/graphql-api-domain.md#observer-schema-恢复边界)。

| 单次请求       | 实际 SQL 数 | SQL 用时 | 入口用时 |
| -------------- | ----------: | -------: | -------: |
| 成功读分析字段 |          10 |  7.01 ms | 10.35 ms |
| 字段拒绝       |           5 |  3.14 ms | 17.22 ms |
| Batch 拒绝     |           5 |  5.44 ms |  6.66 ms |
| 超复杂度       |           4 |  1.99 ms | 35.97 ms |

该样本通过 `GRAPHQL_API_USAGE_MEASURE=1` 采集，按 Repo query 遥测记录入口进程触发的 SQL，包含凭据与 grant 读取。超复杂度样本主要时间花在文档解析和计分。这里的单次用时用于定位数据库访问，生产吞吐、峰值和跨 Cloudflare 节点的实际限流以切换窗口复测为准。

| 验收行为                                            | 已取得的证据                                                                   | 待复测                                                   |
| --------------------------------------------------- | ------------------------------------------------------------------------------ | -------------------------------------------------------- |
| 匿名、Cookie、SDK、服务 OAuth、社区 Token、身份冲突 | Phoenix HTTP 专项，覆盖 Bearer 优先、重复与歧义凭据、SDK 会话和用户委托        | 生产真实签发凭据                                         |
| 产品在凭据清理前拒绝社区 Token                      | Edge、共享产品代理和 Dev Gateway 专项                                          | Community、Landing、Dash、Apply 四个独立浏览器入口       |
| 社区隔离、字段授权、撤销、CSRF 与敏感日志           | Phoenix 入口和字段测试                                                         | 生产真实社区及会话                                       |
| 非 POST、HTTP Batch、复杂度与计量                   | Worker 单测和 Phoenix SQL 遥测                                                 | 生产用量和拒绝比对                                       |
| 双层 IP/Token 限流、共享出口、绑定故障              | workerd 用独立测试配额验证真实绑定，单测注入缺 IP 和绑定故障，普通请求继续转发 | 生产节点近似计数、可信 IP 和 Security Events             |
| HTTP 与 GraphQL 错误映射                            | Auth、Assets Hub、Import、Press 及 SDK 专项和签发授权夹具                      | 各服务真实生产调用                                       |
| Widget GET、OPTIONS、POST                           | Edge、路由、loader、Widget 构建和 Phoenix 公开安装夹具                         | 已部署安装、缓存重新验证                                 |
| 独立 Fly 回源、MCP 路径、切换恢复                   | Fly 健康探针、MCP OAuth 隔离 E2E、Worker dry-run、数据库回滚                   | API Custom Domain、MCP 同 zone fetch、DNS 与应用回滚演练 |

完整浏览器链路依赖当前 worktree 的 Dev Hub HTTPS 别名。首次给该 worktree 写入系统 hosts 需要操作者在终端批准。本地 Worker 发布 dry-run 只验证产物及绑定。

## 改动清单与切换顺序

1. **记录接管基线并改旧 Edge 回源。** 从 Cloudflare 回读 `api.groupher.com` 的 DNS 记录类型、目标、代理状态和 TTL，记录当前证书状态、Fly TLS 配置、Worker 与 Fly 发布版本、`API_SITE` 及旧 WAF 规则。把旧 Edge 的 `API_SITE` 指向独立 Fly 地址并部署，验证根域的旧社区 Token 请求和 Widget 仍能带着可信来源证明访问 Phoenix。API 域名接管前完成此步，否则旧请求可能被新 Worker 清理来源头后收到 `403`。独立 Edge 发布 workflow 使用 Worker 配置中的 `https://groupher-api.fly.dev`。部署后保留该独立回源，即使 API Custom Domain 回滚也继续使用。Phoenix 生产发布通过 Deploy API server to Fly.io 手动执行，合并到 dev 或 main 不触发 Fly 发布及数据库迁移。 [Edge 配置](../../infra/edge-router/cloudflare.config.ts) · [Edge 发布](../../.github/workflows/deploy-edge-router.yml) · [Press 发布](../../.github/workflows/deploy-press-worker.yml)
2. **迁移 Widget。** 将原本按 `widgetId` 分流的请求迁到专用路径，发布使用新地址的 loader。验证一个真实安装的 GET 外观读取、OPTIONS 预检、POST 执行及可信客户端 IP。确认已部署的安装能用新路径后，才能在正式切换时退役旧路径。使用生产手册中的独立鉴权回滚提交，记录实际发布版本及验收结果。 [生产 Widget 路由](https://github.com/groupher/groupher/blob/2ace87572/packages/route-contract/src/index.ts#L214-L223) · [生产 Widget loader](https://github.com/groupher/groupher/blob/2ace87572/frontend/widget/src/loader/install.ts#L62-L64)
3. **预置服务端与 API Worker。** 在 Phoenix 接入凭据分流、独立执行策略和用量统计，在 API Worker 接入路由、来源证明和限流。在各产品代理加上清理凭据前的社区 Token 拒绝逻辑。同步更新 Auth、Assets Hub、Import、Press、SDK 对非 2xx 的处理及 Dev Gateway 路由合同与测试。用候选版本验证新链路、来源证明和调用方的错误映射，并确认现有调用仍可执行。 [路由合同](../../packages/route-contract/src/index.ts) · [Edge 转发](../../infra/edge-router/src/index.ts) · [Dev Gateway](../../infra/dev-gateway/README.md)
4. **接管 API 域名。** 先确认 `groupher.com` zone、目标 Worker 和独立 Fly 回源均可用。Custom Domain 会接管整个主机，发布前盘点 `/health`、`/graphiql` 和 MCP 上游路径。如果当前记录是 CNAME，Cloudflare 要求先移除它，再创建 Custom Domain。把两个操作安排在同一切换窗口，事先备好原记录及恢复步骤。API Worker 的 `prestage` 和 `attach` 使用相同的完整发布 SHA。创建后验证 DNS 与边缘证书生效，再实测同 zone Worker 的 `fetch()`、原有路径及新社区 Token 入口。 [Cloudflare Custom Domains](https://developers.cloudflare.com/workers/configuration/routing/custom-domains/)
5. **切换第三方入口。** 在生产验收通过后发布新地址并退役根域旧社区 Token 路由、对应 Phoenix 旧入口及旧路径 WAF 规则。更新 [Auth 接入指南](../auth/README.md) 和 [部署入口](../deploy/README.md)。[SDK 用户 Token 示例](../../backend/api/sdk/README.md) 继续使用其用户凭据。最后检查旧入口、生产限流和用量统计。

## 回滚顺序

接管后如果同 zone 调用失败、正常身份被限流、有效社区 Token 或 Widget 因来源证明失败，或发现凭据越权，立即停止推进。每一步按已经切换的范围恢复。

1. **单独处理限流故障。** 若只有新 WAF IP 规则误拦，先启用并验证 Worker IP 限流，确认 IP 层开始工作后再撤回新 WAF IP 规则。复核第三方的 IP、Token 两层限流和产品请求。发生越权时，立即关闭新社区 Token 分支。若风险来自其他身份的分流，同时停止受影响流量进入有故障的分支。
2. **先恢复 Phoenix 鉴权。** 如果回归来自凭据优先级、Bearer 验证、CSRF 或执行策略，先恢复已记录的 Phoenix 稳定版本，再恢复相关流量。按照生产手册中的鉴权专用 SHA 恢复。若 Custom Domain 已接管，先解除绑定并恢复 API DNS/TLS，确认新社区入口无法通过来源校验，再恢复旧鉴权及必要的旧入口和 WAF，协调已迁移客户端切回旧地址。保留展开后的 Observer schema。验证普通 GraphQL、旧 Token 路由及来源校验，并确认 Widget 实际在用的路径可由该版本处理。
3. **恢复原 API 入口。** 若 API 域名接管需要回滚，解除 API Worker Custom Domain，按基线恢复 API DNS 和 Fly TLS。确认域名恢复解析且证书可用，再跑一条登录 SSR 和一条服务 OAuth 业务请求。根域 Edge 继续使用已验证的独立 Fly 回源。
4. **按依赖恢复旧第三方链路。** 如果旧入口已经退出，确认 Phoenix 的旧 Token 路由与来源校验已恢复，再恢复根域 Edge 的旧路由、来源证明注入及旧 WAF 规则。验证旧入口的有效 Token、限流和直连 Fly 的 `403` 后，再把对外接入说明恢复到旧地址。
5. **恢复受影响的 Widget 安装。** 优先使用已验证支持新 Widget 路径的 Phoenix 稳定版本。若使用的回滚版本需要恢复旧路径，先恢复接收已发布 loader 请求的 Worker 和 Phoenix 路径及来源证明，再发布恢复旧路径的 loader。用真实安装验证外观读取、预检和执行。

## 验收

- 在新地址分别使用 SDK 用户 Bearer、服务 OAuth 和 Dash 签发的社区 Token，确认各自命中正确管线。覆盖重复凭据、社区 Token 与 Cookie 同时出现、无效社区 Token 与有效 Cookie 同时出现。对 Community、Landing、Dash、Apply 的同源入口分别发送社区 Token 加有效 Cookie，断言代理直接返回 `403`，普通会话请求仍可执行。
- 验证社区范围、字段授权、撤销、非 POST 和 HTTP Batch 拒绝。分别检查普通和社区 Token 的复杂度预算。检查响应、日志和指标中没有完整 Token 或凭据请求的敏感 GraphQL 变量。
- 同一来源 IP 下分别压到按 Token、按 IP 的额度。按 IP 用例使用多枚 Token，以区分两层拦截。第三方请求收到 `429`，同一 IP 的 Dash 会话、SSR 和内部服务仍能正常调用。
- 在隔离环境中分别模拟可信客户端 IP 缺失、IP 限流 binding 不可用（前两项仅适用于 Worker 承担 IP 层时）和 Token 限流 binding 不可用。每种故障下，用有效社区 Token 发起 POST，确认 Worker 返回 `503` 并记录对应运维事件，请求未回源且社区用量不增加。同期验证会话、匿名、服务 OAuth 和 SDK 用户 Bearer 请求仍可正常执行。
- 在额度内提交格式正确但未签发的 Token，确认返回 `401`，且任何社区的第三方用量都未增加。用有效社区 Token 直连 Fly，确认缺少来源证明时返回 `403`。
- 从 Community、Dash 和 Apply 验证 SSR，以及产品浏览器交互和 CSRF。复核 API 回源、MCP OAuth discovery 和 Widget 跨站链路。
- 对 Auth、Assets Hub、Import、Press 和 SDK 分别验证正常响应及适用的错误映射。无效 Bearer 在入口返回 HTTP `401`，已认证但被入口拒绝访问时返回 HTTP `403`。字段级 scope 不足时，断言调用方即使收到 HTTP `200` 也能识别 GraphQL `errors[].extensions.code` 中的权限错误。仅对服务 OAuth 调用链模拟 JWKS 不可用，确认调用方保留 HTTP `503` 和对应依赖错误码。
- 用有效社区 Token 分别发送成功请求、越权请求、HTTP Batch 和超复杂度查询，按可信请求 ID、非空凭据 ID 和 `community_ids` 成员关系复核用量，证明每个 HTTP 请求各增加一次。Batch 的执行归属为空，继续从原始用量行计数。使用 Worker 请求 ID 或 Cloudflare Security Events 对照记录，确认 Edge `429` 和认证失败均不增加社区用量。若生产走 WAF，回读匹配条件、计数条件和实际响应码。
- 在切换演练中复核 DNS 记录与证书，演练域名接管失败和 Phoenix 鉴权回归两个场景。恢复后分别验证普通 GraphQL、旧社区 Token 和 Widget。正式退出后验证旧 `/api/graphql` 无法继续执行社区 Token 请求。

## 问答

### 为什么不用 `api.groupher.com/api/graphql`？

`api.groupher.com` 已经说明这是 API，`/graphql` 说明协议。旧的两个路径用来进入不同的认证管线。统一后由凭据决定走哪套认证和权限规则，一个地址就够了。

### SSR 和内部服务为什么也能走这个地址？

SSR 带来的是当前用户的会话，服务带来的是自己的 OAuth 凭据。Phoenix 按凭据确定身份和权限。API Worker 通过 Custom Domain 接收这些请求，再回源 Fly。业务调用方只配置统一 API 地址。

### Community 和 Dash 自己的浏览器也要改地址吗？

浏览器继续请求当前站点下的 `/graphql`。例如打开 Dash 页面后点一个筛选器，请求发给 `dash.groupher.com/graphql`。Dash 服务端渲染页面时取数据，才直接请求 `api.groupher.com/graphql`。如果把社区 Token 发给产品域名，即使带着有效 Cookie，产品代理也会直接拒绝。正常的同源请求沿用现有 Cookie 和 CSRF 机制。

### 共用地址以后，Dash 的请求会算成第三方用量吗？

Dash 的请求实际经过 API 域名时，会计入域名总流量。只有 Phoenix 验证通过的社区 Token 请求才计入第三方用量。验证通过后，每个 HTTP 请求计一次，即使随后因为越权、Batch 或超复杂度被拒绝。第三方限流只检查社区 Token 请求。

### 判断第三方、限流和记账分别是谁做的？

Cloudflare 根据 Bearer 凭据的 `grp_` 前缀选择限流分支。Phoenix 验证完整 Token、判断权限，并把用量归到对应社区和凭据。如果请求同时带来 Cookie，API 域名只按 Bearer 处理，Token 无效就拒绝请求。

### 有人自己拼一个 `grp_` Token 会怎样？

可以拼出形状一样的字符串。带前缀的请求会进入 IP 限流，格式正确时还占用这串凭据自己的摘要额度。若请求通过两层边缘限流，Phoenix 验证失败后返回 `401`，社区用量不会增加。这个摘要额度独立于其他 Token，共用出口的请求仍共享 IP 额度。

### 服务调用收到 `401`、`403` 或 `503` 时怎么区分？

`401` 表示凭据有问题，`403` 表示入口拒绝访问或已认证的服务权限不足，`503` 表示验证依赖或入口暂不可用。调用方要保留上游状态和错误码，才能分别处理。字段级权限错误继续按 GraphQL 错误合同处理。

### DNS 切回 Fly 能修复鉴权回归吗？

DNS 切换只改变请求到达的入口。若问题在 Phoenix 的凭据分流或执行策略，先恢复稳定的 Phoenix 行为，再恢复相关流量。复验要同时覆盖普通 GraphQL、旧社区 Token 和 Widget。
