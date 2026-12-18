# GraphQL API 生产切换

## 2026-12-18 生产记录

维护者 mydearxym 授权执行，Codex 操作。时间为 UTC。下文的切换前回读与冻结策略是历史记录。自动发布恢复后，Phoenix 按 dev/main 的 API 路径触发，Community、Dash、Apply、Landing、Assets Hub、Icons、Status 按 dev 的原路径触发。Edge Router、Press 和 API Worker 保持手动发布，API Worker 使用 `attach`。

- 切换前实际运行 Fly v252，Edge 与 DNS、WAF 和下文快照一致。未登记社区自定义域名。生产库仅有 MCP 凭据，没有需要通知的存量 API 凭据或已安装 Widget。
- [独立回源](https://github.com/groupher/groupher/actions/runs/50219541844) 使用 Edge `dfeb9949-d063-4574-9f80-8e6b26230f23`。[Widget 源站](https://github.com/groupher/groupher/actions/runs/50220098026) 为 Fly v253，[双路径 Edge](https://github.com/groupher/groupher/actions/runs/50220098840) 为 `e60231a4-f12b-46ee-90b3-64737b161c37`。[Landing](https://github.com/groupher/groupher/actions/runs/50220377695) 已交付新 loader。真实安装的来源校验、GET、OPTIONS 和 POST 通过。强 ETag 返回 304，边缘弱 ETag 原样回送时返回完整的 200。
- [鉴权切换](https://github.com/groupher/groupher/actions/runs/50221765873) 使用 Fly v254，验收了迁移版本、字段和索引。首次创建空 Worker 时先通过受保护的 secrets 文件注入来源证明，再运行 [prestage](https://github.com/groupher/groupher/actions/runs/50221120630)。后续绑定使用同一个合并提交 `dfde6c7bb`。
- [服务注册修复](https://github.com/groupher/groupher/pull/651) 保留 Dash 的 Import 访问，恢复 Assets 和 Import 的目标受众与权限。运行时只从密钥存储读取凭据。Press 单独发布，未运行额外迁移。
- [接管](https://github.com/groupher/groupher/actions/runs/50224786128) 时 Cloudflare 拒绝覆盖 DNS-only 记录（100117）。比对快照后批量移除原 A 和 AAAA，绑定已上传的 Worker 并重跑 attach 成功。API Worker 为 `a7062020-d8a9-4d02-96c1-cf24aca49fa8`，已回读托管记录、公共 A/AAAA 和 TLS。旧解析缓存期间直连 Fly 的社区请求返回 403。等待本机默认解析也能成功执行社区查询后才退役。
- 登录会话、SDK 用户 Bearer、Auth、Assets、Import 委托、Press、Playground、MCP discovery 及 MCP 授权页的会话与社区查询通过。未向第三方应用授予新权限。四个产品的同源请求带有效 Cookie 加社区 Token 均返回 403，无效 Bearer 加有效 Cookie 返回 401。
- 边缘实测 Token 和 IP 限流均返回 429，分别提示等待 60 秒和 10 秒。会话、SSR 和 Assets 保持可用。成功、字段越权、未授权社区、Batch、复杂度 3001 的请求按请求 ID 各有一条凭据用量，Batch 执行社区为空。两次限流验证期间凭据用量从 16 增至 20，对应四次正常的有效凭据探针。
- 停用前查验 Edge 请求和 WAF Security Events。最后观察窗口只有未认证扫描，无存量第三方调用。[退役 Edge](https://github.com/groupher/groupher/actions/runs/50225852437) 为 `5003250d-cfd1-4697-925d-aa1ecef6a01b`。
- [退役 Phoenix](https://github.com/groupher/groupher/actions/runs/50226157644) 为 Fly v255。使用有效凭据验证根域、API 主机、Fly 的旧路径全部返回 404，新入口返回 200，直连 Fly 的新路径返回 403。旧 WAF 已禁用，保留规则用于恢复。复验通过后撤销临时凭据和会话，停用验收 Widget，分别确认 401、401、403。

生产调用方版本如下。Landing 和 Assets 的发布使用 `dfde6c7bb`，另四个手动工作流使用调度时的 `5775646b0`。Assets 发布后另行注入专用服务凭据。Auth 与 Import 由本地部署工具发布。

| 服务                                                                        | Cloudflare Worker 版本                 |
| --------------------------------------------------------------------------- | -------------------------------------- |
| [Landing](https://github.com/groupher/groupher/actions/runs/50220377695)    | `3ca88ae8-1720-4579-91c7-7b99a8da0a92` |
| [Community](https://github.com/groupher/groupher/actions/runs/50222285825)  | `0f4f2182-fb58-4262-8fb5-1e00f0b0965f` |
| [Dash](https://github.com/groupher/groupher/actions/runs/50222288598)       | `316ad1c4-d8ce-44fd-9eff-93745f665918` |
| [Apply](https://github.com/groupher/groupher/actions/runs/50222286265)      | `a70e3c2d-88eb-4d61-a4cb-0db269464f0e` |
| [Press](https://github.com/groupher/groupher/actions/runs/50222286113)      | `2098aa7c-8a77-4aea-8859-02097a91c724` |
| [Assets-Hub](https://github.com/groupher/groupher/actions/runs/50221120658) | `1348334e-01a5-4eb2-a967-2eba1afb301c` |
| Auth                                                                        | `af907cde-dd62-4bfa-93bf-df3e62342e54` |
| Import                                                                      | `ca23fb80-f11a-47b3-87c2-9bb9a277aa4d` |

## 切换窗口的发布策略（历史）

操作窗口由维护者确认。先用 GitHub 的 **Create a merge commit** 合入 PR，保留各发布批次的 SHA。Phoenix、Edge Router 和 API Worker 的生产发布 workflow 要求所选分支历史中的完整 SHA；其余手动发布使用调度时选定的 dev 版本并记录实际 SHA。合并只触发验证，Status Worker 的远程 D1 迁移和发布也已改为手动触发。按下列顺序手动发布并记录每一步的 Worker 版本、Fly 版本、验证结果和当值人。

## 切换前回读

- Cloudflare 中 `api.groupher.com` 有 DNS-only 的 A `66.241.125.79` 和 AAAA `2a09:8280:1::63:bee5:0`，控制面 TTL 为自动。重新导出两条记录的类型、目标、代理状态和 TTL，保留恢复所需的记录。当前 API 主机使用 Fly TLS，探测时证书为 Let's Encrypt 签发，有效期至 2027-02-28。
- Edge Router 最新只读回读版本为 `d51bc9ea-a72b-49a6-8fca-404e27967166`，其 `API_SITE` 仍为 `https://api.groupher.com`。Fly 当前提供服务的是 v251，独立 Fly 源站健康探针返回 200。此前 v250 因历史 Widget 迁移缺少 `account` schema 失败，合入 Observer V2 后 v251 的 `/app/bin/migrate` 已执行成功。发布前回读生产迁移版本和 `accounts.users`、Widget 表及外键，确认 v251 与实际运行状态一致，记录切换前的恢复版本。 [Edge 发布记录](https://github.com/groupher/groupher/actions/runs/50082536019) · [v250 失败日志](https://github.com/groupher/groupher/actions/runs/49980913040) · [v251 发布日志](https://github.com/groupher/groupher/actions/runs/50077894704)
- 旧 WAF 规则集为 `43116ddf42634c38887d9a8e39ca1a25`，启用的规则 `4a89b825d544409a9f79538e9847ab2a` 精确匹配 `/api/graphql`，按 Cloudflare 节点和来源 IP 每 10 秒计 120 次，阻止 10 秒。保存规则完整配置和当前启用状态。
- DNS、源站证书、旧 WAF 和 Worker 版本均来自 2026-12-17 的只读检查。Zone 回读返回 `Free Website`，subscription 查询返回 HTTP 403。新 IP 层由 API Worker 承担。

## 分阶段发布

1. 先用 **Deploy Edge Router Worker** 发布独立回源提交 `b255cb9c4b58f7040871f021d846f16819d43d19`。通过根域验证普通 GraphQL、旧社区 Token、Widget 外观和预检，验证探针命中独立 Fly 源站。直连未带来源证明的社区 Token 必须失败。记录可恢复的 Edge 版本。独立 Edge 发布继承 `press-production` 环境的 `CUSTOM_DOMAIN_COMMUNITIES` 和 `PRESS_PUBLIC_DISABLED`，配置 dry-run 和正式发布共用这些值；验证已登记的社区自定义域名。
2. 在同一个 Widget 操作窗口，用鉴权收口前的专用 Phoenix 发布提交 `20039c24f64c138074b3672b0a775a33c819eedc` 发布 Phoenix，用退役前发布提交 `5126a15a439cac01a00c4be27cd38c6cee70a22a` 发布 Edge Router，随 Phoenix 发布应用 Observer API 用量表结构变更，然后用 **Deploy Landing Worker** 发布新 loader。若已经合入后续批次，Landing 可发布该合并版本的 loader。保持安装脚本地址和 `data-widget-id` 不变。生效后检查 `/widget/v1.js` 的重新验证头，检查根域 CDN 返回的新构建，必要时清理该静态对象的缓存。从后端开始部署到新 loader 生效期间，旧 loader 的安装请求可能失败。对此预先公告操作窗口，已打开的宿主页面需要重新加载以获取新 loader。真实安装通过来源校验、GET 外观、ETag、OPTIONS 和 POST 后，记录支持新 Widget 路径的稳定 Phoenix 版本，验证旧 Cookie/Bearer 优先级、旧 CSRF、MCP 和旧社区 Token。专用 Phoenix 提交在隔离环境通过 62 项鉴权、Widget、MCP 测试，保留 Observer V2 schema。该提交的 Edge 代码已退役旧路由，禁止用于此阶段的 Edge 发布。
3. 用退役前提交 `5126a15a439cac01a00c4be27cd38c6cee70a22a` 发布已收口鉴权的 Phoenix，保留步骤 2 的 Edge Router，进入 API 接管准备。确认 Observer API 用量字段和索引已存在。通过 **Deploy GraphQL API Worker** 的 `prestage` 模式与已合入的完整 `source_sha` 准备 Worker，并为新 Worker 配置同一份生产 `API_TOKEN_ORIGIN_SECRET`，与 Phoenix、负责 Widget 的 Edge Router 保持一致。凭据只通过部署密钥或 Cloudflare 的密钥界面注入。发布产品及内部服务调用方（包括独立的 **Deploy Press Worker**，只发布 Press），确认 Edge Router 仍为退役前版本，逐项验证普通会话、服务 OAuth、SDK 和旧社区 Token。
4. 在同一窗口移除快照中的冲突 DNS 记录，再使用 **Deploy GraphQL API Worker** 的 `attach` 模式与步骤 3 相同的 `source_sha` 绑定 `api.groupher.com`。复查 Cloudflare Custom Domain、A/AAAA 解析和证书。通过 `/health`、[Phoenix Playground](../../architecture/graphql-execution.md)、同 zone Worker fetch、登录 SSR、服务 OAuth、SDK 和 MCP discovery/业务查询确认 API 主机完整可用。用签发的社区 Token 复核成功、字段拒绝、跨社区、来源校验、两层限流及用量。接管后使用 `attach` 发布 API Worker 的后续版本。
5. 新地址生产验收通过后，通知第三方切换到 `https://api.groupher.com/graphql`。在停用旧路径前检查 Edge 日志和 WAF Security Events，确认迁移窗口内旧路径的有效调用已经退出。随后用包含退役提交的合并版本发布 Edge Router，再发布 Phoenix，最后禁用旧 WAF 规则。用有效 Token 确认根域和 API 域名的旧路径都已经退出，重新验证新社区入口、Widget 和其他身份。
6. 完成生产退役验收后，由维护者另行批准独立发布策略恢复 PR。恢复临时冻结的自动发布触发器，参考发布策略基线 `96f0fdd1d` 对应的八个 workflow 的原 `push` 分支和路径过滤器。Phoenix API 恢复 dev/main 的 `backend/api/**`，Community、Dash、Apply、Landing、Assets Hub、Icons、Status 恢复 dev 的原路径过滤器；保留手动 SHA 发布和 CI 检查。Edge Router、Press 和 API Worker 继续独立手动发布。生产验收前保持冻结。

## 停止条件及恢复

同 zone fetch、登录 SSR、服务 OAuth、MCP 或真实 Widget 失败，社区 Token 能跨权限范围操作，普通身份被边缘限流，或用量与认证结果不一致时，停止后续发布并保留探针证据。

- **鉴权回归**。暂停受影响流量。若 API Custom Domain 已接管，先解除其绑定并按快照恢复 API DNS/TLS，确认新地址的社区 Token 无法通过来源校验。恢复步骤 2 的 Phoenix `20039c24f64c138074b3672b0a775a33c819eedc`。若旧入口已退役，恢复 Edge `5126a15a439cac01a00c4be27cd38c6cee70a22a` 和原 WAF，验证旧入口后通知已迁移客户端切回旧地址。验证旧 Cookie/Bearer 优先级、会话 mutation 的旧 CSRF、社区权限、旧入口限流及 Widget 专用路径后恢复流量。保留 Observer API 请求及用量列，应用版本回退无需回滚数据库迁移。
- **API 域名接管失败**。已迁移第三方流量时，先按[迁移回滚第 4 步](../../migrations/graphql-api-domain.md#回滚顺序)恢复旧入口并发出切回通知。解除 API Worker 的 Custom Domain，按快照恢复 DNS-only A、AAAA 和自动 TTL，检查 Fly 证书和公开解析。根域 Edge 继续使用独立 Fly 地址。复跑登录 SSR、服务 OAuth、SDK 和 MCP。用有效社区 Token 验证直连的新地址返回来源校验 403、旧地址请求成功，并用旧路径日志和调用方确认流量已切回。
- **旧入口已退役**。先恢复退役前 Phoenix `5126a15a439cac01a00c4be27cd38c6cee70a22a`，再恢复同一提交的 Edge 和原 WAF 规则。该提交保留收口后鉴权，仅用于旧入口恢复。确认旧路径可用、直连来源证明错误为 403、旧限流仍生效，再更新第三方接入通知。
- **Widget 回滚**。优先回到支持 `/api/widget/graphql` 的稳定版本。若必须回到 Widget 切换前，协调恢复切换前 Phoenix、Edge 和 loader，强制重新验证该静态对象，用真实安装确认 GET、OPTIONS、POST。
- **限流或计量故障**。按 IP 与 Token 摘要两层分别排查。绑定不可用时保留社区请求的 503，普通身份继续服务。Worker 的 429/503 响应与结构化日志共用 Worker 生成的 `x-request-id` / `request_id`，不写入社区用量；日志不包含原始凭据。用 Phoenix 请求 ID 关联已到达后端的用量和字段审计。切换期间监控新增表写入耗时和失败日志。

## Observer schema 恢复边界

应用回滚保留迁移 `20261217000700` 及计量记录。仅在另行批准、备份完成、没有未完成请求且没有需要保留的新凭据及社区归属数据时，才允许数据库降级。降级恢复 `status`、`duration_ms` 的 NOT NULL 约束，并移除 `credential_id`、`community_ids` 及相应索引。切换期间不得补造状态、耗时或删除真实计量记录来满足降级前置条件。

2026-12-18 隔离测试库演练：插入已完成请求（200、4 ms）与未完成请求（状态及耗时为 NULL，有凭据及社区归属），运行 `MIX_ENV=test mix ecto.rollback --to 20261217000700` 收到 PostgreSQL 23502。事务回滚后两行的全部测试字段仍一致。清理唯一的未完成演练夹具后，执行相同降级，再执行 `MIX_ENV=test mix ecto.migrate`，已完成请求在两个方向均保留原状态和耗时。最后清理已完成的演练夹具。

[迁移合同与验收矩阵](../../migrations/graphql-api-domain.md)
