# MCP Insights 验收

2026-12-14。当前 `dev` 以 `46a15b47c` 为提交基线，集成 MCP 专项 `39e7c00b2`，在实施工作区验证。依次应用 Accounts、Passport、Observer、Credential、Findings 与 `20261214000600`。使用隔离数据库 `groupher_mcp_observer_e1_1214`，真实链路测试由 ExUnit 启动独占 Phoenix 和 Auth 测试监听器。生产发布待另行验收。 [Phase 0 证据](mcp-phase-0.md) · [实施计划](../../../mcp/roadmap/insights.md)

## E1 托管调用与 Traces

- 托管 Worker 经 Auth 获取 `phoenix:mcp-observer` audience 和 `mcp:observe` scope 的服务令牌，然后向 Phoenix 内部路由写入。使用同一个 `call_id` 重投仍保留首次数据。缺少令牌或 scope、audience、主体与委托形态错误时拒绝。Worker 的采集开关默认关闭，Dev Hub 托管配置显式开启。采集失败只产生批次失败数。
- 真实 Worker→Auth→Phoenix 用例验证，已登录并持有全局读取权限的操作者可以通过 GraphQL 读回新调用的 `callId`、Phoenix `requestId` 和可信公开 login。社区管理员和失去全局授权的用户均被拒绝。
- 列表、详情与证据共用 UTC 半开窗口及入库截止点。游标使用时间和公开调用 ID 的完整排序键。测试确认迟到的调用无法加入已开始翻页的快照。明细保留 30 天。
- TypeScript 20 项测试、类型检查、开启采集的 Miniflare OAuth、Wrangler 离线打包和默认关闭配置均通过。Auth 配置与签发定向 10 项、Dev Hub 资源与本地客户端配置定向 11 项通过。

## E2 平台发现

- 参数错误以全部可见的同工具托管调用为分母，最近 24 小时同一工具、字段和错误码达到 5 次及 10% 时生成发现。无可信用户或社区也能计入。
- 授权异常也按工具统计，分母为进入业务请求并有明确终态的调用。参数错误、识别凭据前失败和未知终态留在 Traces。首版验证两段连续等长窗口均至少有 30 个样本、当前至少 5 次拒绝、拒绝率增加至少 10 个百分点并达到历史的 2 倍。无足量历史样本时只展示拒绝事实。两个检测器每 15 分钟共享同一窗口。
- 固定样本写入 80 次成功、15 次参数错误和 5 次授权拒绝。参数发现占 15%，实际证据分页得到全部 15 条，未知身份 15 次。缺历史基线时仅有这一项发现。重复窗口、晚入库数据和窗口移出后的消退均通过校验。另用两段各 30 次的窗口验证拒绝率上升从 3.33% 到 16.67% 时产生授权发现，并且证据只包含 5 条拒绝。
- 通过既有 Passport 全局准入读取发现列表、详情和证据。固定相同的 occurrence 窗口加 ingestion cutoff，按调用公开标识定位 Trace。社区管理员或已失去全局权限的操作者无法读取。

## 实际 SQL 与计时

使用单用例夹具核对 SQL 次数。以下为一次定向执行，数据库耗时采用 Ecto query telemetry，单位毫秒。

| 入口         | 实际 SQL                                             | 数据库耗时          |
| ------------ | ---------------------------------------------------- | ------------------- |
| 首次写入     | 1 条 Calls INSERT                                    | 2.093               |
| 同标识重投   | 1 条 Calls INSERT，冲突时保留原记录                  | 0.275               |
| Traces 列表  | 1 条 Passport SELECT、1 条窗口查询、1 条最近入库查询 | 0.340、0.385、0.200 |
| Trace 详情   | 1 条 Passport SELECT、1 条 Calls SELECT              | 0.537、0.236        |
| 到期明细清理 | 1 条 Calls DELETE                                    | 1.765               |
| 参数错误检测 | 2 条 Calls SELECT，分别查询各工具调用数及错误分组    | 1.541、2.895        |
| 授权异常检测 | 2 条 Calls SELECT，分别读取历史与当前窗口            | 4.452、0.722        |
| 发现证据     | 1 条 Calls SELECT，按原检测筛选分页                  | 2.668               |

[内部写入及分页测试](../../../../backend/api/test/groupher_server_web/mcp_monitor_test.exs) · [真实 Worker 与 Phoenix 验收](../../../../backend/api/test/groupher_server_web/mcp_oauth_e2e_test.exs) · [发现样本及平台授权](../../../../backend/api/test/groupher_server/monitor/mcp_findings_test.exs)

E1、E2 一共 7 项定向 ExUnit 全部通过，约 6 秒；增加 SQL 观测断言后重跑 E2 的 3 项测试，约 1.4 秒。表中 E2 数据只计算 Calls 证据查询，检测状态与发现原子写入沿用共享 Findings Store，平台权限行和发现详情读取由相应入口测试覆盖。

本地合成 Worker 协议探针关闭和开启采集各 200 个请求，p50 为 0.197 和 0.207 ms。这组样本只测量协议与采集处理，真实 Worker 网络延迟、生产分布和浏览器权限验收另行记录。

## Dash 平台入口

- `/mcp-insights` 在平台入口显示，入口和直接访问均依据 `mcp.insights.read`。页面默认打开 Findings，可切换到 Traces。列表按工具、类别和是否包含历史筛选；排序、筛选和分页位置保存在 URL。
- Finding 证据与 Traces 共用检测器的 UTC 半开窗口、原始入库截止时间、命中条件和公开 `callId`。链接保留截止时间的小数精度。匿名和仅具备社区权限的账号无法访问平台数据。
- Traces 的最近采集时间来自固定截止时间内已入库的保留数据，应用筛选后查不到记录时保留最近采集时间。据此区分尚未采集和筛选为空。 [Dash 定向测试](../../../../frontend/workspace/src/features/mcp-insights/Insights.test.tsx) · [路由](../../../../frontend/workspace/src/routes/mcp-insights.tsx)
- 增加分类筛选和无匹配但仍有采集记录的断言后，E1/E2 及真实 OAuth 链路 7 项测试重新通过，耗时 9.1 秒。Traces 列表仍为 3 条 SQL，复测权限、窗口列表、最近采集查询分别为 0.610、1.051、0.502 毫秒。
- 实际 Phoenix SDL 重新生成后，Dash 类型检查、6 项页面定向测试和 GraphQL 源码与生成物合同均通过。定向测试覆盖全局权限预检查、默认 Findings、类别筛选、证据链接与两个空状态。

## Dev Hub 整链验收

2026-12-14 在当前 checkout 的主开发库验收。通过本地 Auth 登录临时社区 Lord，在 MCP 同意页选择 Home 并执行 OAuth PKCE 换码。调用 `current_user` 成功，6 次 Pages 非法维度返回 `invalid_enum`，Worker 通过 Auth 服务令牌提交的 7 条摘要在 Observer 入库。撤销 OAuth 令牌后，同一访问令牌的请求返回 HTTP 401。

13:45（北京时间），Dev Hub 的 Oban 定时任务成功计算出包含 6 次错误的 Finding。使用具备 `mcp.insights.read` 的临时账号打开实际 `/mcp-insights`，从该发现点击证据进入同一条真实 Trace，并核对 `callId` 和 `invalid_enum`。固定样本、权限隔离和 SQL 数据见上文。
