# Monitor

> 状态：current

本文描述 Monitor V3 当前工作树实现；本地专项通过、最终联合验收与生产部署是不同状态，交付进度见 [实施记录](../migrations/evidence/monitor-v3/progress.md)。

Monitor 将业务日志、托管 MCP 调用、API 请求及准入决定保留为可定位的事实，提供按社区或平台授权的记录、统计、问题和证据。Analysis 负责业务分析；Passport 决定读取范围；Monitor Gate 校验实际来源与目标，Findings Lifecycle 决定问题是否活跃，人工处置单独记录。

## 入口与模块职责

| 能力                   | 实现与真实调用方                                                                                                                                                                                                                                        |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 业务日志及Ticket输入   | [Logs](../../backend/api/lib/groupher_server/monitor/logs.ex)；[CommandEvents](../../backend/api/lib/groupher_server/cms/logs/command_events.ex)把可信请求上下文映射为日志字段                                                                          |
| 托管工具调用与投递健康 | [Mcp](../../backend/api/lib/groupher_server/monitor/mcp.ex)、[ProducerHealth](../../backend/api/lib/groupher_server/monitor/mcp/producer_health.ex)；Worker负责调用摘要及独立生产端健康                                                                 |
| API请求及阶段决定      | [API](../../backend/api/lib/groupher_server/monitor/api.ex)、[Access](../../backend/api/lib/groupher_server/monitor/access.ex)；HTTP与GraphQL采集分别保留传输及业务执行事实                                                                             |
| 统计与趋势             | [API.Stats](../../backend/api/lib/groupher_server/monitor/api/stats.ex)；[API GraphQL](../../backend/api/lib/groupher_server_web/schema/monitor/api.ex)公开社区/平台分页、详情和Stats                                                                   |
| 检测、处置及证据       | [Findings](../../backend/api/lib/groupher_server/monitor/findings.ex)、[Workflow](../../backend/api/lib/groupher_server/monitor/findings/workflow.ex)、[Lifecycle](../../backend/api/lib/groupher_server/monitor/findings/lifecycle.ex)                 |
| 来源摘要及执行状态     | [Summary](../../backend/api/lib/groupher_server/monitor/summary.ex)、[Runs](../../backend/api/lib/groupher_server/monitor/findings/runs.ex)；[Sources GraphQL](../../backend/api/lib/groupher_server_web/schema/monitor/sources.ex)每来源独立授权和失败 |

统一Facade为 [Monitor](../../backend/api/lib/groupher_server/monitor.ex)。三来源字段、记录身份与公开命名见 [数据合同](../migrations/evidence/monitor-v3/data-contracts.md)。

## 常用读取

API记录用`Monitor.page_api_observations(range, actor, facts, opts)`，opts包含`record_type: :requests | :decisions`和UTC `after/before`。用`api_observation`按record_type/record_id读取详情；关联请求与决定分别鉴权，拥有决定的读取权不会自动取得其他社区请求。

`Monitor.api_stats(range, actor, facts, opts)`与记录共享筛选和快照资格，支持显式时间桶，返回分子、分母、ratio_ppm、指标state及reasons。server_error_rate是HTTP 5xx占已知HTTP状态样本；execution_failure_rate只使用资格明确的执行样本；slow_request_rate按有耗时样本和阈值计算；authorization_rate只使用API根字段allow/deny，渠道拒绝分别列出。未知、缺失、未完成或采集覆盖不可靠不填成零。P95使用相同资格和窗口，桶也独立核验覆盖。实例与SQL证据见 [API指标](../migrations/evidence/monitor-v3/api-metrics.md)和[真实Plug回放](../migrations/evidence/monitor-v3/plug-stats-replay.md)。

`Monitor.source_summary(range, source, actor, facts, opts)`使用`source: "logs" | "mcp" | "api"`和UTC `from/until`。`active_total`及最多三条`recent_findings`表示当前问题；runtime表示所选运行窗口；detector_runs表示最近尝试和最近成功窗口；source_health表示采集资格。运行窗口不裁剪当前活跃问题。问题分组与分页各自读取，total覆盖完整同一选集，分页位置和集合版本绑定。

## 检测与人工处置

`Monitor.finding_scan(scope, detector, options)`先登记Attempt身份与deadline，再在事务外查询，最后持锁核验身份/status/deadline/窗口/cutoff/version和成功进度后原子发布。检测返回groups/policy/validity/sample_count，执行成功与样本充分性分开。失败通过独立条件更新记录，旧失败不能覆盖新成功。

同窗口修订始终从进入窗口前完整组集合重算，不能重复追加命中次数；消失或不足的组不会被当作恢复。连续触发、连续恢复和冷却按规则声明；冷却只控制通知资格，问题与证据继续更新。MCP新发布复查也进入共享Lifecycle；人工Resolved/Ignored、状态版本与主证据独立保留。细节见[生命周期合同](../migrations/evidence/monitor-v3/lifecycle-contract.md)。

Collection与SourceHealth在监控数据库之外保存采集健康事实，Logs入口失败和MCP生产端投递失败不会因数据库不可用而被伪装成零流量。生产拓扑须显式验证。来源覆盖不可证明时检测器返回unavailable，不发布触发或恢复；测试中的coverage注入只代表受控条件。

## 命名与验证

运行时领域为Monitor，数据库prefix为monitor。共享类型使用FindingStatus、FindingSort、FindingCategory、FindingSeverity、MonitorPeriod等，不新增来源专用副本。Logs公开字段是requestId，可信内部Logger metadata仍用http_request_id；该字段只负责请求关联，不替代eventId/callId/recordId。

代表性测试包括`monitor/attempt_v3_test.exs`、`lifecycle_persistence_v3_test.exs`、`detector_metadata_v3_test.exs`、`summary_v3_test.exs`、`finding_query_v3_test.exs`、`monitor/api/plug_stats_replay_test.exs`及`cms/logs_test.exs`。本地生命周期/查询/日志联合62项通过，真实Plug与生产端健康8项通过；完整后端、BE08备份副本B、FE联合场景与生产部署以总体记录为准，不能由专项通过推断完成。

## 交付后 Review 修订

采集故障以有界时间历史按实际查询窗口核验；超出健康历史的范围保持不可用。Logs 的具体持久化失败与逐项权威恢复可以形成判断，空集合不能证明无异常。Ticket 和 Command 的当前输入需与历史未解决证据共同核对，缺失历史不能当作恢复。

Attempt 执行状态与成功结果新鲜度独立；旧完成窗口按当前调度及迟到预算呈现 stale，即使新尝试正在运行或已经失败。成功发布的最后条件更新核验数据库当前时间，超期时整笔发布回滚。API Evidence 的 detectedAt 绑定证据生成时间；MCP 的证据成员在检测时固定，成员修订使旧token及列表游标失效。列表、详情、摘要使用相同快照绑定，公开DTO不返回私有引用或快照。

MCP嵌套检测时间继承父级已授权范围。按login检索在来源读取权限之外另需现有 `logger.user.read` 或 `logger.platform.user.read`，覆盖Traces、Overview、Feedback及Evidence。具体回归及本地验证结果见[Review修复记录](../migrations/evidence/monitor-v3/review-fixes.md)。

MCP定时任务使用已闭合15分钟计算窗，授权率再核验前一个15分钟基线；入库截止点取本次实际执行时间，支持同窗迟到修订。30天为记录留存而非调度计算窗。Collector重启后需先获得完整窗口覆盖，在来源健康、正常调度且样本充分时，覆盖暖机加调度等待约最多30/45分钟；最低样本和比例阈值未放宽，生产流量校准仍另行进行。
