# Monitor

> 规划中的[积压诊断](../architecture/roadmap/event-hub-observability.md)从 E4 的 EventHub 只读查询开始，分列未派发事件、WorkItem 和落后目标，按已接入来源分别展示 Subs 扫描和 Messaging 投递。未接入与零积压分开显示。Monitor 历史采集独立交付，不阻塞业务切换。这些指标尚未接入。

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

`Monitor.api_stats(range, actor, facts, opts)`与记录共享筛选和快照资格，支持显式时间桶，返回分子、分母、ratio_ppm、指标state及reasons。server_error_rate是HTTP 5xx占已知HTTP状态样本；execution_failure_rate只使用资格明确的执行样本；slow_request_rate按有耗时样本和阈值计算；authorization_rate只使用API根字段allow/deny，渠道拒绝分别列出。未知、缺失、未完成或采集覆盖不可靠不填成零。P95使用相同资格和窗口，桶也独立核验覆盖。未完成/准入不完整的样本资格查询使用同一request_id、credential_id和已授权用户选集，选集之外的在途请求不能压制当前指标。实例与SQL证据见 [API指标](../migrations/evidence/monitor-v3/api-metrics.md)和[真实Plug回放](../migrations/evidence/monitor-v3/plug-stats-replay.md)。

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

Attempt 执行状态与成功结果新鲜度独立；旧完成窗口按当前调度及迟到预算呈现 stale，即使新尝试正在运行或已经失败。成功发布的最后条件更新核验数据库当前时间，超期时整笔发布回滚。API Evidence 的 detectedAt 绑定证据生成时间；MCP 的证据成员在检测时固定，成员修订使旧token及列表游标失效。列表、详情、摘要使用相同快照绑定，公开DTO不返回私有引用或快照。Evidence自动切换到新快照并成功读回后，社区和平台MCP视图都明确提示已回到最新快照第一页；与留存过期提示分开。API证据过期仅由当前固定成员是否实际缺失或超出留存判断，不依据问题累计first_seen_at。API快照失效的Retry清空分页位置，网络错误仍原页重试。

浏览器自然日的每个日期边界独立构造，支持午夜跳时；当天MCP记录的结束时间限制在固定可见锚点，历史日期保留完整半开窗口。

MCP嵌套检测时间继承父级已授权范围。按login检索在来源读取权限之外另需现有 `logger.user.read` 或 `logger.platform.user.read`，覆盖Traces、Overview、Feedback及Evidence。具体回归及本地验证结果见[Review修复记录](../migrations/evidence/monitor-v3/review-fixes.md)。

MCP定时任务使用已闭合15分钟计算窗，授权率再核验前一个15分钟基线。每次对每个范围和Detector先修订最近窗口，再按时间升序最多处理4窗；查询前读取Collector与Producer水位，pending窗口不能被新窗口越过。重启后已无法证明覆盖的旧窗口保持unavailable并允许向前追平，不能据此恢复问题。入库截止在读取水位后取下一整秒，避免已经确认的微秒级提交被过早截止排除。30天是记录留存；最低样本和比例阈值未放宽，生产流量校准仍另行进行。

Logs将尚需权威核验的身份保存在私有`evidence_metadata.outstanding`，与不可变证据成员、原始记录留存分开。新失败仍能发布，旧未知身份继续保留；新失败恢复不能替旧未知身份宣告恢复。同窗修订使用进入窗口前的组基线。Evidence按固定成员读取，历史成员可以早于当前计算窗起点，但仍受社区、环境、截止和留存约束。

API结果有效截止由下一新窗口的步长及迟到边界、实际Oban Cron时刻、默认Attempt预算计算；当前配置下，正常对齐的调度窗口有效至完成窗口后720秒。仅推进completed_until才能推进结果新鲜度，迟重试的succeeded_at不能续期。

