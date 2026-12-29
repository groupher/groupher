# BE-07 独立采集健康 Provider

状态：本地实现、关联回归与真实受管三阶段验收通过；生产多节点/多 isolate 拓扑未验。下文按实施顺序保留阶段记录，早期待办和中途失败不代表终态；最终结果见末节及安全 JSON。

`Monitor.SourceHealth.read/3` 聚合 Collection 的独立信号，不访问监控数据库或新增存储。dev/test 未声明时只验证本节点，标注 node；生产未声明时返回 topology unverified，不将本节点冒充环境全覆盖。

声明 `:monitor_collection_expected_nodes` 节点 atom 列表（1–64，禁止重复），或声明 `:monitor_collection_expected_count`（1–64）。数量模式要求当前已连接节点集合数完全一致；显式节点模式同样只查询已经连接的节点，不主动管理分布式连接。所有期望节点须通过协议版本、部署环境及 Collector 存活核验。未达、环境不符、协议错误、配置错误均无法通过覆盖资格。

RPC 协议为 `:describe` 返回环境、节点覆盖起点和 protocol_version=1，再读取当前范围的 `{:snapshot, {environment, source, mode, range}}`。并行 RPC 有界超时，任何节点失败不报正常。聚合覆盖起点取各节点最新启动时间，指标窗口早于它时必须显示覆盖不完整。节点错误时保留已观察本范围计数，但 local.state=unavailable 且 verified=false。

`verified` 指采集拓扑及适用的生产者证明可核验，不指业务成功或窗口采集完整。Collection 的 observed 表示观察到活动，不是 healthy；写入失败时间仍由 Coverage 对当前窗口判断，历史失败不被一次后续成功抹去。

社区仅聚合自己的 scoped 计数、活动和失败；读取 API 全局只提取最后未知目标采集故障的时间用于 qualification，不带回平台未知量、其他社区数据或差值。全局视图由调用方先独立取得平台来源权限。

初期检查清单：本地节点/未声明生产/缺节点/范围隔离单测、Coverage 接入、生产者故障回放、多节点实际运行验收。后续记录已完成本地各项，生产多节点仍未验。

本地专项 4 passed（0.04 秒）：未声明生产、显式本地拓扑、缺节点/数量不符、社区隔离，以及 API 未知目标故障不污染 MCP。验证使用真实本机 GenServer RPC，未验证实际多台生产节点。该初轮 API 归属资格只使用 API / API Access 的全局信号；其他来源不复用 global API RPC。后续 Logs/MCP 各自来源的未知归属资格见 Collector 补齐记录。API全局范围复用已经读取的scoped值，避免重复RPC（最后微调待联合复验）。

## MCP 生产者投递证明（BE07 补齐）

- Worker 在已知工具进入 SDK 前登记身份与发生时间；监控投递不改变工具结果和重试行为。
- 独立 `GET /_internal/monitor/producer-health` 使用 RS256 服务令牌（`aud=mcp:monitor-health`、`scope=mcp:health:read`、`sub=service:phoenix`），拒绝浏览器 Origin、delegation、错误受众/权限，响应禁止缓存。
- isolate 内存保存有界 pending/failed 身份；确认前沿受最早未确认调用阻挡，后续成功不能越过更早 pending/失败。容量丢失、未登记完成、时钟倒退均降为 unverified。没有新增 DO、仓库或工具重试。
- Phoenix `Monitor.Mcp.ProducerHealth` 独立获取服务令牌并读取健康，校验固定协议、时间顺序、计数守恒和读取新鲜度；只向上游传递覆盖时间与资格，不传平台计数。
- 配置入口为该模块的 `endpoint` 与 `topology: :single_managed_worker`；只有明确受管单 Worker 才能核验 isolate 证明。生产多 isolate 未明确可验证拓扑时仍 unknown，不能从一次随机 isolate 响应推导全环境完整。
- SourceHealth MCP 分支同时核验 Collector 与 producer。参数检测检查当前窗口，授权变化检查当前和基线窗口。缺少完整投递覆盖时输出 unavailable，不恢复、不触发 ReleaseReview recurrence。
- 重启产生新 producer_id 与覆盖起点，不能证明重启前历史。失败屏障只在原身份诊断被实际确认后清除；当前实现不主动重试诊断投递。

