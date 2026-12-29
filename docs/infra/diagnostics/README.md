# Diagnostics

> 状态：current

日志、MCP 和 API 的查询授权、检测与问题处置见 [Monitor 模块指南](../../monitor/README.md)。
[Observer 与 Passport V2](../../migrations/observer-passport-v2.md) 记录范围授权和问题分组的实施过程。[Monitor V3](../../migrations/monitor-v3.md) 说明三来源监控设计与数据库迁移。

领域错误由 ErrorCat 构造，HTTP 和 GraphQL 边界转换为对外响应。站点服务监控由 Status Worker 承担。修改错误协议或服务探测时，分别从对应入口验证。 [Catalog 声明与运行时 API](error-catalog.md) · [领域错误](../../architecture/error-cat.md) · [错误目录测试](../../../backend/api/test/groupher_server/error_cat_test.exs) · [Status Worker](../../../ops/status/README.md) · [探测目标定义](../../../ops/status/src/probes.ts) · [探测测试](../../../ops/status/src/status.test.ts)

社区日志和共享 Findings 由 Monitor 持久化。社区 Detector 关联 Command 回执与 Ticket 投影以发现持续问题。 [Monitor 与 Passport 重构计划](../../migrations/observer-passport.md) · [Findings 迁移和 SQL 取样](../../migrations/evidence/observer-d1.md)

[演进记录索引](roadmap/README.md)

## 范围与来源

社区 Dashboard 的 `/$community/logs` 和平台 Dashboard 的 `/mcp-insights` 都从问题或选定来源进入。
Passport 先确定可用范围，Monitor Gate 再按当前部署、范围和来源约束读取。详情、证据和游标
各自校验其所属范围。平台和社区独立从原始记录计算发现。

| 来源 | 社区授权                                       | 平台授权                                                         |
| ---- | ---------------------------------------------- | ---------------------------------------------------------------- |
| Logs | `logger.read`；用户检索另需 `logger.user.read` | `logger.platform.read`；用户检索另需 `logger.platform.user.read` |
| MCP  | `mcp.community.read`                           | `mcp.insights.read`；处置、产品关联另需 `mcp.insights.manage`    |
| API  | `api.monitor.read`                             | `api.monitor.platform.read`                                      |

托管 MCP Worker 仅从 Phoenix 已验证的响应元数据接收社区 ID；旧调用或未知归属调用仍可用于
平台统计。API HTTP 请求与根字段准入决定分别计数，按服务端请求 ID 关联。
`GraphQL.ApiObservation` 在执行前投影实际根字段，处理别名、fragment 和 skip，独立解析所有
服务端已注册 API 字段的目标。仅全部目标确认属于同一社区时绑定请求，部分失败、全部失败及
resolver 异常仍保留此事实；混合社区、未知目标不从凭据授权集合或成功字段子集推断归属。
字段审计失败不影响业务和归属，`access_complete=false` 单独标明决定采集缺口。

API 用量预留重放核对环境、凭据和授权集合。响应补写只更新同环境、同凭据的未完成行，
原子保存首次 `completed_at`、HTTP 状态、耗时、执行结果及错误摘要；重放不能覆盖结果或
已确认目标。预留失败拒绝执行，诊断失败保留业务响应。执行结果区分成功、部分失败、全部失败、
未执行和未知，HTTP 200 不代表 GraphQL 成功；错误只保留有界分类和数量，不保存原始变量、文档
或错误消息。历史新增列保持空值，不以发生时间猜测完成时间。

`before_send` 描述响应生成，不能证明客户端收到。异常和超时经真实错误响应回调完成；连接
关闭可在回调之后发生，仍保留首次生成结果。进程被强杀或响应回调未运行时可能留下未完成预留，
不得把它算作完成或成功。监控留存为 30 天，计量清理另保护未完成及当前 UTC 月内凭据用量。

