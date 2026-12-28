# @groupher/mcp-server

Groupher 产品 MCP 的本地 stdio 入口。宿主通过配置提供 API 地址和 MCP 凭据，MCP 只调用专用 `/mcp/graphql` 固定查询，不读取浏览器 cookie，也不回退到 `/graphql` 或 `/api/graphql`。

## 配置

在指定本地或隔离环境的 Phoenix 服务设置 `MCP_GRAPHQL_ENABLED=true` 并重启 Phoenix。Dev Hub 可通过 Phoenix 的本地配置设置该值。关闭时源站返回 HTTP 503（`MCP unavailable`）；生产环境默认关闭，`seed_prod` 始终关闭。

| 变量                 | 必填 | 说明                                                                     |
| -------------------- | ---- | ------------------------------------------------------------------------ |
| `GROUPHER_ENDPOINT`  | 是   | Groupher API 地址。可以带或不带 `/mcp/graphql`；未带时自动拼接。         |
| `GROUPHER_MCP_TOKEN` | 是   | 在社区 Workspace「设置 / 集成 / MCP」中签发的 MCP 凭据，明文只显示一次。 |

```bash
GROUPHER_ENDPOINT=http://127.0.0.1:4000 \
GROUPHER_MCP_TOKEN=mcp_xxx \
pnpm --filter @groupher/mcp-server start
```

## 工具

`src/registry.ts` 将 MCP 工具元数据与 Phoenix 生成的固定文档和权限标识绑定。注册器使用 `src/manifest.ts` 派生的直接工具视图，执行与监控按能力名读取 Registry。修改清单后，在 `backend/api` 运行 `mix mcp.export_operations` 更新 `src/operations.generated.ts`，可用 `mix mcp.export_operations --check` 只读检查。MCP 继续维护工具输入和结果校验、变量映射以及展示配置。

- `current_user`：返回 `{ "login": "..." }`，身份只来自 MCP 凭据。
- `list_authorized_communities` 返回 `{ communities: [{ slug, title, capabilities }] }`。不接受参数。仅身份授权返回空列表。每次读取都复核当前凭据的 Grant 和用户权限。
- `community_analysis_overview`：参数 `community`、可选 `days`，返回社区分析概览。
- `community_analysis_pages`：参数 `community`、可选 `days`、`dimension`（`PATH` / `ENTRY` / `EXIT` / `TITLE` / `QUERY`），返回页面维度分解。
- `community_analysis_sources`：参数 `community`、可选 `days`、`dimension`（`REFERRER` / `CHANNEL` / `DOMAIN`），返回来源维度分解。
- `community_analysis_traffic`：参数 `community`、可选 `days`，返回 UTC 星期几 × 小时的流量热力数据。

`current_user` 只做身份摘要；四个社区分析工具都只需要 `analysis.web.read`，且 `community` 必须命中当前凭据的一条社区 grant。`days` 省略时默认 7，显式传入只接受 1 到 90 的整数。MCP 服务使用 stdio 传输，日志只写 stderr；不要把凭据放进命令行参数或日志。

## 跨端合同测试

从 `backend/api` 运行 `mix test test/groupher_server_web/mcp_manifest_contract_test.exs`。需要该 checkout 的测试库、Mix 依赖和 `@groupher/mcp-server` 的 pnpm 依赖。ExUnit 签发并验证隔离的 MCP 凭据，调用 TS handler 收集其发送给客户端的 document 和 variables，再交给 Phoenix 的 `Operation.validate/2`。测试核对工具名与服务端操作的一一对应，同时验证改名和投影变化会被拒绝。

## HTTP 传输接入

`src/http.ts` 提供第三批的无状态 Streamable HTTP handler。宿主负责验证签发给 MCP 资源的访问令牌，为每次调用提供已经绑定用户的 GraphQL 客户端。运行 `pnpm --filter @groupher/mcp-server test` 可用两个 MCP SDK 客户端复验工具发现、调用和凭据隔离。远程授权、实际托管入口和渠道治理见[远程托管路线图](../../docs/mcp/roadmap/remote-hosting.md)。

令牌端点依赖 `MCP_TOKENS` 绑定和 `McpTokens` 导出类，见 [Cloudflare 配置](cloudflare.config.ts)。同一公开客户端的换码、刷新和撤销在同一 Durable Object 内排队。客户端使用表单中的唯一 `client_id`。工具调用和不同客户端的令牌请求可以并行。重新授权同一客户端会创建独立业务授权。换码遇到 KV 部分写入失败后，授权码可能失效，此时需重新同意。