初轮验证：Worker TypeScript type-check 已通过；完整 MCP suite 8 文件 43 项通过（3.75 秒），包含 frontier、独立认证、实际 delivery503 后成功仍保持屏障、工具执行前 begin 与既有 insights。后端协议、MCP 显式恢复、SourceHealth 拓扑与隔离、真实 Plug Stats 专项共 8 项通过（4.7 秒），warnings-as-errors 编译通过。Dev Hub 单受管 Worker 成功/失败真实回放仍待执行，不能用单元测试冒充该证据。

独立诊断出口补充：`MCP_INSIGHTS_ENDPOINT` 只改变摘要认证 resource 与 POST 目标，业务委托与 lifecycle 仍使用原 `PHOENIX_MCP_GRAPHQL`。有效但未登记的诊断 URL 会导致 Auth 拒绝诊断令牌、生产者保持 failed，而工具只执行一次并保留正常响应。无效 URL 拒绝配置；远程必须 HTTPS 且禁止 userinfo/query/fragment，本地允许 loopback HTTP。

补充验证：MCP 完整 suite 最近一次 8 文件 45 项通过；随后新增工具执行与诊断认证隔离用例，相关 2 文件 24 项通过，TypeScript 再次通过。Dev Hub services 配置 25 项通过；生产配置生成器 2 项通过，验证独立出口默认/自定义、健康验签配置及生产 URL 负例。真实受管 Worker 回放仍在等待服务配置启动，尚未完成。

Collector 侧补齐：`Mcp.Workflow.record` 在完整 Call changeset 校验后绑定可信目标并报告 activity；正常写入在没有外层事务时报告 success，有外层事务时不提前声称提交。无效摘要的自报 community_id 不进入社区计数；数据库异常保留原抛出语义并独立报告 failure。未知目标失败只有固定理由能写全局归属失败时间，MCP 社区读取传播该时间用于资格判断，不传播平台数量，API/access 等来源不复用 MCP 故障。

关闭 Insights 的安全边界补充：本地保留原 Insights/Feedback 开启合同，生产默认关闭；Dev Hub 允许通过明确可编辑的 `MCP_INSIGHTS_ENABLED` 测试关闭状态。关闭状态下真实 SDK 工具仍执行，健康 GET 仍校验服务 JWT，返回 unverified 且前沿固定在覆盖起点；开启→关闭→再开启会生成新的 producer_id，不能跨过未登记的关闭区间宣称完整。最小 Worker 配置/真实 SDK/真实 JWT 用例已通过；OAuth 认证边界在该单元用例中受控替换，真实受管 OAuth 回放仍独立待执行。

Summary 合同补充：MCP runtime 复用已有 Overview 的单条聚合公式，返回全部五个结果计数与连续 P95；成功率分母仅 `success + rejected + failed`，未核验覆盖或分母为零时为 nil。Logs runtime 单条 SQL 返回总数与 info/warning/error 分布。两者使用固定的当前 UTC 可见截止，当前日的原始未来 windowEnd 保留，覆盖只检查 `[from,min(until,visibleUntil)]`，不裁掉采集启动前的缺口。runtime.coverage 共享 API.Coverage，MCP 合并独立 producer 资格原因；Summary 健康只读取一次，检测器与摘要共用 Mcp.Health.coverage。相关后端新增 Collector / SummaryRuntime 各 3 项已经通过；与原 Summary、ProducerHealth、Scopes、MCP 显式判断、SourceHealth 共 19 项对应回归全绿。warnings-as-errors 编译通过，首轮两个新 MCP fixture 因 usec 精度失败，仅修测试时间精度后 SummaryRuntime 3/3 通过（1.6 秒）。Logs Summary 实际 4 SQL，其中三级别分布只有一条聚合。

阶段性 Worker 完整 suite 为 10 文件 49 项通过（5.52 秒）；TypeScript 通过。Dev Hub 最终保留本地原 true/true 合同后的配置 25 项通过；生产默认关闭保持不变。后端与 Worker 功能源码冻结，剩余受管 OAuth / 成功投递 / 独立出口失败 / 配置恢复的实际回放单独记录。

