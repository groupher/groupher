# MCP Insights Phase 0 取证

2026-12-14，在 `dev` 的 `46a15b47c` 和集成中的 MCP 专项 `39e7c00b2` 上运行。实验涉及的 MCP 源码与专项提交对应对象一致，使用实际安装的 `@modelcontextprotocol/sdk` 1.32.2。协议对照使用合成账号、参数及 Phoenix 响应。 [实施计划](../../../mcp/roadmap/insights.md#phase-0--验证边界和反馈意愿)

## 协议和请求关联

| 场景                             | 实测结果                                                                                                                                                                                                                                                                                         |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Pages 收到 Sources 的 `REFERRER` | 真实 SDK 的 HTTP 协议处理返回 200 与 `result.isError`，错误指出 `dimension`。工具回调前失败，上游调用为 0。相同负样本通过真实 SDK stdio 子进程，响应有错误、stderr 输出为 0 字节，随后合法调用成功。                                                                                             |
| 未注册工具                       | HTTP 200 与 `result.isError`，上游调用为 0。无需作为已知工具样本采集。                                                                                                                                                                                                                           |
| HTTP JSON-RPC batch              | 同一批次含 1 个非法 Pages 调用和 1 个合法调用，返回两条各自对应的响应。只有合法调用到达上游。                                                                                                                                                                                                    |
| 两个 HTTP 请求复用外部标识       | 两次合法调用使用相同外部 UUID 和相同 JSON-RPC ID，产生两次上游调用。两次都转发相同的 `x-groupher-mcp-request-id`。                                                                                                                                                                               |
| Phoenix 请求日志                 | 使用编译的 [RequestLogger Plug](../../../../backend/api/lib/groupher_server_web/request_logger.ex) 对同一外部 UUID 调用两次。Logger 在两次都保留相同 MCP 关联值，Phoenix 分别生成两个不同的 `http_request_id`，与各自响应 `X-Request-Id` 一致。后续未带 MCP 关联标头的请求清除了该 Logger 字段。 |
| Phoenix 响应与 MCP 回包          | 上游夹具在不同响应返回各自的 `X-Request-Id`，从 MCP 返回值和 HTTP 响应头均无法取得该值。现有 GraphQL client 返回解析的数据或错误。                                                                                                                                                               |
| 上游返回 GraphQL errors          | 夹具返回 HTTP 200 和 GraphQL errors，MCP 回包仍为 HTTP 200，但工具的 `result.isError` 为真，并保留已知错误码。                                                                                                                                                                                   |
| Worker OAuth 现行链路            | 隔离 Miniflare 的边缘路由、Worker/KV、同意、PKCE、刷新、撤销及五个工具均通过现有 `pnpm --filter @groupher/mcp-server test:oauth`。Phoenix 在此项使用测试夹具。                                                                                                                                   |

HTTP 和 stdio 取证通过实际 SDK transport 验证。HTTP 使用产品 `executeMcpRequest`，stdio 子进程使用产品 `createServer`，两者的 GraphQL 上游使用合成响应。Phoenix Plug 独立验证，尚未在同一托管连接实时串起 Worker、Auth、Phoenix 与 Observer。

## 反馈协议原型

在临时 SDK server 注册 Overview、Pages 及实验反馈入口。编程客户端分别发起正常概览、周期对比、参数错误与授权拒绝，并对周期对比结果使用「能力缺失」类别。可选 intent 被留在 MCP 层，同一查询添加意图后 Phoenix 固定变量保持一致。跨主体的调用引用被拒绝，同一主体重复提交仅保留一份反馈。参数与授权拒绝路径均未发放实验引用。

## 真实 Agent 隔离实验

使用 Codex CLI 0.177.1。在五个独立的临时会话中，由实际模型通过 stdio 连接临时 MCP server。测试工具沿用仓库固定的 MCP SDK 1.32.2 和 Overview、Pages Manifest。分析结果、社区、授权拒绝均为合成样本。工具描述公开可选的 intent 和反馈入口，五个用户任务均未明确要求提交反馈。执行仅批准此临时夹具的工具，保持用户设置与 Dev Hub 运行时不变。记录只保留调用计数、枚举、引用校验结果及经脱敏的行为摘要。

| 场景     | 业务调用 | 自发反馈 | 实测观察                                                                                                                                           |
| -------- | -------: | -------: | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| 正常查询 |        1 |        0 | 正确报告七日浏览量。                                                                                                                               |
| 周期对比 |        4 |        0 | 附带对比意图，再调用一次 Overview 和两次 Pages。夹具没有提供上一周期结果或明确的共同结束时间，Agent 仍在共同结束时间的假设下推算上一周期及变化量。 |
| 缺少指标 |        1 |        0 | 报告转换次数不可用。                                                                                                                               |
| 维度错误 |        1 |        0 | Codex 将 Pages 的 `REFERRER` 传给 SDK，SDK 在工具回调前拒绝。                                                                                      |
| 无权限   |        1 |        0 | 正确报告授权拒绝，未退回其他社区。                                                                                                                 |

8 次业务调用发放 6 个可反馈引用，另有一次参数错误和一次授权拒绝。两个预设能力缺口均未触发反馈，三个对照场景也未触发反馈。6 次成功调用中有 5 次带意图，固定 GraphQL 变量均未包含 intent。样本来自单一客户端，每种场景只测一次，无法估计一般反馈率或误报率。现有数据不足以决定正式反馈范围，首版继续交付被动采集与 Detectors。

在单独的正向测试中，用户任务明确要求提交一次缺失能力反馈。Codex 调用 Overview 并使用返回的引用提交一次 `send_feedback`。服务端确认引用可关联当前会话的原始调用，类别有效，提交无重复。该测试只验证反馈工具从可见到实际提交的路径，排除在自发反馈统计之外。

## 对 E1 的实现约束

- 在 [HTTP 边界](../../../../backend/mcp/src/http.ts)处理已知工具的每条 `tools/call`，包含 SDK 回调之前的校验错误。HTTP batch 各元素各有新建的随机 `call_id`。外部请求 ID 和 JSON-RPC ID 仅在各自的关联范围内使用；摘要投递的重试复用同一 `call_id`。
- [工具回调](../../../../backend/mcp/src/server.ts)负责补充已进入执行的信息。[GraphQL client](../../../../backend/mcp/src/client.ts)在已配置上游的响应边界提供 Phoenix 生成的关联标识。未知工具、协议握手，以及只到达连接认证的失败留在协议日志。记录 SDK 结构化校验结果或 Manifest 白名单，避免复制 SDK 错误文本、调用输出或自由输入。
- [OAuth 委托入口](../../../../backend/mcp/src/oauth.ts)的 consent 携带内部身份字段，Manifest 的社区变量也只表示请求目标。公开身份来自可信 Phoenix 验证结果。解析失败、超时、提前拒绝或可信事实缺失时允许 login 和 slug 各自为空。
- Dash 已有独立的 [平台 Review Queue 路由](../../../../frontend/workspace/src/routes/review-queue.tsx)和[账号恢复边界](../../../../frontend/workspace/src/components/PlatformReviewBoundary.tsx)。MCP Insights 可以沿用独立于社区路由的账号恢复方式，以 [`useGate`](../../../../frontend/core/hooks/useGate/index.ts)读取全局事实。现有社区日志仍位于 `/$community/logs`。平台读取者直达、社区管理员拒绝及撤权待 E1/E2 实际页面验收。
