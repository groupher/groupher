# 五个只读工具的交付清单

> 以下实施记录和文件路径对应专项提交 `39e7c00b2`。后续目录及字段调整见[模块指南](../README.md#目录与职责)。

本文是[远程托管路线图](remote-hosting.md)的执行计划。当前实现以[授权合同](../authorization.md)为准。共享额度、Edge 路由和生产配置的实现已落地，按下列清单核对测试证据及生产待验项。每批记录基准 SHA、涉及文件、命令、结果及尚缺证据，完成后把实际行为写回对应模块 README。

专项基线之后的额度表前缀、凭据字段与审计切换按[跨模块迁移计划](../../migrations/observer-passport.md)独立验收。

## 1. 本地迁移与完整链路

先核对 worktree、改动归属与 Dev Hub 实例。按 [GrStack](../../../.agents/skills/grstack/SKILL.md) 检查本地依赖，再按[数据库演练流程](../../../.agents/skills/db-migration-rehearsal/SKILL.md)操作。清除外部连接覆盖，确认实际 Repo 目标为本机临时 PostgreSQL。记录本轮创建的数据库及备份路径，清理范围限于这些资源。

| 场景     | 操作与判据                                                                                                                                                                          |
| -------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 空库     | 从零运行全部迁移，再次 migrate 应无待执行项。核对四张凭据表、来源约束、唯一索引、旧表删除及最终迁移版本。                                                                           |
| 旧表切换 | 在另一库迁移到 20261211000000 前一版，构造可认证的旧 API 和 MCP 样本，先验证成功，再备份。执行统一模型迁移后，两种旧 secret 均失效。                                                |
| 来源切换 | 在统一模型上重签 API 和 MCP，再执行 20261212000000 及后续迁移。该阶段新 API 仍可用，旧 MCP 失效。重签 MANUAL 和重新同意 OAUTH 后核对空权限、分析权限、跨类型拒绝和 OAuth 禁止轮换。 |
| 恢复     | 将备份恢复到第三个临时库，核对迁移版本、样本 ID、行数和原认证行为。forward-only 迁移以恢复备份验证回退能力。                                                                        |

按 [Dev Hub 指南](../../architecture/dev-hub-local-environment.md) 启动隔离环境。使用临时本地测试身份，经真实 Auth HTTP 服务的 /oauth2/token 完成签发、查询和续期。用脱敏请求 ID 串联 Worker、Auth、Phoenix 的请求与审计，记录 HTTP 状态和最终业务结果。已有 Worker 测试（专项提交 `backend/mcp/test/oauth-local.cjs`） 与 Phoenix 测试（专项提交 `backend/api/test/groupher_server_web/mcp_oauth_e2e_test.exs`） 作为回归基线，独立进程另留证据。

浏览器在 home 社区验证同意、取消、重复授权、授权编号与时间、后续增减 grant、过期和撤销。确认 OAuth 卡片显示业务授权状态，手动卡片可轮换。断开后重连生成独立记录。截图放在 .playwright/，裁去回调参数和敏感信息。核对本批暂存差异后按职责分批提交。

## 2. Edge、Worker 与共享额度

现行运行合同见 Edge 路由（专项提交 `infra/edge-router/README.md` 的「MCP 专用入口」）、Worker 生产配置（专项提交 `backend/mcp/README.md`）与[源站共享额度](../authorization.md#源站共享额度)。

### 路由和运行时

1. 在 [route-contract](../../../packages/route-contract/package.json) 声明 MCP 专用 host、精确路径与方法，在 [Edge Router](../../../infra/edge-router/README.md) 通过 Worker Service Binding 转发。以环境提供的 MCP_RESOURCE 完整 URL 为准，资源路径 /mcp，授权服务器同源。沿用独立 Auth 登录域。增加主站、API、Auth 与 MCP 同名路径隔离测试。
2. 对照 OAuth 入口（专项提交 `backend/mcp/src/oauth.ts`） 和真实 discovery 响应建立下表。让测试逐个请求 metadata 中声明的端点，覆盖错误 host、未知路径、错误方法和缺失 binding。

| 路径                                                                               | 处理                                                                                                  |
| ---------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| /.well-known/oauth-protected-resource/mcp、/.well-known/oauth-authorization-server | GET，核对 resource、issuer 和各端点的公开 URL                                                         |
| /authorize、/authorize/resume                                                      | 授权 GET、同意 POST 和回跳 GET 按 Worker 合同转发，保留浏览器会话、Origin、Location 与多条 Set-Cookie |
| /oauth/token、metadata 中的 revocation_endpoint                                    | POST，保留表单，Provider 公布为同一路由。继续按 client_id 进入 McpTokens                              |
| /mcp                                                                               | 按现有无状态 HTTP handler 处理方法、协议头、认证挑战及流式响应，验证初始化、发现和调用                |
| /mcp/graphql、/mcp/authorization、/mcp/authorization/issue、本地注册与 fixture     | MCP 公共 host 拒绝，前者通过配置的 Phoenix 地址单独验收                                               |

3. Edge 使用可信请求 ID，清理伪造内部头。Worker 到 Auth 和 Phoenix 的子请求可追溯至同一调用。禁止记录 token、Cookie、完整回跳 URL 或表单。按路径传递必要凭据，跳转交给浏览器。保留 WWW-Authenticate、Cache-Control、Retry-After、状态和响应体，禁止缓存授权及工具响应。测试 API_TOKEN_RATE_LIMITER 只处理直接 API。
4. 参照本地配置（专项提交 `backend/mcp/wrangler.local.jsonc`）准备独立生产配置，入口为 worker.ts（专项提交 `backend/mcp/src/worker.ts`），绑定隔离 OAUTH_KV、MCP_TOKENS 和 McpTokens 类迁移。用部署环境注入真实资源 ID。按 Env 列出资源 URL、登录 URL、两个 Phoenix URL、Auth token endpoint、服务客户端 ID，私钥和客户端密钥走 secret。核对 Auth 公钥、issuer、浏览器 Cookie 域、回跳白名单和三个服务 scope。沿用预注册 helper，设计受控的预注册命令并在本地验证幂等和回调冲突。
5. [Phoenix 运行时](../../../backend/api/config/runtime.exs) 已提供显式、默认关闭的生产配置，seed_prod 保持关闭。验证配置缺失或非法时拒绝启动对应能力，关闭时三个 MCP 入口均在访问数据库前返回 503。用本地配置测试、Worker 离线构建和绑定检查验证发布产物。

### Phoenix 共享限流

Policy（专项提交 `backend/api/lib/groupher_server_web/mcp_graphql/policy.ex`） 通过 Quota（专项提交 `backend/api/lib/groupher_server_web/mcp_graphql/quota.ex`） 原子写入 PostgreSQL。专用表以 bucket_type 和 bucket_id 为唯一键，每个主体保留一行，记录最近计数秒数与已用次数。Context（专项提交 `backend/api/lib/groupher_server_web/mcp_graphql_context.ex`） 将准入结果转换为 HTTP 响应。

- 沿用当前 grant.id 和 credential.id 分桶。命中社区 grant 用 grant，身份及无匹配 grant 用 credential。仅从已验证绑定取 ID。使用数据库 UTC 时间计算 60 秒窗口，默认每桶 60 次。通过同一份配置给各副本注入正整数上限及凭据、社区名单。缺省名单、显式空名单、身份请求无社区时的结果按现有 Policy 固化测试。拒绝优先。
- INSERT ON CONFLICT DO UPDATE 在新窗口重置为 1，同窗递增至上限加一并饱和，RETURNING 返回准入结果和剩余秒数。防止并发旧窗口写入把较新窗口重置。覆盖边界和同桶竞争，按现有维护机制分批清理长期闲置行。
- 认证、操作校验或名单失败不计。通过后在 Passport 和 resolver 之前计一次，后续失败及客户端重试分别计。初始化、工具发现和 OAuth 生命周期走各自入口。计数不可用返回 503，禁止退回进程内额度。超额由 Phoenix 返回 429 和 1 至 60 秒的 Retry-After。Worker 区分 Auth 限流和业务限流，MCP 工具错误保留重试秒数，验证实际客户端可读。
- 用两个独立 Phoenix 实例连接同一本地库，经受管实例或仓库测试 runner 并发请求同一 grant。窗口内上限设为 3，A、B 合计恰好 3 次通过，后续均超额，下一窗口恢复。交叉验证直连和 Worker、不同 grant、身份桶、名单冲突、API 双向独立及存储故障。记录实际 SQL 次数、耗时分布和锁等待。工具调用绕开令牌协调队列。

## 3. 客户端与回归

用[预注册流程](remote-hosting.md#首个客户端与后续交付入口)复验 Codex CLI，再接一个支持当前预注册方式的实际 MCP 客户端。分别记录版本、回调形状、工具列表、五个调用结果、断开与重新登录。使用两个隔离浏览器配置验证甲有分析权限、乙仅身份、切换账号后各自授权归属。覆盖首次注册回跳、到期后重新授权、GitHub 与 Linux DO。需要本人登录时保留待验项，继续其他工作。

回归并发刷新与断开、授权码重放、部分 KV 写入、临时 503、错误 401、业务撤销后旧委托、独立社区 grant 撤销与 20 秒委托上限。每次演练后撤销本轮临时授权并恢复本地配置。

在仓库根按影响运行下列检查。Phoenix 在 backend/api 使用已确认隔离的测试库先跑定向，再在最终版本干净库跑一次完整 mix test。按[验证指南](../../infra/tooling/validation.md)核对受影响的 CI 检查和生成物。

```bash
pnpm --filter @groupher/route-contract test
pnpm --filter @groupher/edge-router test
pnpm --filter @groupher/mcp-server test
pnpm --filter @groupher/mcp-server test:oauth
pnpm --filter @groupher/backend-auth test
pnpm --dir frontend/core exec vitest --config vitest.config.mts run unit/DsbThread/ThirdPart/Credentials
pnpm run contract:graphql
pnpm run contract:graphql:generated
pnpm run docs:check
git diff --check
git diff --cached --check
```

另跑上述受影响包、Core 与 Dash 的 type-check，以及 Dev Hub 配置回归。每批提交前检查暂存路径和差异，保留无关工作。交付包含提交 SHA、测试数、失败与重试、SQL 证据、临时资源清理和待验清单。

## 4. 发布交接

本轮交付可离线验证的配置、部署顺序和回退手册。生产操作须另行授权。先核对备份、迁移和重签通知，再配置密钥、KV、Durable Object、服务绑定和预注册客户端，验证受限流量后逐步放开 Edge。监控换码失败、刷新失败、401/403/429/503、计数延迟和审计写入。异常时先关闭公开入口与源站开关，回退服务版本，涉及数据恢复按演练记录单独决策。

真实跨节点验收需从多个节点观测刷新与断开的先后次序、KV 可见延迟及最后一次成功交换时间。20 秒仅约束单份查询委托。记录 Dash 撤销后下一次 Phoenix 鉴权结果，复核供外部客户使用的撤销说明。

内容读取权限、Publisher 写入、step-up、动态客户端注册和审计归档属于后续产品决策。当前交付以五个只读工具为界。

## 5. 本轮本地证据

- 迁移与共享额度演练（专项提交 `docs/migrations/evidence/mcp-credentials/2026-12-12.md`）记录空库、旧 API 备份恢复、来源切换、两个独立运行时和 SQL 证据。
- Phoenix 的定向回归运行 `MIX_ENV=test mix test test/groupher_server_web/{credentials_test,credentials_concurrency_test,context_service_auth_test,mcp_operation_test,mcp_oauth_e2e_test,mcp_quota_test}.exs`，52 项通过，最新隔离库复跑耗时 8.8 秒。实际入口使用 Edge Service Binding、原生 Provider、独立 Auth HTTP 进程和测试 Phoenix，覆盖五个工具、账号隔离、stdio、撤销、并发及限流。关闭时验证三个 MCP 源站入口提前返回 503。到期场景在另一座重放 857 条迁移的临时库上通过：凭据到期后 Phoenix 拒绝仍有效的旧委托，MCP 返回工具错误，刷新返回 `invalid_grant`。再次同意后新凭据成功查询，旧委托仍被拒绝。
- `pnpm --filter @groupher/route-contract test` 通过 75 项，`pnpm --filter @groupher/edge-router test` 通过 19 项，`pnpm --filter @groupher/mcp-server test` 通过 15 项，`pnpm --filter @groupher/backend-auth test` 通过 113 项。Dash 凭据通过 5 项，Dev Hub 通过 232 项，跳过 4 项。GraphQL contract、generated 检查、相关 workspace 类型和格式检查、架构扫描与提交 hooks 通过。
- `pnpm --filter @groupher/mcp-server test:oauth` 通过。Codex CLI 0.177.1 经 `pnpm --filter @groupher/mcp-server test:codex` 用合成身份完成预注册、同意与五个工具调用。额外设置 `MCP_CODEX_BROWSER=1`，通过 Chrome 查看同意页、点击取消和重新同意，连同 CLI 五个工具共耗时 4.2 秒。官方 MCP JavaScript SDK 客户端也通过独立预注册记录完成 discovery、PKCE 换码和五个工具调用。真实账号登录保留独立待验记录。独立应用客户端尝试了[支持预注册的 OpenCode 2.5.1](https://opencode.ai/docs/mcp-servers#pre-registered-clients)。官方安装包下载超时，平台 npm 包未完成获取。另尝试 FastMCP 3.2.4、FastMCP Slim 4.2.9 与 FastMCP TS 1.18.2，PyPI 的 pydantic-core 索引与镜像的 mcp-types wheel 下载均超时，补充安装尝试未到达 OAuth 入口。
- 生产 Worker 与 Edge/Auth 离线构建通过。预注册 manifest 的同一客户端重跑保持不变，相同 loopback 路径的冲突登记被拒绝。Phoenix 运行时配置读取验证了默认关闭、`seed_prod` 关闭、缺少可信 Auth 配置的拒绝，以及名单和配额配置。
- 隔离 MCP worktree 的 Dev Hub 开发库经授权应用了 `20261212000000`、`20261212010000`、`20261212020000`，复查待执行迁移为空，seed 恢复。OAuth 同意初次返回 503。运行中的 Hub 仍缓存旧的本地服务身份权限，Auth 中 MCP 仅有 `mcp:query`。通过当前 checkout 的 `pnpm devhub down`、`pnpm devhub up --full` 重载 Hub 后，Auth 接受签发委托。
- 使用 Chrome 和合成 Lord 验证 Home 社区的 MCP 管理页。取消同意返回 `access_denied`，列表没有新增记录。同一客户端两次同意后获得独立的授权编号及签发时间，两个访问令牌都能读取身份。在 Dash 删除 Home grant 即收回对应客户端的分析访问，身份调用和另一条授权仍可用。补回 grant 后，原客户端恢复查询。验收中的连续请求触发 Auth 限流，等待返回的 60 秒窗口后验证通过。用浏览器可控时钟验证已加载的卡片转为过期，服务端实际到期和重新授权由上面的集成回归覆盖。恢复浏览器时间后通过 Dash 撤销两条授权，下一次 MCP 查询均被拒绝。

- 新增到期再授权回归后，Phoenix 最终全量在新建的 `groupher_mcp_test_expiry_1797083198_77936` 中重放 857 条迁移后执行，使用 `MIX_ENV=test` 和 seed 1212。3,361 项通过，45 项跳过，1 项排除。ExUnit 耗时 527.9 秒。数据库命名检查在额度列名迁移的独立演练中通过。此前的演练库名触发了 Docs 套件保护，28 项在新干净库定向复跑通过。新增额度列名迁移后再次使用最终代码运行全量。一次性测试库已清理。