本地 OAuth 验收使用 `@cloudflare/workers-oauth-provider` 和 Miniflare 的本地 KV。执行 `pnpm --filter @groupher/mcp-server test:oauth` 可验证 Provider 刷新、撤销和 Auth 委托交换。在 `backend/api` 执行 `mix test test/groupher_server_web/mcp_oauth_e2e_test.exs` 会使用隔离测试库和测试 runner 的临时 Phoenix 监听，串联同意、真实 Credential/Grant、委托验签，以及移除 grant 和撤销凭据后的源站行为。Codex CLI 的预注册回调与联调进度见[远程托管路线图](../../docs/mcp/roadmap/remote-hosting.md)。

`src/worker.ts` 接受本地 `OAUTH_KV`、`MCP_AUTH_SIGN_IN_URL`、`MCP_RESOURCE`、`PHOENIX_BROWSER_GRAPHQL`、`PHOENIX_MCP_GRAPHQL`、`SERVICE_AUTH_TOKEN_ENDPOINT` 和 MCP 专用服务客户端配置。Worker 使用 `MCP_PROOF_PRIVATE_JWK` 签署短时授权证明；Auth 配置对应公钥 `MCP_OAUTH_PROOF_JWK` 与签发者 `MCP_OAUTH_PROOF_ISSUER`，仅允许已注册的 MCP 服务向 `phoenix:mcp-graphql` 换取委托。密钥与服务凭据由环境注入。

`MCP_AUTH_SIGN_IN_URL` 指定受信任 Auth 宿主的 `/api/auth/signin`。Auth 的共享 Cookie 域须覆盖 MCP 宿主，Auth 的回跳策略须接受该宿主的 `/authorize/resume`。