采集结果通过 `[:groupher, :monitor, :collection]` Telemetry 发出，`Monitor.Collection` 在独立 ETS
保存本节点覆盖起点、活动、成功及失败。范围仅使用已经确认的社区，API/MCP 决定按 mode 隔离，
社区不会收到平台未知归属或失败数量。节点重启会重置覆盖；这不是集群累计指标，也不能用没有活动
推断采集正常。查询和页面健康展示尚在 V3 后续批次实施。
[采集合同与验证](../../migrations/evidence/monitor-v3/api-collection.md) ·
[API Persist 测试](../../../backend/api/test/groupher_server/monitor/api/persist_test.exs) ·
[真实 GraphQL 采集测试](../../../backend/api/test/groupher_server_web/api_observation_test.exs)。
API 记录读取走 `Monitor.page_api_observations/4` 和 `Monitor.api_observation/4`。请求与决定各自
使用稳定身份、筛选和完整计数；详情重新约束真实范围后才关联。签名分页冻结完成可见边界，
集合变化明确失效；身份筛选另需授权。详见 [API 读取合同与回归](../../migrations/evidence/monitor-v3/api-reading.md)。

[Webhook 投递](../../posthouse/README.md) 仍由 Posthouse 规划，目前没有真实投递可供观察。

问题时间分组使用首次建档时间，旧问题缺少可靠时间时显示为未知。Events 和 Traces 按发生时间
分组。时间边界由浏览器按本地自然日换算成 UTC 后提交，组计数对当前授权及筛选后的完整结果计算。
严重程度和影响按检测器结果派生。工单未知影响单独显示，MCP 参数问题用调用数而非受影响用户数表示。

Monitor 使用 PostgreSQL `monitor` schema。生产启动必须显式设置非空 `MONITOR_ENVIRONMENT`，值应延续原部署环境身份（例如 `production-cn`）；旧环境变量及权限 action 不提供兜底。切换前停止旧版入口与调度，执行[命名迁移](../../../backend/api/priv/repo/migrations/20261218000200_rename_observer_to_monitor.exs)，再同步启动 API、Worker 与 Dash。原地改名保留对象与记录身份，持久化授权和任务参数同事务迁移；本地升级、回退及备份恢复证据见 [BE-02 演练](../../migrations/evidence/monitor-v3/naming-plan.md)。生产切换尚未执行。

## HTTP 请求日志

Endpoint 的 RequestLogger 为每次 HTTP 请求生成 `http_request_id`，响应头 `x-request-id`、conn assigns、Logger metadata 和 GraphQL context 共用该值。客户端入站同名头会先清除。Console formatter 使用 `:default_formatter`，所有环境保留 `$metadata`。

FrontDesk 成功解析社区后绑定 `community_id`。Schema 在根字段开始及结束清理社区字段，避免同一 operation 的多个社区串用日志归属。异步工作仍需从持久化输入恢复字段。

修改入口时运行 [请求日志测试](../../../backend/api/test/groupher_server_web/request_logger_test.exs)，核对生产格式下的请求起始与完成行、响应头及 assigns，并验证根字段清理仍保留请求 ID。

## 社区日志查询

命令通过 `Monitor.record_log/1` 写入，社区查询通过 `Monitor.read_logs/4` 读取，保留任务调用 `Monitor.prune_logs/3`。[表名迁移](../../../backend/api/priv/repo/migrations/20261218000100_rename_observer_log_tables.exs)原地重命名两个日志表、索引和约束。切换时先排空旧版 API 和 Worker，再迁移并启动新版。回退时先停止新版，在该迁移为最新版本时回滚一步，再恢复旧版，避免进程访问已改名的表。

Dash 的 `/$community/logs` 页面以社区 slug 选择目标，以 login 精确筛选用户。基础读取使用 `logger.read`，按用户检索另需 `logger.user.read`。查询分别经过会话、Passport 和 FrontDesk，领域入口复核 scope 与 actor、社区的一致性。

页面默认显示 Findings。选择发现后，可在原检测窗口和入库截止点内查看证据并打开真实事件详情。证据可以按用户或 Ticket 筛选，命令证据显示检测时和当前的回执状态。切换 Events 可以直接读取、统计和筛选原始日志。 [社区 Findings 验收](../../../backend/api/test/groupher_server_web/query/cms/community_findings_test.exs) · [平台 MCP Insights](../../mcp/roadmap/insights.md)