存量升级新增两次数据迁移，不改写历史迁移。MCP原始、复发及DetectorState嵌套快照显式记录证据成员是否完整；Evidence的`evidenceComplete`与表示留存丢失的`evidenceExpired`分别表达。旧样例不能被实时记录补造成完整历史。Logs迁移初始化尚需核验的身份；无法重建的身份明确保存unknown。升级和恢复证据见[第二轮Review修复](../migrations/evidence/monitor-v3/review-r2-fixes.md)。

MCP原始与复发Evidence使用固定成员；`evidenceComplete`明确成员资格，`evidenceExpired`只描述留存，不因未过期就推断完整。存量样例通过一次性迁移标记incomplete，不实时补造历史成员；人工重开保留复发快照完整性。当前合同及升级回归见[第二轮证据资格](../migrations/evidence/monitor-v3/review-round2-mcp-evidence.md)。

## 第三轮调度与留存修订

MCP的`scheduler_until`是独立派生调度游标，completed/attempt继续保存实际执行事实。初始化在30天留存边界内取实际首个Call与可信投递前沿所在半开窗中较早的起点，随后与当前公开扫描的真实进度同步；每次先修订最近窗，再按升序最多4窗。历史明确失败、未知归属或截断导致的不可补证窗保持unavailable但允许向后推进；当前pending或未验证前沿不能被当作已完成。游标CAS保护旧任务，递归不越过latest。

一次迁移按每个历史until/cutoff分别求bound再max：已知截止普通ceil，未知截止严格下一闭窗，旧NULL及人工快照不改。不在运行时猜测旧格式。Logs跨不足窗口持续依据生命周期inactive排除已恢复身份。MCP部分留存丢失通过evidenceExpired表达，evidenceComplete保留原成员资格；first_seen较老本身不代表当前快照缺失。真实链路与升级恢复见[第三轮修复](../migrations/evidence/monitor-v3/review-r3-fixes.md)。

## 第四轮乱序投递与历史窗口资格

社区首次被较晚Call发现时，更早的Call可能仍在途。新范围的调度起点同时参考最早可见Call、已核验Producer前沿与30天留存边界；前沿所在的UTC 15分钟半开窗仍需等待确认，不能固定回退一窗或让晚到数据永久落在游标之后。初始化取得的SourceHealth复用于首窗，后续每窗仍在样本读取前核验；每范围每Detector每Job最多4窗，CAS与Attempt发布保护保持原合同。

Collector自身覆盖、Producer当前状态与窗口资格分别判断。`SourceHealth.local`保留Collector事实，`producer.state`保留pending/failed；`Mcp.ProducerHealth.qualify`按`coverage_from <= from`且`confirmed_until >= until`核验指定窗口。已确认的旧窗可在新请求仍pending或失败时计算，前沿落在窗内或之前则不可判断健康、恢复或盲跳。授权率的当前与基线窗分别核验；拓扑未验证、采集失败、未知归属、健康历史截断、留存截断等保护保持有效。

来源摘要仍显示当前pending/failed为unavailable及原原因；这与完整旧窗的runtime coverage可用并不矛盾。Worker不新增投递重试，Phoenix不把pending/failed全局改为healthy。两端共用实际Worker报告夹具，真实Job覆盖乱序、连续Cron、Lifecycle及Evidence；见[第四轮复审验收](../migrations/evidence/monitor-v3/review-r4-fixes.md)。

## 第五轮首次资格未知的初始化保护

没有历史DetectorState的新范围，在首次Collector或Producer资格不可验证时，不执行检测发布，也不写Scheduler、Attempt或Completed进度。单个Scheduler扫描返回source_unavailable，Oban Job汇总仍可成功结束，当前健康仍由SourceHealth和Summary真实表达；健康恢复后重新根据可见Call、可信前沿与留存初始化。已有进度继续沿用原CAS/Attempt及四窗上限，不回拨事实，不增加投递重试或迁移。

Worker/Phoenix共享合同测试逐份消费state与offset对应的报告，三个时间字段统一平移，状态、协议、身份与计数全部保留；自由构造的额外状态变化使用独立helper。见[第五轮验收](../migrations/evidence/monitor-v3/review-r5-fixes.md)。