使用原生 Provider 管理客户端连接。断开或授权码重放不撤销 Phoenix 业务凭据。要收回业务权限，在 Workspace 撤销凭据或社区 grant。Auth 服务客户端需配置 `mcp:issue`、`mcp:lifecycle`、`mcp:query`。迁移后重启 Auth、Phoenix 和 Worker，旧 MCP 凭据重签并重新同意。升级 Provider 时复跑以上两组测试，核对[撤销边界](../../docs/mcp/authorization.md#远程-oauth-撤销)。

### Dev Hub 托管

1. 在当前 checkout 运行 `pnpm portless:setup`，由 Portless 设置该环境的 MCP HTTPS 域名。macOS 上的 hosts 更新需要在交互终端确认。缺少 MCP 域名时，Dev Hub 和其他服务仍可运行。
2. 通过 Dev Hub 将本地 Phoenix 的 `MCP_GRAPHQL_ENABLED` 设为 `true` 后重启 Phoenix，再运行 `pnpm devhub start mcp`。用 `pnpm devhub url mcp` 取得客户端使用的完整资源 URL。Worker 的 KV 按 checkout 保存。Dev Hub 分别给 Worker 和 Auth 注入签名私钥与验证公钥。
3. 用 `pnpm devhub mcp register 'Codex CLI' '<完整 loopback 回调 URI>'` 预注册客户端。该命令核对当前 Hub 归属，并通过 Worker 的本地受保护入口写入 KV。Codex 的回调 ID 算法和客户端命令见[远程托管路线图](../../docs/mcp/roadmap/remote-hosting.md#首个客户端与后续交付入口)。

托管本地 Cloudflare 配置启用 Insights 采集。具备 `mcp.insights.read` 的账号可以在 Workspace `/mcp-insights` 查看实测调用。Findings 每 15 分钟计算一次。 [Dev Hub 链路验收](../../docs/migrations/evidence/observer-passport/mcp-insights.md#dev-hub-整链验收)

托管本地配置同时开启 `MCP_INSIGHTS_FEEDBACK_ENABLED`。成功的 Overview 和 Pages 支持可选 `intent`（`view`、`compare`、`inspect`），并返回绑定当前 OAuth 授权的 `callRef`。Agent 可以在 24 小时内提交一次 `missing_capability`。当摘要尚未入库时，原引用可稍后重试。同一调用和类别重复提交返回已有结果，反馈调用本身不计入工具调用统计。 [F 批验收](../../docs/migrations/evidence/observer-passport/mcp-insights-followup.md)

使用真实 GitHub 登录时，在 Groupher Local 开发 OAuth App 追加当前环境 Auth 的完整 `/api/auth/callback/github`，并关闭该 URI 的通配匹配。Dev Hub Auth 注入同一开发客户端的 `AUTH_GITHUB_ID` 和 `AUTH_GITHUB_SECRET`。首次注册使用 Community 的用户名表单，提交后回到原 MCP 授权流程。详见 [Auth 的本地 OAuth 验证](../auth/README.md#local-oauth-verification)。

同意页从当前 Phoenix 会话读取可授权社区。没有担任社区 Lord 的账号可以完成 GitHub 登录，同意页会说明 MCP 签发条件并提供取消操作。已有社区 Lord 可以选择仅本人身份摘要，或再授予所选社区的只读分析。

## 生产配置准备

入口为 `src/worker.ts`，Worker 名称为 `groupher-mcp`，由 Edge Router Service Binding 调用。关闭 workers.dev 与预览地址。Cloudflare 配置根据部署环境验证并生成生产绑定。

| 环境变量                                              | 值                                                                                                                                  |
| ----------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| `MCP_RESOURCE`                                        | MCP 专用 HTTPS 主机的根地址。OAuth issuer 使用 origin，资源 metadata 和令牌 audience 使用带根路径 `/` 的 URL。                      |
| `MCP_AUTH_SIGN_IN_URL`                                | Auth 的 HTTPS `/api/auth/signin`。登录 Cookie 适用于产品共用域，精确回跳允许 `MCP_RESOURCE` 主机的 `/authorize/resume`。            |
| `PHOENIX_BROWSER_GRAPHQL`、`PHOENIX_MCP_GRAPHQL`      | Phoenix 的 `/graphql` 与 `/mcp/graphql`。委托资源表登记后者的完整 URL 与 `phoenix:mcp-graphql` audience。                           |
| `SERVICE_AUTH_TOKEN_ENDPOINT`                         | Auth 的 HTTPS `/oauth2/token`。                                                                                                     |
| `SERVICE_AUTH_CLIENT_ID`                              | 专用服务客户端，`serviceName=mcp`。OAuth 使用 `mcp:issue`、`mcp:lifecycle` 与 `mcp:query`，启用 Insights 后额外授予 `mcp:observe`。 |
| `MCP_INSIGHTS_ENABLED`、`MCP_RELEASE`                 | 采集默认关闭。设置为 `true` 后，托管端按工具调用提交白名单摘要。可选 release 标识写入证据。                                         |
| `MCP_INSIGHTS_FEEDBACK_ENABLED`                       | 反馈默认关闭。启用反馈需要同时启用 Insights。发放引用和校验主体使用分别派生的密钥，现有证明密钥轮换后原引用失效。                   |
| `MCP_OAUTH_KV_ID`                                     | 部署环境分配的独立 KV namespace。生成器绑定为 `OAUTH_KV`，并附带 `MCP_TOKENS` 和 `McpTokens` SQLite 类迁移。                        |
| `MCP_PROOF_PRIVATE_JWK`、`SERVICE_AUTH_CLIENT_SECRET` | 通过 Worker secrets 注入。Auth 的 `MCP_OAUTH_PROOF_JWK` 用对应公钥，`MCP_OAUTH_PROOF_ISSUER` 用 MCP origin。                        |

启用 Insights 前，在 Auth 资源表登记 Phoenix 的完整 `/internal/monitor/mcp-calls` URL 和 `phoenix:mcp-monitor` audience。Worker 使用当前 MCP 服务凭据取得 `mcp:observe` 服务令牌，异步提交摘要。调用结果仍通过原有 MCP 请求返回，采集失败时 Worker 只记录批次失败数。 [采集合同和证据范围](../../docs/mcp/roadmap/insights.md#在哪里记录) · [隔离环境后端验收](../../docs/migrations/evidence/observer-passport/mcp-insights.md)

[Manifest](src/manifest.ts) 的 `resultSchema` 声明各工具的最小有效结果。固定操作返回后，[工具处理器](src/tools.ts) 先核对根字段和业务数据，再映射结果。当前身份要求有效会话和登录名，概览要求统计范围及摘要，页面和来源要求条目数组，流量要求时区及热力图单元数组。空数组表示有效的空结果。概览允许 `partial`，明确的 `unavailable` 计入分析不可用。根字段缺失、为 null 或结构不符合约定时，Worker 记录 `unknown` 和 `upstream_invalid_response`，省略 `upstream_result`，跳过反馈引用签发。新增工具需在同一 Manifest 条目中声明结果校验，并添加[托管调用回归](src/insights.test.ts)。

收到上游响应头后，Worker 仍需读取并验证响应正文。等待超时、正文中断和不可解析响应记作 `unknown`，省略 `upstream_result` 并保留可验证的请求标识。已读到有效 GraphQL 错误时按执行结果分类。上游已确认结果后发生响应构造失败时，保留 `upstream_result` 并记录交付阶段失败。

新增工具时，在 [Manifest](src/manifest.ts) 注册工具并运行 `pnpm --filter @groupher/mcp-server generate:tools`。命令同步更新 [Workspace 工具合同](../../packages/contracts/mcp/tools.contract.json) 和 [Phoenix 入库合同](../api/priv/mcp-call-contract.json)。新工具可直接采集调用标识、结果等基本事实。只有显式声明的 `summaryFields` 才会采集并校验诊断字段。Worker 测试在行为验证前检查两个生成物与 Manifest 一致。

从 `backend/mcp` 运行以下命令。执行时，离线验收使用专用占位域名和占位 KV ID。

```bash
pnpm run deploy:dry-run
```

离线预注册使用与运行 Worker 相同的 Provider API 和独立本地 KV。保存已审批的公共客户端 manifest，再使用临时输出文件生成更新，成功后替换。相同名称与精确回调重复生成时保持 client ID。名称或回调冲突返回失败。登记 Codex 回调前，按[客户端接入说明](../../docs/mcp/roadmap/remote-hosting.md#首个客户端与后续交付入口)计算完整路径。

```bash
node scripts/prepare-client.mjs 'Codex CLI' "$approved_callback" > "$mcp_client_manifest"
node scripts/prepare-client.mjs 'Second client' "$second_callback" "$mcp_client_manifest" > "$next_manifest"
```

生产执行需先核对现有客户端和 KV 变更清单，审批后由发布方将 manifest 导入专用 KV，然后向各客户端提供对应 ID。

### 发布顺序与回退

1. 先完成备份恢复、迁移版本核对和凭据重签通知。Phoenix 默认保持 `MCP_GRAPHQL_ENABLED=false`，`seed_prod` 保持关闭。
2. 构建 Auth Worker 时同时注入 `MCP_RESOURCE=https://mcp.groupher.com` 与 `PHOENIX_MCP_GRAPHQL=https://api.groupher.com/mcp/graphql`。通过 Auth 的 `SERVICE_AUTH_CLIENTS_JSON_MCP` 独立 secret 配置专用客户端与三个 scope，给 `MCP_OAUTH_PROOF_JWK` 注入对应公钥。为 Phoenix 配置 `SERVICE_AUTH_ISSUER`、`SERVICE_AUTH_JWKS_URL`，核对登录 Cookie 域和精确回跳。
3. 验证 Worker 构建及绑定，再发布使用根路径合同的版本。核对专用 KV、Durable Object 类迁移与预注册 manifest。
4. 更新 Edge Service Binding，按下文启用受限验收。先验证 Phoenix 关闭，再开启 Phoenix 并验收授权和工具。验收通过后将 Edge 切换到公开模式。
5. 监控换码与刷新错误、401/403/429/503、实际 SQL 时延、额度锁等待及凭据审计，使用请求 ID 在 Edge、Auth 和 Phoenix 间关联。故障时将 Edge 切回 `MCP_ACCESS=disabled` 并关闭 Phoenix 开关，回退应用版本，根据备份恢复演练单独决策数据回退。

真实资源、客户端登录、跨节点 KV 传播和生产流量验证由发布验收执行。短时查询委托单份最多 20 秒。

### 受限验收与 Auth 限流

两个发布 Edge Router 的 workflow 均从 GitHub 的 `press-production` 环境读取 `MCP_RESOURCE`、`MCP_ACCESS` 和 `MCP_ALLOWED_IPS`。将 `MCP_RESOURCE` 设为 `https://mcp.groupher.com`。默认模式是 `disabled`，已登记的 MCP 路由返回 503。受限验收设置 `MCP_ACCESS=restricted`，并把浏览器和客户端的固定出口 IP 以逗号分隔填入 `MCP_ALLOWED_IPS`，使用 Cloudflare 实际提供的 IP 文本格式。Edge 以 Worker Route 收到的 `CF-Connecting-IP` 判定，名单外和缺少来源 IP 的请求返回 403。公开发布设置 `MCP_ACCESS=public`。

1. 从允许及未允许的出口分别请求 discovery。允许出口应取得 metadata，未允许出口应收到 403。从允许出口使用已登记客户端发起 OAuth，并确认 Phoenix 开关关闭时签发不可用。
2. 开启 Phoenix 后，用相同出口验收换码、刷新、六个工具、Workspace 撤销和跨节点 Provider 断开。从未允许的出口复验同意、回跳、令牌和工具请求均被阻止。
3. 用合成账号和受控请求流验证 Auth 生产 Service Token 额度。记录同一 MCP 服务客户端的签发、生命周期检查与查询总量，逐步升至每 60 秒 10 次附近，观测 Auth 日志中的 429、`Retry-After` 和 MCP 工具错误里的等待时间。等窗口结束后确认工具恢复。对照请求 ID 区分 Auth 共享额度和 Phoenix 凭据额度，并以预期首发流量复核余量。通过后再切公开模式。

两个 Edge 发布入口在受限及公开模式运行 Auth 定向测试，核对生产额度和 `/oauth2/token` 的共享限流键、429 和 `Retry-After`。`pnpm --filter @groupher/mcp-server test:oauth` 验证 MCP 工具错误透传 Auth 的重试等待时间。

### Codex CLI 回归

`pnpm --filter @groupher/mcp-server test:codex` 使用本机 Codex CLI，也接受 `MCP_CODEX_BINARY` 指定路径。runner 启动短期本机回环 fixture，使用独立的 Codex 配置及 OAuth KV。它通过真实 CLI 的 `mcp login --no-browser` 完成已预注册的 PKCE 登录，再让 App Server 调用全部六个工具。同一 runner 也以独立预注册记录验证官方 MCP JavaScript SDK 客户端的 discovery、PKCE 换码和六个工具。fixture 使用合成身份，并在退出时清理配置和令牌。真实身份提供方、Workspace 浏览器与生产部署验收另见交付清单。

设置 `MCP_CODEX_BROWSER=1` 可以在同一 runner 中通过本机 Chrome 验证同意页。浏览器测试使用单独预注册的回环客户端，验证取消、再次打开和明确同意。

### 独立投递健康与诊断出口

启用 Insights 后，在工具进入 SDK 前登记 pending；实际摘要写入确认后才推进覆盖前沿。更早 pending 或失败会阻挡后续成功；容量丢失、未知完成和时钟倒退保持 unverified。投递失败只输出独立 console 诊断，不改变工具结果、不重试工具。

`MCP_INSIGHTS_ENDPOINT` 可指定独立摘要 POST 的绝对 URL，默认使用 `PHOENIX_MCP_GRAPHQL` 同源的 `/internal/monitor/mcp-calls`。该配置仅影响诊断 resource 与投递，不改变工具委托、lifecycle 和业务 GraphQL。URL 禁止 userinfo/query/fragment；远程要求 HTTPS，HTTP 仅允许 loopback（含 `.localhost`）用于本地受管验收。Auth 的 resource 表仍要求完整 URL 精确匹配。无效 URL 拒绝配置；有效但未获授权的诊断出口会使投递未确认，不能假装采集成功。

`GET /_internal/monitor/producer-health` 独立使用 `SERVICE_AUTH_ISSUER`、`SERVICE_AUTH_JWKS_URL` 验证 RS256 服务身份：`typ=service_access+jwt`、`aud=mcp:monitor-health`、`scope=mcp:health:read`、`sub=service:phoenix`，拒绝 delegation 与浏览器 Origin。Phoenix 通过自己的服务客户端读取，不获取 MCP 客户端 secret。

该证明是 isolate 内的有界状态。只有显式受管单 Worker 拓扑可用于环境覆盖判断；生产多 isolate 未证明完整拓扑时仍为 unknown。重启产生新 producer_id 和覆盖起点，不能证明旧失败自行恢复或重启前历史完整。健康接口中的内部计数只供服务校验，社区侧只接收覆盖时间与资格。