## workerd 启动回归与真实 runner 修复

全后端 OAuth 验收曾在 60 秒 System.cmd 超时。只读确认并清理了本任务独属的孤儿 pnpm/Node/esbuild 后，在私有 Node26 工具链独立运行不连接数据库的 `pnpm test:oauth`，直接得到 workerd 的 `Disallowed operation called within global scope`：新增健康对象在模块作用域生成随机 UUID。Node24 虽与验收工具链不同，但满足 Miniflare 的 engines 范围，不能将其认作该问题根因。

修复后健康 factory 在模块作用域只分配内存，身份和起点由 handler 内首次 begin/settle/snapshot 初始化。首个身份来自同步服务端 observation；其时间若只比当前时钟早 1ms 可作为该真实事件起点，过旧或未来时间仍不证明覆盖。时钟倒退测试先建立已观测基线，保留真实倒退保护。

同时将 `mf.getWorker('edge')` 放入资源 try/finally：启动失败也会 dispose。新增仅 runner 的 `MCP_E2E_STARTUP_FAILURE=true` 受控分支，实际 workerd 启动抛错后正常 EXIT1，未残留 OAuth/Auth fixture 进程或监听；没有增加原 60 秒预算、没有 skip。

最终验证：完整 MCP suite 10 文件 50 项通过（7.32 秒），TypeScript 通过。正常真实 workerd/OAuth runner EXIT0，runtime ready 3076ms，PKCE/刷新/撤销/工具流程完成并于 6530ms 关闭资源。该 standalone 路径不连接数据库；Phoenix 真实存储串联仍由 fresh DB focused OAuth 与受管 Worker 回放独立验证。

fresh DB 串联补充：在公开重建至 887、12 张 Monitor 表为空的 test 库，激活私有 Node26/PNPM12.25 后执行原 `McpOAuthE2eTest` 与 Findings Query 默认视图回归，共 5 项全部通过（22.3 秒），严格编译通过。原 OAuth 用例的独立 Auth HTTP 换令牌、Phoenix 凭据过期/重授权、Worker Monitor 摄取与授权 Traces、反馈 pending/accepted/duplicate 及授权读取断言均满足。日志 `.playwright/monitor-v3/be08-fresh-oauth-and-query.log`。原 60 秒预算未修改。

受管回放阶段性证据（2026-12-18）：第一阶段独立 producer ACK 从 0 增至 1，工具 HTTP200 且无 isError，Collector 摄取可读；这证明摘要投递成功，不证明业务成功。正常浏览器 GraphQL 查得该阶段 call `02eaf15d-9b77-4cbc-9911-e2473807fad1` 的实际 `result=unavailable`、`failureStage=execution`、`errorCode=analysis_unavailable`。因此 runtime.total=1、successSamples=0、successRatioPpm=null 符合已约定分母，不记作 succeeded。

本轮诊断故障阶段与恢复启动均被旧 Portless probe 的公开 HTTP409 拒绝，未完成三阶段受管验收；本地 `mcp.env` 原本不存在，已按原存在性及字节恢复。原 runner 清理请求超时后，使用新 seed owner 会话走正常 `revokeCredential`，精确匹配本任务名称和 OAUTH 类型，确认 #13、#11 均 REVOKED，复查无同名有效凭据。旧进程 refresh token 已丢弃，本次没有宣称 refresh HTTP400 重测；撤销事实仅由后端正常凭据接口证明。安全证据 `.playwright/monitor-v3/be07-managed-owned-cleanup.json`，不含 token。

OAuth broad 超时收敛补充：真实 E2E 直接运行 package 定义的同一 Node 脚本，避免重复 PNPM 启动；使用传入签名器时不再生成未使用的第二份 RSA。新增无敏感值的阶段日志与父进程关闭监听。实际 Erlang System.cmd 所属 Task 强制取消后，独属 Workerd/Auth 资源于 1279ms 内关闭；独立 stdin 取消验证 645ms 关闭。原 60 秒预算保留，最新 fresh focused 1/1 通过（31.6 秒，Node 完整路径 24982ms），日志 `.playwright/monitor-v3/be08-oauth-optimized-focused.log`。

