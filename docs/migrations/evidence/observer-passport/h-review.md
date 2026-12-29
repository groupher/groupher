# H 批 · 证据一致性和工具结果校验

2026-12-14 在 dev 的 46a15b47c 工作区验证。[上轮复审](codex://threads/01a274d3-ca4e-79a2-af99-5dab05a1fdeb) · [执行计划](../../observer-passport-execution.md)

## P1-01 · 首次证据请求

详情的 `snapshotToken` 绑定 Finding 身份、Detector 版本、处置版本及当前、历史、复发的时间边界。Evidence 在完成权限和来源检查后，以同一条 Finding 校验快照和构造查询。游标继续绑定证据模式与筛选条件。Dash 对失效的快照或游标清除分页并自动刷新一次，连续失效时保留手动重试。 [后端回归](../../../../backend/api/test/groupher_server/monitor/mcp_findings_test.exs) · [Dash 回归](../../../../frontend/workspace/src/features/mcp-insights/Insights.test.tsx)

在真实 Chrome 中暂停第一次 Evidence 请求，让 Observer 执行第二次检测，再放行原请求。GraphQL 返回 `finding_snapshot_stale`，页面从 5 条自动恢复至 10 条，点击第二次检测新增的调用可打开对应 Trace。隔离库里同一交错用例的 Ecto telemetry 显示过期请求读取 Calls 0 次，刷新后 1 次，该次 Calls SELECT 为 0.366 毫秒。此处只统计 Calls 读取，授权和 Finding 查询另计。

## P1-02 · 重开与版本范围

同一处置后的窗口写入 5 条旧版和 5 条新版错误。Chrome 对照原始调用 ID 验证补充历史只含 5 条旧版，单条下钻链接保留时间和截止点。复发只有新版 5 条。人工重开后再次进入详情，Evidence 和「打开 Traces」均只有新版 5 条，链接携带实际版本。后端回归另覆盖普通扫描接管后解除版本限定。 [查询](../../../../backend/api/lib/groupher_server/monitor/findings/mcp_query.ex) · [下钻](../../../../frontend/workspace/src/features/mcp-insights/FindingDetail.tsx)

## P2-01 · 工具结果

五个工具在 Manifest 声明必要结果结构。错误根字段、缺失或空结果、错误形状记为 unknown，省略 upstream_result 和反馈引用。合法空列表、明确 unavailable、Overview partial 均按合同处理。 [Manifest](../../../../backend/mcp/src/manifest.ts) · [HTTP 验收](../../../../backend/mcp/src/insights.test.ts)

修复前新增的 5 组 Worker 反例失败，修复后 39 项 Worker 测试通过。Worker 类型检查、OAuth、PKCE、撤销、官方 JS SDK 和 Codex CLI 的五工具本地冒烟通过，OAuth 冒烟使用合成上游。Dash 16 项、社区 Logger 39 项、Dash 类型检查、GraphQL 合同及生成物检查通过。

## 本地全量验收

首轮全量发现 Phoenix 的 Manifest 合同夹具固定返回空对象，独立库复现后改为按工具返回合法结果。第二轮发现 Ticket 恢复事件跨秒入库时测试会漏算，延迟 1.1 秒复现后，将测试的入库截止时间改为在写入完成后取值。原断言、跨秒反例和 Findings 文件 7 项测试均通过。

最终从已应用 869 条迁移的干净模板复制三个独立测试库。分别设置 TEST_DB_NAME 和 MIX_TEST_PARTITION，执行 `mix test --no-compile --seed 0 --max-cases 6 --partitions 3`。三个分片分别通过 1114、1157、1114 项，合计 3385 项通过、45 项跳过、1 项排除、0 失败，最长分片 232.0 秒。并发期间 PostgreSQL 短暂触发连接数上限，重试后通过。已清理本轮测试库、浏览器数据并撤销测试会话。

[独立复审提示词](h-review-prompt.md)

## 复审补充 · 嵌套结果

独立复审关闭两项 P1，并发现 Overview 非法毫秒、Pages 非字符串维度、Sources 小数计数、Traffic 星期和小时越界仍能进入成功统计。新增 HTTP 反例后四组测试失败，补齐 Manifest 字段约束后 Worker 39 项通过，类型、固定操作请求、OAuth 与工具冒烟通过。测试保留合法空列表、可空字段、零点与周末边界、partial 和 unavailable。未修改数据库或汇总公式。

[最终独立复审](codex://threads/01a274d3-ca4e-79a2-af99-5dab05a1fdeb)已关闭 P2-01。四条异常 HTTP 样本均归为 unknown，未签发反馈引用，隔离数据库中成功数与反馈分母符合预期。A–H 本地验收通过，生产启用与真实流量另行验收。