`pagedCommunityLogs`、`communityLogStats` 和 `communityLog` 共用维度筛选。概览保留完整时间窗，列表查询选区与概览的交集，列表使用时间和事件 ID 的游标。点击刷新时，即使历史选区时间窗不变，也重新读取列表。URL 保存筛选与游标；切换社区重置。事件写入和回放保留稳定 ID，完成关联通过输入同时约束用户和 Ticket。

[Monitor 能力入口](../../../backend/api/lib/groupher_server/monitor.ex) · [CMS 读取鉴权](../../../backend/api/lib/groupher_server/cms/logs/workflow.ex) · [页面](../../../frontend/core/unit/DsbThread/Logger/index.tsx) · [GraphQL 验收](../../../backend/api/test/groupher_server_web/query/cms/community_logger_test.exs)

数据位于 `monitor.log_events`、`monitor.ticket_projection_inputs` 和 `monitor.log_read_audits`。Oban 每日按 `:logger_retention_days` 与 `:logger_read_audit_retention_days` 独立计算事件与读取审计截止点，默认均为 30 天。事件删除时由外键清理关联输入，余项通过 snooze 继续。Ticket feedback 的意图写入保存 `operation_ref` 与发起人身份。Worker 将 `job_id + attempt` 传入确认事务，按社区、任务、尝试和阶段生成稳定事件 ID，同一尝试重投保留首次输入快照。删除意图前保存锁等待、发布耗时及逐条 Ticket 关联。关联写入失败会回滚投影事务，随后尽力单独保存失败事件与已领取输入。已保存的失败历史在后续成功时继续保留，rebuild 在确认前保存 `rebuilt` 事件及输入快照。详情通过 `operation_ref` 与 `job_id` 关联请求和处理阶段，在社区、用户、Ticket 和保留窗口内按时间、任务、尝试和阶段排序。

[批次关联写入](../../../backend/api/lib/groupher_server/cms/logs/batch_events.ex) · [Ticket 消费事务](../../../backend/api/lib/groupher_server/cms/tickets/interaction_intents.ex) · [事务回滚测试](../../../backend/api/test/groupher_server/cms/logs_test.exs)

CMS 构造 Command、Ticket 事件并复核业务资源。Monitor Gate 校验 Logs 读取，Monitor 管理存储、查询、审计和留存。Elixir `Logger` 承担通用输出。Ticket 待处理意图使用 `InteractionIntent / InteractionIntents`，表为 `cms.ticket_interaction_intents`。权限 action 为 `logger.read` 和 `logger.user.read`。

见[首版本地验收记录](roadmap/logger-acceptance-20261208.md)及 [Monitor 迁移和 SQL 取样](../../migrations/evidence/observer-c1.md)。

统计返回 `{retainedAfter, buckets}`，列表也返回独立的 `retainedAfter`，两个入口均声明自己的可查窗口。首版 component 只支持 `command` 与 `ticket_projection`；HTTP 访问日志仍由 Elixir Logger 输出，HTTP ID 可用于筛选命令事件。

`InteractionIntent.failed` 表示上次自动处理失败，读取端展示 `unavailable`；新输入唤醒或 rebuild 可重新处理并在成功后删除意图，并非永久终止。图表在图外释放、取消指针或窗口失焦时清理拖选起点，键盘选择始终从当前日期开始。

文本筛选在失焦或 Enter 后提交；Ticket ID 和 Operation 必须是完整 UUID，未完成输入和 URL 中的无效 UUID 不发起查询。结束日期按包含当天展示，转换为次日 UTC 零点的排他上界；刷新同时移动概览起止点并保持最长 31 天，列表仍取选区与概览的交集。

Receipt 返回 `command_resolution_pending` 时，提交结果尚未确定，日志记录 `outcome=unknown`、`phase=confirmation` 和 warning 级别，不能据此判断操作已回滚；明确失败才记录 `rolled_back`。

锁等待与发布阶段仅随成功确认事务提交。失败事务会撤销这些成功阶段记录；失败路径尽力独立保存失败事件与输入快照；诊断持久化失败时可能丢失，不承诺保留已回滚阶段的耗时。