最终受管 Worker 三阶段验收已完成：`.playwright/monitor-v3/be07-managed-full-aligned-report.json` 与 `.playwright/monitor-v3/be07-managed-full-aligned.log`，单进程 EXIT0、三阶段全部满足严格断言，tokens 仅留在进程内存。

- 正常投递：唯一工具请求 HTTP200、isError=false，实际业务分类为 unavailable，持久化 trace 为 `5b15117d-c860-4c84-a3dc-5c6b31d7bb50`；producer `389e0856-6534-438e-9b66-b66561fe30a7` started=1、acknowledged=1，真实 Summary total=1、unavailable=1、succeeded=0、successSamples=0、successRatioPpm=null，coverage PARTIAL 且 supported=true。
- 诊断投递失败：仅临时覆盖公开允许的 `MCP_INSIGHTS_ENDPOINT`，工具仍只执行一次、HTTP200、isError=false、实际业务分类 unavailable。新 producer `1a03c103-842a-40ae-ade7-fdc5f72e6495` started=1、acknowledged=0、failed=1，state=failed；失败前沿不推进，独立 console `mcp_insights_delivery_failed` 已验证。真实 Summary coverage=UNAVAILABLE、supported=false，reasons 包含 PRODUCER_DELIVERY_FAILED，sourceHealth=UNAVAILABLE；未摄取的工具不冒充已有摘要，total=0。
- 恢复：先按原存在性及字节恢复配置，再公开重启 MCP，生成新 producer `7d26a756-c444-4c98-9700-dc2625f94d63`；其唯一工具实际落在选定窗口，started=1、acknowledged=1、failed=0，Summary total=1、unavailable=1、supported=true。新源没有冒认旧失败源的历史覆盖。

三阶段采样等待分别为 0/437/833ms：工具前等到 `ceil(source.started_at 秒)+50ms`，再使用既有的工具后 1100ms 等待，让唯一工具和整秒可见快照落入同一可证明窗口。这是私有验收采样对齐，没有扩大网络或产品 timeout，没有裁剪旧窗口或降低覆盖/计数断言。前次恢复阶段的工具发生在 15:27:45.145，而新源 started=15:27:45.119、选定窗口 from=15:27:46；该调用被选定窗口正确排除，后续纯读 Summary total=0 且 supported=true。首轮即时严格断言失败不能计为通过，也不应据此改业务语义。

最终配置 `mcp.env` 原本不存在，收尾仍不存在，byte_exact=true，恢复前后空内容 SHA256 均为 `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`。本轮新凭据 #16 经正常后端接口确认 REVOKED，backend_revocation_verified=true；同进程保留的 access 实测401、refresh实测400，清理 errors 为空。原先失败尝试 #14/#15 也已撤销；不复用或落盘 token。

资源竞争说明：此前完整后端回归并行时，公开 MCP 通道已开启，实际无授权 POST 同为401却从310ms抖至5463ms；随后一次 consent approval 返回503。该503只暴露统一安全错误页，已有凭据创建不足以区分发行响应超时与授权完成阶段错误，不能武断认定生产缺陷。完整回归释放资源后，最终同一真实授权 approval=303、422ms，requestId=`2dc908d1-b224-44c1-89a1-2a25f442b9bb`。全程保留既有产品预算与私有单请求15秒上限。

测试范围核对：最近完整 MCP 10文件50项通过包含 `src/worker-disabled-health.test.ts`（文件在该次执行前已存在，Vitest include 为 `src/**/*.test.ts`）；同轮 TypeScript 检查通过的是生产源码。项目 tsconfig 明确排除 `src/**/*.test.ts`，因此不将该测试文件宣称为额外经过 TSC 类型检查。

可追踪安全白名单投影：[mcp-delivery-replay.json](mcp-delivery-replay.json)。仅保留三阶段状态、范围、时间、计数、覆盖与配置摘要及撤销结果，不包含 session/service/OAuth token 或原始响应。
