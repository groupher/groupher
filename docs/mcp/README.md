# Groupher 产品 MCP

> 状态：in-progress
>
> 当前实施工作区已接入五个只读工具、托管 HTTP Worker、OAuth，以及 MCP Insights 首版。隔离环境通过 Worker、Auth、Phoenix 写入与平台查询链路验收，主 Dev Hub 浏览器验证了权限隔离及 Findings → Trace。生产采集默认关闭，生产发布待验收。 [远程托管路线图](roadmap/remote-hosting.md) · [首版验收记录](../migrations/evidence/observer-passport/mcp-insights.md)

Groupher MCP 的目标是让 Codex 等客户端发现产品工具，并以当前用户身份调用 Groupher 业务能力。工具覆盖范围由产品用例决定，可以跨越 CMS、社区和用户等模块。模型选择工具并填写参数，MCP 服务负责工具描述、输入校验、调用身份和结果呈现，业务授权与状态变更由已有后端入口执行。

## 目录与职责

| 任务                   | 实现位置                                                                                                                | 合同与验收                                                                                                                |
| ---------------------- | ----------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| 新增工具或修改返回字段 | `backend/mcp/src/manifest.ts`、`server.ts`、`tools.ts`、`client.ts`，同步 Phoenix 的 `groupher_server_web/mcp_graphql/` | [五个工具与固定投影](authorization.md#固定查询投影)                                                                       |
| 签发、撤销与鉴权       | `backend/api/lib/groupher_server/accounts/`、`auth/`，Web 入口 `mcp_graphql_context.ex`                                 | [授权与执行](authorization.md#授权与执行)                                                                                 |
| 本地接入与远程发布     | `backend/mcp/src/index.ts`、`worker.ts`、`http.ts`、`oauth.ts`                                                          | [SDK 与 MCP 实施记录](roadmap/sdk-and-mcp.md) · [托管](roadmap/remote-hosting.md) · [交付清单](roadmap/remaining-work.md) |
| 排查 MCP 调用          | 平台 Dash `/mcp-insights` 默认进入 Findings，再下钻到 Traces                                                            | [平台路由](../../frontend/dash/src/routes/mcp-insights.tsx) · [MCP Insights](roadmap/insights.md)                         |

### 模块归属

Phoenix 下的路径以 `backend/api/lib/groupher_server/` 为根。工具注册、参数校验与调用摘要采集归 TS 服务。 [跨模块重构计划](../migrations/observer-passport.md)

- `accounts/` 管理 Credential、Grant 和管理审计。`auth/` 构造可信 actor，独立 `passport/` 判断 Scope 与权限上限，资源可写性由所属领域 Gate 和 Lifecycle 决定。
- `observer/mcp/` 管理托管调用、Traces、反馈留存和产品关联，`observer/credential_access/` 记录凭据访问，`observer/findings/` 管理检测、处置、版本复查和证据。Dash `/mcp-insights` 提供 Findings、Overview、Traces、Feedback 和 Tools。 [Observer Facade](../../backend/api/lib/groupher_server/observer.ex) · [F 批验收](../migrations/evidence/observer-passport/mcp-insights-followup.md)
- 托管端启用反馈时，成功的 Overview 和 Pages 调用可返回 24 小时有效的 `callRef`，仅同一 OAuth 授权能用它提交 `missing_capability`。原业务结果和 Agent 自报反馈分别展示。平台 `mcp.insights.read` 可读，`mcp.insights.manage` 在读取权限之上增加处置和产品关联。提交产品关联时还要满足目标社区的 CMS Gate。 [反馈与版本复查](roadmap/insights.md#phase-2--解释使用困难)
- `analysis/` 提供社区流量等业务数据。调用 `community_analysis_overview` 时，Analysis 返回流量指标，Observer 记录工具执行结果。社区凭据管理与平台 Insights 分别鉴权。

## 接入设计

`backend/mcp` 的 TypeScript 服务已实现，在 `backend/api/sdk` 建立 `@groupher/api-sdk` 由第一批 seed 迁移使用。本地 stdio 和远程 HTTP 入口共用工具定义与处理函数。客户端凭据通过调用上下文传递。MCP 复用第一批确定的 endpoint、凭据和错误约定，但固定只读查询由 MCP 专用客户端直接发往 `/mcp/graphql`，不调用公开 SDK 的业务方法；这样 MCP 凭据和仅 MCP 使用的查询不会进入 SDK 的公开能力面。

```text
远程 MCP 客户端 → /mcp ─┐
本地 MCP 客户端 → stdio ┴→ backend/mcp → 固定查询客户端 → Phoenix /mcp/graphql
直接 API 客户端 ─────────────────────────────────────────→ Phoenix /api/graphql
普通网页 ─────────────────────────────────────────────────→ Phoenix /graphql
```

目前可复用的集成点是[正式 GraphQL 操作](../../backend/api/sdk/gql/README.md)和[内容发布入口](../architecture/content-publisher.md)。例如，现有 seed 发邀请时先根据 run 和别名准备业务变量，再携带用户 Bearer 调用管理员邀请 mutation，最后读取本轮结果。专项分支的 seed 已通过 SDK 执行 mutation；测试账本归 Dev Hub，MCP 暂不开放管理员邀请，第二批 MCP 已通过分析查询验证授权。[现有 seed 调用](../../local/dev-hub/src/server/seed/graphql.ts)

## 渠道入口与 Passport

网页、开放 API 和 MCP 各走独立的 Phoenix pipeline，共用 GraphQL schema。开放 API 与 MCP 统一使用 Credential/Grant。凭据标识用户，Grant 携带社区能力上限，Passport 同时校验目标社区和用户当前权限。 [现有路由](../../backend/api/lib/groupher_server_web/router.ex) · [API token 准入](../../backend/api/lib/groupher_server_web/api_token_context.ex) · [MCP 入口边界](../migrations/community-api-tokens.md#mcp-入口的现行边界)

| 入口                                      | 职责                                                                                                                                                                                                      |
| ----------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| TS 服务的 `/mcp`                          | 对客户端提供 MCP 协议，验证调用身份，处理工具发现和调用。列出五个固定工具；每次执行工具时重新检查准入，再由固定查询客户端发起请求。                                                                       |
| Phoenix 的 `/mcp/graphql`                 | 供 MCP 服务执行正式 GraphQL 操作。本地接受专用 MCP 凭据，远程验证绑定凭据的 `mcp:query` 委托，由同一份授权设置 cur_user 与受限 actor。校验完整的固定查询投影及变量，再进入共享 schema、Passport 和 Gate。 |
| Phoenix 的 `/mcp/authorization`           | 以 `mcp:lifecycle` 只读检查 OAuth 业务授权。                                                                                                                                                              |
| Phoenix 的 `/mcp/authorization/issue`     | 以 `mcp:issue` 和同用户浏览器会话签发 OAuth 业务授权。                                                                                                                                                    |
| Phoenix 的 `/api/graphql`                 | 验证直接 API 的 token 与来源，使用 API 自己的字段开放标记、授权记录及入口策略。                                                                                                                           |
| Phoenix 的 `/internal/observer/mcp-calls` | 以独立的 `mcp:observe` 服务令牌接收白名单调用摘要，重投按调用 ID 去重。                                                                                                                                   |

MCP 与 API 复用 Passport action。每条渠道独立声明开放的字段和对应 action，社区分别勾选 MCP 授权与 API token 可用的能力。社区能力调用同时满足渠道开放、凭据有效且社区匹配、该授权勾选了所需能力、用户当前拥有对应 Passport 权限。Gate 继续按实际资源执行范围和生命周期检查。第二批以已有的 `analysis.web.read` 验证权限交集；管理员邀请默认拒绝。工具映射、身份摘要和撤销规则见[MCP 授权与字段准入合同](authorization.md)。撤销 MCP 授权只影响该份授权。远程只读工具使用绑定 MCP 凭据的专用委托，Publisher 写入委托另行验收；渠道身份必须来自可验证凭据，客户端自报的来源头不能作为授权依据。

Dash 的「API」标签沿用 `/$community/third-part/api-tokens`。MCP 页分卡片展示手动凭据和 OAuth 授权，展开可查看权限。点击「创建手动凭据」打开弹窗，关闭前复制一次性明文。列表和授权选项加载失败时可单独重试。创建、轮换或撤销结果不确定时，先刷新核对状态，避免重复提交。 [凭据组件](../../frontend/core/unit/DsbThread/ThirdPart/Credentials/index.tsx) · [交互回归](../../frontend/core/unit/DsbThread/ThirdPart/Credentials/index.test.tsx)

隔离验收覆盖签发、授权查询、调整 Grant 和撤销。社区 Lord 通过 Dash 的 `/$community/third-part/mcp-authorizations` 管理授权。四个社区分析查询（概览、页面、来源、UTC 流量热力）受 `analysis.web.read` 约束，身份摘要允许零 Grant。每次 OAuth 同意建立独立授权，Dash 调整社区 Grant 后，已连接客户端在下一次调用时使用最新权限。工具定义集中在 `backend/mcp/src/manifest.ts`，Phoenix 固定操作清单与其文档同步。 [撤销合同](authorization.md#远程-oauth-撤销) · [管理入口准入矩阵](authorization.md#管理入口准入矩阵)

## 平台 MCP Insights

具备全局 `mcp.insights.read` 的用户可进入 Dash 的 `/mcp-insights`。例如 Pages 在参数校验时拒绝 `REFERRER`，托管 Worker 仍为这条工具调用提交脱敏摘要。参数错误检测器按工具、字段和错误码汇总，管理员通过 Findings 的证据打开对应 Trace。Trace 保留原检测时间窗和入库截止点；未到达 Phoenix 时，后端请求 ID 和未确认的身份字段留空。 [HTTP 采集](../../backend/mcp/src/http.ts) · [检测与证据](../../backend/api/test/groupher_server/observer/mcp_findings_test.exs)

读取 `mcpFinding` 后，将返回的 `snapshotToken` 传给 `mcpFindingEvidence`。若两次请求之间发生检测写回或人工处置，Dash 收到 `finding_snapshot_stale` 后清除分页并刷新一次。Trace 链接使用证据页返回的窗口、截止点与实际发布版本。 [证据查询](../../backend/api/lib/groupher_server/observer/findings/mcp_query.ex) · [页面](../../frontend/dash/src/features/mcp-insights/FindingDetail.tsx)

Feedback 页按调用窗口和工具汇总反馈率，使用同一入库截止点统计重复提交去重后的反馈调用数与已签发反馈引用的成功调用数。有效期内仍可反馈，新反馈在后续快照可见。原窗口可以继续翻阅。 [反馈聚合测试](../../backend/api/test/groupher_server_web/mcp_observer_test.exs)

生产采集开关 `MCP_INSIGHTS_ENABLED` 默认为关闭。启用时，Worker 通过独立 audience `phoenix:mcp-observer` 和 scope `mcp:observe` 提交摘要。采集失败保留原工具结果。 [Worker 部署配置](../../backend/mcp/README.md#生产配置准备) · [隔离环境端到端测试](../../backend/api/test/groupher_server_web/mcp_oauth_e2e_test.exs)

## 本地运行

```bash
# Phoenix 由 Dev Hub 托管；先启动对应 checkout 的运行时
pnpm devhub up

# 构建并启动 stdio MCP
pnpm --filter @groupher/mcp-server build
GROUPHER_ENDPOINT=https://<community>.localhost/mcp/graphql \
GROUPHER_MCP_TOKEN=mcp_... \
pnpm --filter @groupher/mcp-server start
```

`GROUPHER_ENDPOINT` 可以只写站点 origin，服务会补 `/mcp/graphql`；带路径时，若路径未以 `/mcp/graphql` 结尾，服务会在路径后追加该后缀。凭据从 Dash 管理页一次性复制，服务只从环境变量读取，不读浏览器 cookie，也不回退 `/graphql` 或 `/api/graphql`。

验证命令：

```bash
pnpm --filter @groupher/mcp-server test
cd backend/api && mix test test/groupher_server_web/credentials_test.exs test/groupher_server_web/mcp_operation_test.exs test/groupher_server_web/context_service_auth_test.exs
pnpm --filter @groupher/frontend-core type-check
pnpm --filter @groupher/frontend-dash type-check
```

Insights 定向检查在 `backend/api` 运行 `mix test test/groupher_server_web/mcp_observer_test.exs test/groupher_server_web/mcp_oauth_e2e_test.exs test/groupher_server/observer/mcp_findings_test.exs`，覆盖内部采集准入、真实 OAuth 到 Trace、平台权限及固定检测样本。 [验收记录](../migrations/evidence/observer-passport/mcp-insights.md)

## 限流与允许、拒绝名单

- **限流**。直接 API 在自己的入口按 API 策略计数；第三批由 Phoenix 对经 `/mcp/graphql` 的业务请求按 MCP 策略计数。计数键包含渠道及策略选定的主体，例如 API token 或 MCP 授权 ID，社区额度也按渠道分桶。正常 MCP 请求从专用后端入口进入，避免再次扣减直接 API 额度。业务已有的跨渠道总量限制仍在业务层执行。
- **名单与开关**。分别为 API 和 MCP 保存渠道开关、允许名单和拒绝名单。可按社区或凭据标识匹配；MCP 对工具的限制再映射到后端字段。渠道关闭或命中拒绝名单即拒绝；启用允许名单时须命中才能继续。通过名单后仍执行凭据与 Passport 校验。具体配置载体在托管阶段确定。
- **发布链路**。后续开放文章或评论工具时，Publisher 的服务委托须保留原始 MCP 渠道、用户、社区与授权上限，并由后端验证。该链路的隔离验收随发布工具交付。

[分批落地方案](roadmap/sdk-and-mcp.md)列出 seed 迁移、Publisher 改名、本地产品工具和远程托管的交付条件。CMS 领域内部边界见[多入口与领域用例设计](../architecture/cms-multi-entry-boundary.md)。

生产准备见 [Worker 发布手册](../../backend/mcp/README.md#生产配置准备)，渠道治理见[源站共享额度](authorization.md#源站共享额度)。
