# Diagnostics

后续规划见 [Observer 与 Passport V2](../../migrations/observer-passport-v2.md)，涵盖范围授权、问题分组和证据浏览。

> 状态：current

领域错误由 ErrorCat 构造，HTTP 和 GraphQL 边界转换为对外响应。站点服务监控由 Status Worker 承担。修改错误协议或服务探测时，分别从对应入口验证。 [Catalog 声明与运行时 API](error-catalog.md) · [领域错误](../../architecture/error-cat.md) · [错误目录测试](../../../backend/api/test/groupher_server/error_cat_test.exs) · [Status Worker](../../../ops/status/README.md) · [探测目标定义](../../../ops/status/src/probes.ts) · [探测测试](../../../ops/status/src/status.test.ts)

社区诊断日志和共享 Findings 由 Observer 持久化。社区 Detector 关联 Command 回执与 Ticket 投影以发现持续问题。 [Observer 与 Passport 重构计划](../../migrations/observer-passport.md) · [Findings 迁移和 SQL 取样](../../migrations/evidence/observer-d1.md)

[演进记录索引](roadmap/README.md)

## HTTP 请求日志

Endpoint 的 RequestLogger 为每次 HTTP 请求生成 `http_request_id`，响应头 `x-request-id`、conn assigns、Logger metadata 和 GraphQL context 共用该值。客户端入站同名头会先清除。Console formatter 使用 `:default_formatter`，所有环境保留 `$metadata`。

FrontDesk 成功解析社区后绑定 `community_id`。Schema 在根字段开始及结束清理社区字段，避免同一 operation 的多个社区串用日志归属。异步工作仍需从持久化输入恢复字段。

修改入口时运行 [请求日志测试](../../../backend/api/test/groupher_server_web/request_logger_test.exs)，核对生产格式下的请求起始与完成行、响应头及 assigns，并验证根字段清理仍保留请求 ID。

## 社区日志查询

Dash 的 `/$community/logs` 页面以社区 slug 选择目标，以 login 精确筛选用户。基础读取使用 `logger.read`，按用户检索另需 `logger.user.read`。查询分别经过会话、Passport 和 FrontDesk，领域入口复核 scope 与 actor、社区的一致性。

页面默认显示 Findings。选择发现后，可在原检测窗口和入库截止点内查看证据并打开真实事件详情。证据可以按用户或 Ticket 筛选，命令证据显示检测时和当前的回执状态。切换 Events 可以直接读取、统计和筛选原始日志。 [社区 Findings 验收](../../../backend/api/test/groupher_server_web/query/cms/community_findings_test.exs) · [平台 MCP Insights](../../mcp/roadmap/insights.md)

`pagedCommunityLogs`、`communityLogStats` 和 `communityLog` 共用维度筛选。概览保留完整时间窗，列表查询选区与概览的交集，列表使用时间和事件 ID 的游标。点击刷新时，即使历史选区时间窗不变，也重新读取列表。URL 保存筛选与游标；切换社区重置。事件写入和回放保留稳定 ID，完成关联通过输入同时约束用户和 Ticket。

[Observer 能力入口](../../../backend/api/lib/groupher_server/observer.ex) · [CMS 读取鉴权](../../../backend/api/lib/groupher_server/cms/logs/workflow.ex) · [页面](../../../frontend/core/unit/DsbThread/Logger/index.tsx) · [GraphQL 验收](../../../backend/api/test/groupher_server_web/query/cms/community_logger_test.exs)

数据位于 `observer.diagnostic_events`、`observer.ticket_projection_inputs` 和 `observer.diagnostic_read_audits`。Oban 每日按 `:logger_retention_days` 与 `:logger_read_audit_retention_days` 独立计算事件与读取审计截止点，默认均为 30 天。事件删除时由外键清理关联输入，余项通过 snooze 继续。Ticket feedback 的意图写入保存 `operation_ref` 与发起人身份。Worker 将 `job_id + attempt` 传入确认事务，按社区、任务、尝试和阶段生成稳定事件 ID，同一尝试重投保留首次输入快照。删除意图前保存锁等待、发布耗时及逐条 Ticket 关联。关联写入失败会回滚投影事务，随后尽力单独保存失败事件与已领取输入。已保存的失败历史在后续成功时继续保留，rebuild 在确认前保存 `rebuilt` 事件及输入快照。详情通过 `operation_ref` 与 `job_id` 关联请求和处理阶段，在社区、用户、Ticket 和保留窗口内按时间、任务、尝试和阶段排序。

[批次关联写入](../../../backend/api/lib/groupher_server/cms/logs/batch_events.ex) · [Ticket 消费事务](../../../backend/api/lib/groupher_server/cms/tickets/interaction_intents.ex) · [事务回滚测试](../../../backend/api/test/groupher_server/cms/logs_test.exs)

CMS 保有诊断读取的领域准入与 Command、Ticket 事件构造，Observer 管理存储、查询、审计和留存。Elixir `Logger` 承担通用输出。Ticket 待处理意图使用 `InteractionIntent / InteractionIntents`，表为 `cms.ticket_interaction_intents`。权限 action 为 `logger.read` 和 `logger.user.read`。

见[首版本地验收记录](roadmap/logger-acceptance-20261208.md)及 [Observer 迁移和 SQL 取样](../../migrations/evidence/observer-c1.md)。

统计返回 `{retainedAfter, buckets}`，列表也返回独立的 `retainedAfter`，两个入口均声明自己的可查窗口。首版 component 只支持 `command` 与 `ticket_projection`；HTTP 访问日志仍由 Elixir Logger 输出，HTTP ID 可用于筛选命令事件。

`InteractionIntent.failed` 表示上次自动处理失败，读取端展示 `unavailable`；新输入唤醒或 rebuild 可重新处理并在成功后删除意图，并非永久终止。图表在图外释放、取消指针或窗口失焦时清理拖选起点，键盘选择始终从当前日期开始。

文本筛选在失焦或 Enter 后提交；Ticket ID 和 Operation 必须是完整 UUID，未完成输入和 URL 中的无效 UUID 不发起查询。结束日期按包含当天展示，转换为次日 UTC 零点的排他上界；刷新同时移动概览起止点并保持最长 31 天，列表仍取选区与概览的交集。

Receipt 返回 `command_resolution_pending` 时，提交结果尚未确定，日志记录 `outcome=unknown`、`phase=confirmation` 和 warning 级别，不能据此判断操作已回滚；明确失败才记录 `rolled_back`。

锁等待与发布阶段仅随成功确认事务提交。失败事务会撤销这些成功阶段记录；失败路径尽力独立保存失败事件与输入快照；诊断持久化失败时可能丢失，不承诺保留已回滚阶段的耗时。
