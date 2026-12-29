# 从 seed 业务调用到产品 MCP

> 以下实施记录和文件路径对应专项提交 `39e7c00b2`。后续目录及字段调整见[模块指南](../README.md#目录与职责)。

剩余实施步骤、验收命令和发布边界见[五个只读工具的交付清单](remaining-work.md)。

MCP 手动凭据与 OAuth 授权按 `source` 隔离。客户端断开和 Dash 业务撤销的生效范围见[授权合同](../authorization.md#远程-oauth-撤销)。

> 状态：第一批已完成，第二批本地只读链路已验收（2026-12-12），第三批已接入本地 OAuth、Auth 委托和 Phoenix 源站策略，生产托管配置已准备，实际切换及真实多节点传播待验。模块入口见 [Groupher 产品 MCP](../README.md)。

## 第一批 · 建立 TS SDK，迁移 seed

1. 将 `packages/content-publisher` 和包名 `@groupher/content-publisher` 统一改为 `packages/publisher`、`@groupher/publisher`。独立提交目录、导入、workspace 依赖、构建配置、lockfile 与文档引用的更名。HTTP 路由沿用 `/api/content/publish`，发布契约沿用 `@groupher/contracts/content-publish`。
2. 将 `backend/api/sdk` 显式加入 [pnpm workspace](../../../pnpm-workspace.yaml)，建立 `@groupher/api-sdk`。正式操作继续由 `gql/` 维护，与[现有 codegen 输入](../../../codegen.ts)共用。SDK 构建产物携带执行所需的正式操作；`dev/gql/` 与本地私钥仅供 Dev Hub 使用。
3. 迁移下表的正式请求。宿主提供 endpoint、每次调用的凭据与请求实现，工具参数不能覆盖这些配置；SDK 负责类型化变量、业务结果和后端错误码。seed 继续处理 alias、run、prepare/result、清理与未确认结果恢复。

| SDK 能力                                                     | seed 保留的职责                                   |
| ------------------------------------------------------------ | ------------------------------------------------- |
| 当前用户、工作副本查询                                       | 核对测试账号身份、选取场景所需的默认工作副本      |
| 创建社区、申请归档、邀请管理员、接受邀请、替换权限、移除成员 | 将别名和操作 key 解析成业务变量，记录本轮资源归属 |
| 向 Publisher 提交文章草稿、发布、评论和回复命令              | 选择 Portless CA 或 CI loopback，维护本轮命令状态 |

以管理员邀请为例，保留 `sdk.prepare → 正式 mutation → sdk.result` 的 seed 流程。只把中间请求迁到 SDK，调用方可直接取得正式 mutation 结果。发布请求则复用 Publisher 的用户委托和正文转换流程。[GraphQL 调用](../../../local/dev-hub/src/server/seed/graphql.ts) · [Publisher 调用](../../../local/dev-hub/src/server/seed/publisher.ts)

**验收**：以 `files` 限定打包范围、`exports` 限定公开入口；检查实际 tarball 清单排除 `dev/gql/`，从 checkout 外安装该 tarball 并执行正式请求。运行受影响的 [seed 测试](../../../local/dev-hub/src/server/seed/__test__)，按 [seed 手册](../../../backend/api/dev/seed/README.md)验证邀请、草稿、发布、评论与回复。核对 CLI JSON 输出、身份不匹配、同一操作重试与待确认结果恢复。验证同一 SDK 方法能使用宿主指定的 endpoint 和凭据，且不同调用的身份互不串用。检查改名后各消费包可解析新的 Publisher 包名。

## 第二批 · 本地产品 MCP

在 `backend/mcp` 建立 TS workspace，通过 stdio 接入本地 MCP 客户端。首批工具为 `current_user` 和 `community_analysis_overview`，后续在同一 manifest 上扩展到 `community_analysis_pages`、`community_analysis_sources`、`community_analysis_traffic` 五个只读工具，用来验证参数维度、结果形状和固定查询的共性。工具接收业务参数；MCP 从调用上下文取得凭据，将业务错误映射为客户端可理解的结果。实现复用第一批确定的 endpoint、凭据和错误约定，但固定只读查询由 MCP 专用客户端直接发往 `/mcp/graphql`，不调用公开 SDK 的业务方法；MCP 凭据和仅 MCP 使用的查询不进入 `@groupher/api-sdk` 的公开能力面。

本批仅面向本地或隔离测试环境，验收时确认公网未开放专用路由。本批同步增加 Phoenix 专用 `/mcp/graphql` pipeline，以及统一的 `Credential`/`CredentialGrant` 创建、查询、修改、轮换和撤销入口；旧的 `api_tokens`/`mcp_authorizations` 表和专用字段已删除。专用入口只接受 `type: MCP` 的 credential，从同一份已验证 credential 设置 `context.cur_user` 和携带 `credential`/`grants` 的 `context.actor`；Passport 先按请求社区命中 grant，再判定用户当前权限。即使使用本地 stdio，产品工具也走专用入口。

**验收**

- 从 Dash 管理页逐项执行[管理入口准入矩阵](../authorization.md#管理入口准入矩阵)，覆盖统一管理字段、Lord 交接、密钥展示与存储、管理审计和独立轮换。
- 验证[固定查询投影](../authorization.md#固定查询投影)：分别拒绝额外分析子字段、第二个根字段、别名、片段和同文档双 operation。携带甲的有效 MCP 凭据，分别附上乙的有效、过期和无效 cookie，均按甲的身份与授权执行；另测 credential 有值但请求社区没有 grant、或 credential 类型不是 MCP 时拒绝。
- 通过管理入口签发授权，本地客户端读取本人的身份摘要和授权社区的分析数据。直接请求额外身份字段、同 action 的未开放分析字段或管理员邀请 mutation，均须拒绝。核对 `credential_audit_events`/`credential_request_events` 可按 request ID 关联且不含凭据。
- 执行[四组授权验收](../authorization.md#第二批授权验收)：正常读取、同一有权用户改用空能力授权、用户撤权且授权仍有效、授权过期或撤销且用户仍有权。前两组同时验证 Passport 单测和实际请求；空能力授权通过管理入口签发，身份摘要应成功。另测跨社区读取被拒绝。绕过工具列表直接调用受限工具或未开放字段时也应被拒绝。
- API credential 访问 `/mcp/graphql`、MCP credential 访问 `/api/graphql` 均被拒绝。仅带浏览器会话、现有服务委托或伪造渠道头的请求均不能取得 MCP 身份。让同一用户持有两枚独立凭据（API 与 MCP），修改 grant 或撤销其中一枚后，验证另一枚仍能按自己的 grant 调用。

## 第二批实施记录

- **统一凭据模型**：`backend/api/priv/repo/migrations/20261211000000_create_credentials.exs` 建 `account.credentials`、`credential_grants`、`credential_audit_events`、`credential_request_events`，在同一 up 中删除旧凭据表。旧 secret 全部失效，API/MCP 凭据全部重签。down 为 forward-only，恢复使用迁移前备份。旧 API 样本已完成本地切换及备份恢复。来源迁移和独立旧 MCP 模型的验证范围见迁移证据（专项提交 `docs/migrations/evidence/mcp-credentials/2026-12-12.md`）。`Accounts.Credentials` 负责 verify、create、add/update/revoke grant、rotate、revoke 和分页；`Auth.Actor` 统一为 `credential` + `grants`，`CMS.Passport.token_permits?` 按请求社区命中 grant 并校验 `Catalog.requirements`。
- **Phoenix 入口**：`backend/api/lib/groupher_server_web/mcp_graphql_context.ex` 只从 `Authorization: Bearer mcp_...` 验证 `type: MCP` 的 credential，设置 `cur_user`、`actor.credential` 和 `actor.grants`；`mcp_graphql/operation.ex` 在 resolver 前比对固定 AST，拒绝别名、片段、额外子字段、额外根字段和多 operation。`/api/graphql` 使用同一套 `type: API` 校验，API/MCP 凭据不能串用。
- **管理面**：`frontend/core/unit/DsbThread/ThirdPart/Credentials` 是统一组件，`ApiTokens`/`Mcp` 只固定 `type`；GraphQL 根字段为 `credentialCommunities`、`credentialGrantOptions`、`pagedCredentials`、`createCredential`、`addCredentialGrant`、`updateCredentialGrant`、`revokeCredentialGrant`、`rotateCredential`、`revokeCredential`。owner 始终可撤销自己的 credential，轮换仅对 active credential；update/add 要求 owner 仍是该社区 Lord；非 owner Lord 只能看/撤销本社区 grant。支持零 grant 身份凭据和空 permissions grant。
- **TS 服务**：`backend/mcp` 的 `manifest.ts` 是工具定义单一入口，提供 `current_user`、`community_analysis_overview`、`community_analysis_pages`、`community_analysis_sources`、`community_analysis_traffic` 五个只读工具；`server.ts` 按 manifest 注册，`tools.ts` 按 manifest 分发。只接受 `GROUPHER_ENDPOINT` 和 `GROUPHER_MCP_TOKEN`；endpoint 必须是 API/Phoenix host 的 `/mcp/graphql`，不能指向 Dash host（Dash 的 `/mcp/graphql` 会返回页面 HTML）。
- **固定查询**：五个 MCP 文档在 Phoenix `operation.ex` 与 TS `manifest.ts` 各登记一次；字段顺序是投影的一部分，修改时必须同步。固定查询不接受额外分析子字段、第二个根字段、别名、片段或同文档双 operation。
- **验证（2026-12-11）**：旧模型阶段已在 `cred-e2e-145646` 社区通过 Dash 浏览器签发 MCP credential，并用 API host 验证空能力 identity、空能力分析 403 和带 `analysis.web.read` 的固定查询；统一 Credential/Grant 切换后，`mix test` 3327 passed、45 skipped、1 excluded，`credentials_test.exs`/`mcp_operation_test.exs`/`context_service_auth_test.exs` 合计 22/22，`pnpm --filter @groupher/mcp-server test` 12/12、build 通过，`frontend-core`/`frontend-dash` type-check 与 `pnpm run docs:check` 通过；统一模型下的浏览器 UI 与 stdio E2E 在本次记录时尚未执行。
- **限制**：本批不包含 MCP 限流、允许/拒绝名单和公网 `/mcp` 入口；不包含 Publisher 写工具；五个固定查询在 TS 与 Phoenix 各登记一次；Dash 仍保留 API/MCP 两个入口但共用组件；Lord 交接已补并发测试；最终本地联调见下文。SQL 计划已核对：verify 使用 `credentials_secret_digest_index`，grant 使用 `(credential_id, community_id)` 索引；列表已加 `(type,id)`/`(user_id,id)`/`(issuer_id,id)` 索引，但空表下规划器仍可能选择 seq scan，需要在有数据的副本上复测。

**P1 复验（2026-12-12）**。定向测试覆盖单条 grant 等待 credential 锁期间失去 Lord 身份，以及持有成员锁时交接等待提交。隔离 Dash 的 `/home/third-part/mcp-authorizations` 已验证两种取消、保存、刷新路径：混合 grant 只剩锁定项，纯分析 grant 变为空。两枚凭据均可读取身份，原分析查询均以 `4353` 拒绝。隔离 Phoenix 关闭时直连返回 503，显式开启后通过 TS manifest 的五个 handler 实际调用。带旧凭据数据的切换及备份恢复仍待演练。

### 最终本地链路验收（2026-12-12）

- 基线 `1a6037c8f`。通过隔离 Dev Hub 的 Dash 在 `/home/third-part/mcp-authorizations` 签发专用 MCP 凭据。使用 MCP SDK 的 stdio 客户端连接真实 TS 服务，发现并调用五个工具。随后在 Dash 撤销凭据，确认使用原凭据的身份调用失败。
- 用户撤权通过真实 Phoenix 路由与隔离测试库验证。保留有效凭据及其 `analysis.web.read` grant，取消签发人的 Lord 身份和社区权限，独立断言 Passport 已失权。原凭据的分析请求返回 `4353`，身份查询仍返回原用户。该验收不依赖 TS 工具列表过滤。凭据集成测试 24 项通过。

### 审查 P2 及回归入口

1. 首次认证没有本节点采样记录时立即尝试更新 `last_used_at`。数据库按五分钟窗口条件更新，成功执行 SQL 后才推进本节点的采样时间。认证失败不采样。
2. API/MCP 的请求事件使用服务端已登记的 action 和实际命中的 grant。根字段结束时记录字段判定，进入字段前的拒绝由入口记录。请求事件写入失败记录错误日志，管理操作继续在事务内写审计。事件口径（专项提交 `docs/auth/credential-grant-model.md`）
3. Dash 根据当前页下一次到期时间调度刷新，同时到期的凭据共用一次刷新。到达时已经过期的 ACTIVE 快照在本地校正标签和操作，同一快照再次到达不会触发刷新。创建、轮换、撤销继续使该账户和类型的列表失效。可控时钟及组件测试在 `frontend/core/unit/DsbThread/ThirdPart/Credentials`。
4. 跨端合同由 Phoenix 的 `mcp_manifest_contract_test.exs` 验证，输入来自真实 TS manifest 和 handler，覆盖五个工具以及 pages、sources 的各个维度。执行命令见 MCP README（专项提交 `backend/mcp/README.md`）。

## 第三批 · 远程托管与渠道治理

本地 OAuth、登录后同意、Auth 委托与 Phoenix 的只读链路已通过隔离验收，生产入口保持关闭。下一阶段按[任务与验收矩阵](remote-hosting.md#下阶段任务)执行。首次登录回跳、首个实际客户端和本地并发撤销已有验证记录。后续验收 Edge 转发、跨节点 KV 传播与多副本额度。生产切换前的迁移与恢复先在本地隔离 PostgreSQL 演练。

写入幂等、Publisher 委托与社区内容读取能力随各自工具另排。

实施交接见[分批任务说明](agent-handoff.md)。
