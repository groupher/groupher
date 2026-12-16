# 第三批 · 远程 MCP 托管与渠道治理

> 以下实施记录和文件路径对应专项提交 `39e7c00b2`。后续目录及字段调整见[模块指南](../README.md#目录与职责)。

剩余实施步骤、验收命令和发布边界见[五个只读工具的交付清单](remaining-work.md)。

> 状态：隔离环境已验收 GitHub、Codex CLI、Provider、Auth 委托、Phoenix 和源站策略；生产托管配置与 PostgreSQL 共享额度已实现，生产发布和跨节点验收待执行。沿用[分批方案](sdk-and-mcp.md#第三批--远程托管与渠道治理)的只读工具范围。

## 远程身份与请求路径

远程客户端连接 MCP 专用主机的根路径 `/`。宿主验证客户端登录结果，复用 stdio 的工具定义和固定查询。Phoenix 的 `/mcp/graphql` 继续从可信凭据构造用户和受限 actor。远程请求必须同时能追溯到当前用户、MCP 授权及请求社区，授权变更在下一次调用生效。入口开放前明确客户端登录和 Phoenix 委托凭据的签发者、受众、有效期及撤销检查。MCP 专用委托绑定 Credential，Phoenix 每次按实际社区重新检查 grant 和用户权限。生产开关维持关闭，直至完成远程验收。

### 本地传输证据与接入条件

`backend/mcp/src/http.ts` 已实现无状态 Streamable HTTP handler。它复用五个工具。`oauth.ts` 校验 Origin，由原生资源服务器验证面向 MCP 资源的 access token。授权结果是绑定到该调用者的 GraphQL 客户端。该客户端向 Phoenix 发送独立的受限凭据，远程 access token 仅在 MCP 入口使用。两个真实 MCP SDK 客户端的测试覆盖并行发现、调用与凭据隔离，上游响应由测试替身提供。

现有 Auth 负责网页登录，远程授权使用[独立 OAuth Provider](../../auth/oauth.md)。本地 Worker 使用预注册公开客户端及独立的 Phoenix 委托。生产路由保持关闭。

## 策略执行与计数

Phoenix 对经 `/mcp/graphql` 执行的业务请求实施 MCP 开关、允许名单、拒绝名单和额度。拒绝优先；通过名单后继续检查 Passport。计数主体使用经过验证的 credential 或 community grant，通过 PostgreSQL 原子写入共享固定窗口计数。每次准入的业务请求只扣一次 MCP 额度；协议入口若增加连接保护，独立计数。直接 API 保留独立额度。对拒绝、失败和客户端重试分别定义扣额口径以及 `429`、`Retry-After` 对外语义。Edge 转发须能关联 request ID，直连 Phoenix 仍须经过同一策略。

## 下阶段任务

| 顺序 | 任务                                         | 交付与验收                                                                                                                                                                                                                                                                                                        |
| ---- | -------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1    | 补浏览器首次登录与回跳                       | 从无登录会话的客户端请求进入现有 Auth 登录，回到原 OAuth 同意流程。回跳目的地使用服务端登记或校验后的本地目标，续接原授权事务并保持一次性和浏览器绑定。覆盖已有会话、登录取消、过期或重复回跳、企图覆盖目标地址和切换账号。                                                                                       |
| 2    | 接首个真实第三方客户端                       | 先核实该客户端的注册方式和回调要求，再选预注册、客户端元数据或动态注册中所需的一项。用真实客户端验收发现、首次登录、同意、五个工具、过期后重新授权，以及两个账号权限隔离。原生客户端联调依赖步骤 1，注册能力核对可先并行。                                                                                        |
| 3    | 贯通 OAuth 撤销、刷新与 Phoenix 授权生命周期 | 确定 OAuth 同意、Provider grant 与 Phoenix credential 的稳定关联。验证有效 refresh token 撤销与刷新串行完成后连接无法继续刷新或再次交换；从 Groupher 撤销或移除 grant 后，Phoenix 拒绝旧委托；用户撤权后剩余权限按 Passport 判定。明确对已签发短时委托的失效边界，不把令牌自然过期记成即时撤销。可与步骤 1 并行。 |
| 4    | 完成托管配置、Edge 转发和共享额度            | 接入受管 MCP Worker 及其授权端点，确认运行时签发者、资源 URL、凭据配置和请求 ID 贯通。用本地或隔离的多副本场景验证共享计数、允许名单、拒绝优先、源站直连一致性、双向渠道配额隔离与 `429` / `Retry-After`。步骤 4 的配置和测试可独立准备，开放远程入口以前三步通过为前置。                                         |
| 5    | 生产切换前演练                               | 先用本地 PostgreSQL 构造带旧凭据的隔离数据库，实测旧凭据失效、新凭据重签及备份恢复。生产切换须另行授权。默认不连接线上 Neon、不创建 Neon 分支。                                                                                                                                                                   |

下阶段交付仍限于五个只读工具。写入工具、Publisher 委托和新增内容读取能力按各自产品范围另排。

### 首次登录回跳实施单

- 修改 `backend/mcp/src/oauth.ts` 与 Worker 配置。未登录的 `GET /authorize` 先验证 OAuth 请求与 PKCE S256，再保存由 Provider 管理的浏览器绑定事务，通过配置的 Auth 登录地址跳转。回跳固定为 MCP 同源 `/authorize/resume?state=…`，参数只携带事务句柄。
- 回跳时消费事务，重新读取 Phoenix 验证的浏览器会话。成功后进入同意页，授权属于同意时的账号。缺失、过期、已消费或浏览器不匹配的事务拒绝。登录未完成时，通过原已验证的客户端回调返回 `access_denied`。
- 先运行 `pnpm --filter @groupher/mcp-server test:oauth` 验证真实 Provider 的回跳及拒绝路径，再从 `backend/api` 运行 `mix test test/groupher_server_web/mcp_oauth_e2e_test.exs`，核对 Phoenix 登录会话、两个账号、同意、工具调用和撤销。真实第三方客户端联调时再走一遍实际身份提供方登录页。两项测试均在本地运行。

### 首个客户端与后续交付入口

| 任务               | 实施入口                                                                                                                                                                                                                                                                                                                              | 交付证据                                                                                                                                   |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| Codex CLI 本地接入 | Dev Hub 托管入口（专项提交 `backend/mcp/README.md`）已登记。完成该 checkout 的 HTTPS hosts 初始化后，按下方规则计算回调 URI，通过 `pnpm devhub mcp register` 预注册客户端，再在独立验收配置中运行 `codex mcp add groupher-local --url <mcp-url> --oauth-client-id <client-id>`。需要恢复授权时运行 `codex mcp login groupher-local`。 | 使用实际身份提供方完成首次登录，根据实际客户端记录五个工具、重新授权和两个账号的权限隔离。                                                 |
| 授权生命周期       | Provider 原生管理连接，Phoenix 独立管理业务授权。签发、刷新时检查 Phoenix。                                                                                                                                                                                                                                                           | 本地测试覆盖同一客户端的刷新与断开并发、换码部分写入失败、断开连接、授权码重放、Dash 撤销、过期、移除 grant 和在途委托。跨节点传播待验收。 |
| 托管和治理         | 使用已登记的 Worker、Edge 路由（专项提交 `infra/edge-router/README.md` 的「MCP 专用入口」）与 [Phoenix 共享配额](../authorization.md#源站共享额度)。                                                                                                                                                                                  | 两个本地实例分别请求同一 grant，观察共享额度、`429`、名单拒绝和 API 独立性。逐条保留协议错误与源站证据。                                   |
| 切换演练           | 使用 `db-migration-rehearsal` 流程，在本地 PostgreSQL 的可丢弃数据库构造旧凭据和备份，再运行实际迁移。                                                                                                                                                                                                                                | 核对旧凭据失效、重签可用、原备份恢复结果及清理。                                                                                           |

Codex CLI 通过受保护资源的 metadata 自动发送 `resource`。当前版本同时设置 `--oauth-resource` 会重复发送该参数，Provider 将拒绝请求。

Codex 命令参考见[官方 MCP 使用说明](https://learn.chatgpt.com/docs/extend/mcp?surface=cli)。

Codex CLI `0.177.1` 配合当前 Provider 时会在 loopback 回调路径追加按完整 MCP URL 计算的 ID。使用固定端口验收时，将 Codex 的 `mcp_oauth_callback_port` 设为 `8610`，`mcp_oauth_callback_url` 设为 `http://127.0.0.1:8610/callback`，而 Provider 登记 `http://127.0.0.1:8610/callback/<callback-id>`。使用与 `--url` 一致的完整根地址（经 URL 解析后带 `/`）计算 ID。更换端口、资源入口或客户端版本时重新确认实际回调。 [Codex 回调实现](https://github.com/openai/codex/blob/main/codex-rs/rmcp-client/src/oauth_callback.rs)

```bash
node -e 'const url = new URL(process.argv[1]); url.hash = ""; console.log(require("node:crypto").createHash("sha256").update(url.href).digest().subarray(0, 9).toString("base64url"))' '<mcp-url>'
```

## 推荐部署边界

- **Provider 与资源服务**。授权服务器放在独立的 MCP Worker 宿主，建议与 `backend/mcp` 的 HTTP 入口同源部署。Provider 管理 metadata、授权码、token、刷新和撤销，Worker 资源端处理根路径 `/`。早期选型已完成，专项实现与版本见下方本地验收记录。Edge 只转发请求。现有 `backend/auth` 继续负责浏览器登录及签发服务身份 JWT；Phoenix 保有用户、Credential/Grant 与 Passport 判定权。Provider 的协议状态使用其隔离存储，不增加线上 Neon 资源。
- **首批客户端预注册**。环境配置列出已验证的客户端 ID 及精确回调地址。原生 CLI 的 HTTP loopback 允许端口变化，主机与路径须匹配登记值。公网回调使用精确登记的 HTTPS 地址。授权请求要求单个非空 `state` 和唯一的完整 `resource`，重复参数拒绝。公共客户端走 authorization code + PKCE S256。验证回调、`state`、PKCE、一次性授权码以及 OAuth `resource`，目标资源固定为部署配置里的完整根 URL（包含尾部 `/`）。通过现有网站登录后进入明确的同意步骤。先验收两个已知客户端；动态注册和客户端自托管 metadata 文档另排。
- **同意与 grant**。同意记录绑定用户、预注册客户端、MCP 资源与 Phoenix 的 MCP credential ID。可选择的社区及能力由 Phoenix 按当前权限校验；可沿用仅身份摘要的空权限语义。OAuth scope 用于渠道能力上限，Phoenix 保持社区 grant 和当前用户权限的最终判定。外部 access token 的受众只包含 MCP 资源。每次调用分别核对连接和业务授权。

## Phoenix 委托契约

建议让现有 Auth 继续签发服务访问 JWT。MCP 宿主以独立服务身份调用专用的内部交换入口，提交由受信任 Provider 签署的短时授权证明。交换入口核对 Provider 签名、MCP 资源、客户端、授权记录和用户关联，在该服务身份的允许范围内签发独立委托凭据。服务身份 JWT 与用户委托证明分开验证。

- 专用委托是用途限定的短时签名凭据，使用 `aud=phoenix:mcp-graphql` 和明确的 MCP 查询 scope。包含稳定用户主体、Phoenix credential ID、OAuth 授权 ID、客户端 ID、签发者及有效期；由受信任签发者从已验证记录生成。请求体或来源头不能指定用户、grant 或权限集合。
- Phoenix 的 `/mcp/graphql` 验证查询委托后，核对 MCP 凭据的 OAUTH 来源、用户、客户端和授权 ID，加载当前 grants 并执行 Passport。Dash 撤销在下一次源站鉴权生效。Provider 断开连接不改变 Phoenix 状态，详见[撤销边界](../authorization.md#远程-oauth-撤销)。
- 外部 access token、API token、裸服务 JWT、错误受众和缺少 grant 的委托分别验收。先用本地签发者和隔离库证明关联成立，再接入真实 Provider。核对两种令牌没有串用，MCP 专用入口继续执行渠道名单和额度。

参考：[MCP Authorization](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization) · [Cloudflare OAuth Provider](https://github.com/cloudflare/workers-oauth-provider) · [现有服务身份与委托](../../auth/service-delegation.md)

## 已通过的本地验收

- 首次登录回跳已实现。Auth.js 测试验证实际登录表单保留回跳 URL，Worker 和隔离 Phoenix 测试覆盖登录回跳、取消、错误浏览器、重复回跳、覆盖外部目的地和同意前换账号。隔离测试在回跳时提供真实 Phoenix 会话。
- 使用 Codex CLI `0.177.1` 对 loopback 上的真实 Provider 和本地 KV 完成发现、预注册回调、S256、同意和令牌交换。浏览器会话与 GraphQL 使用本地 fixture。用 Codex 获取的令牌调用 `tools/list` 得到五个工具，调用 `current_user` 得到 fixture 用户。实际身份提供方的受管验收见下一条。
- Dev Hub 托管的 MCP Worker 已通过规范 HTTPS 域名启动。Codex CLI 使用实际 Auth 登录页、一次性回跳、真实 Phoenix 测试账号和托管 KV 完成授权。使用同一 CLI 的 App Server 发现并调用五个工具，全部成功。已使用 Groupher Local 开发 OAuth App 的独立精确回调完成真实 GitHub 登录。在隔离 seed 社区 `mcp-github-acceptance` 选择分析授权后，Codex CLI 换码成功，Codex App Server 逐项调用身份摘要、分析概览、页面、来源和流量，5 项均成功。Linux DO 的真实登录仍待验收。
- 托管验收发现协议初始化和工具发现消耗了 Auth 的委托发行额度。现在仅实际业务查询请求委托。委托发行返回 429 时，工具错误提示限流并保留可用的重试等待时间。
- 本地 Provider 撤销 refresh token 后旧连接不能刷新或调用，已发查询委托仍可在有效期内使用。Phoenix 撤销整枚凭据后旧委托失败，刷新返回 `invalid_grant`。移除社区 grant 后该社区分析被拒绝，身份摘要仍可用。

- Provider 已使用 1.4.2，预注册通过服务端 helper，未配置公开注册入口。同意使用库的浏览器绑定和一次性 handle。已登录用户由 Phoenix 的浏览器 Session 验证，社区候选项使用管理查询，签发走专用 `POST /mcp/authorization/issue`。
- MCP 宿主每次调用以 ES256 签署短时授权证明，使用已登记的服务客户端向 Auth 的 `/oauth2/token` 交换。Auth 用独立 Provider 公钥验证，签发最多 20 秒且不超过原证明有效期的 `service_access+jwt`。Phoenix 仅在专用路由接受它，凭据绑定采用现有的稳定用户主体（不对浏览器暴露用户数据库 ID），在每次请求重新读取 grants。
- 基线 `a60cfaa71`。隔离测试串联真实 Provider、本地 KV、Auth 签发逻辑和 Phoenix GraphQL。分析授权账号在本地回跳后调用五个工具；仅身份账号不能读分析；撤销前者后，后者仍可读取身份。Phoenix 51 项、Auth 8 项、MCP 15 项回归通过。
- 源站策略复用 [PostgreSQL 共享额度](../authorization.md#源站共享额度)。Edge 路由、Worker binding 与离线生产配置见 Worker 发布手册（专项提交 `backend/mcp/README.md`）。真实生产入口与跨节点传播仍待验。
