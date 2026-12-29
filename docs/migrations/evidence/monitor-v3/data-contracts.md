# BE-01 三来源字段与命名合同

状态：当前工作树实现核对完成；旧名生成资产问题已在最终重生成后复查闭环。本文记录源码、Schema与公开DTO实际映射，不以旧方案代替已实现行为。整体BE08/FE验收未据此完成。

## 记录身份与请求关联

| 来源/种类     | 数据库存储与稳定身份                                                                             | 公开DTO / GraphQL                                                                              | 请求关联及限制                                                              |
| ------------- | ------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------- |
| Logs          | `monitor.log_events.event_id` UUID，Ticket输入按event_id关联                                     | `event_id` → `eventId`，详情按eventId定位                                                      | `request_id` → `requestId`；可能为空，不用它替代eventId                     |
| MCP           | `monitor.mcp_calls.call_id` UUID；重投使用同一call_id                                            | `call_id` → `callId`，详情按callId定位                                                         | `request_id` → `requestId`，工具摘要与HTTP链路关联，可为空                  |
| API requests  | `monitor.api_requests.id`内部UUID；`request_id`服务端请求关联身份                                | `record_type: :requests` → `REQUESTS`，`record_id`取request_id → `recordId`；同时公开requestId | 请求与决定按可信requestId关联；服务端生成响应事实不代表客户端已收到         |
| API decisions | `monitor.credential_access_events.id` bigint；API视图仅mode=api                                  | `record_type: :decisions` → `DECISIONS`，`record_id`为十进制字符串 → `recordId`                | 同一requestId可以有多个阶段/根字段决定；recordType+recordId才是唯一记录身份 |
| Findings      | `monitor.findings.finding_id` UUID；按environment/scope/detector/source/component/reason唯一分组 | `finding_id` → `findingId`，附snapshotToken                                                    | 保留稳定组身份，不以requestId或某条证据替代问题ID                           |

请求ID可信入口是 [RequestLogger](../../../../backend/api/lib/groupher_server_web/request_logger.ex)生成/注入的`conn.assigns[:http_request_id]`及Logger metadata `:http_request_id`。Web Context和内部日志metadata保留这个名字；[CommandEvents](../../../../backend/api/lib/groupher_server/cms/logs/command_events.ex)显式映射为持久化`request_id`，Schema公开`requestId`。公开`httpRequestId`已退出目标合同，不能做兼容别名。

API请求内部UUID与公开recordId有不同用途：[Query.present](../../../../backend/api/lib/groupher_server/monitor/api/query.ex)以request_id作为请求recordId；检测证据内部仍引用UUID，保存内部record_id和检测时detected_record。决定的bigint身份以确定性UUID作为证据引用，metadata记录真实整数ID。下钻公开API记录仍使用recordType+公开recordId，不向客户端暴露该内部证据编码。

## 公共字段逐层映射

Elixir DTO采用snake_case，Absinthe GraphQL及TS使用camelCase；枚举使用Schema定义的大写表示。

| 事实     | Logs                                                         | MCP                                                            | API                                                                       |
| -------- | ------------------------------------------------------------ | -------------------------------------------------------------- | ------------------------------------------------------------------------- |
| 发生时间 | occurred_at→occurredAt，UTC                                  | occurred_at→occurredAt；另有insertedAt                         | requests.occurred_at；decisions.inserted_at投影为occurredAt               |
| 耗时     | duration_ms→durationMs，可空                                 | duration_ms→durationMs，非空                                   | requests.durationMs可空；decisions无请求耗时                              |
| 业务结果 | event/component/outcome/level/phase                          | tool/result/failureStage/failureField/errorCode/upstreamResult | HTTP status独立于executionStatus；决定保留stage/action/result/reason      |
| 关联身份 | operationRef/jobId/attempt；Ticket inputs含changeId/ticketId | mcpRelease/apiRelease/client/clientVersion/transport           | requestId；执行operationType/rootFieldCount/accessComplete                |
| 执行结果 | outcome由实际日志事件声明                                    | result独立于upstreamResult                                     | succeeded/partial_failed/failed/not_executed/unknown；HTTP200不能推断成功 |
| 详情关联 | relatedEvents与inputs按同范围读取                            | 单callId Trace                                                 | relatedRequest及relatedDecisions各自重新校验授权，不跨社区扩大权限        |

公开Schema入口：[Logs DTO](../../../../backend/api/lib/groupher_server_web/schema/cms/logs.ex)、[MCP DTO](../../../../backend/api/lib/groupher_server_web/schema/monitor/mcp.ex)、[API DTO](../../../../backend/api/lib/groupher_server_web/schema/monitor/api.ex)。禁止在DTO添加未经裁剪的输入、凭据或原始HTTP正文。

## 问题、执行与采集健康

| 维度         | 字段                                                                                                                                                                   | 含义                                                                                     |
| ------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| 人工处置     | status/statusVersion/dispositionAt/dispositionRelease                                                                                                                  | OPEN/RESOLVED/IGNORED与乐观版本；不由一次检测的候选有无推断                              |
| 活跃性       | active                                                                                                                                                                 | 共享Lifecycle根据连续触发/明确恢复判断，独立于人工状态                                   |
| 组评估       | evaluationStatus/sampleCount/lastConfirmedAt                                                                                                                           | HIT/RECOVERED/HOLD/INSUFFICIENT/UNAVAILABLE，样本数与最近可信确认时间                    |
| Detector资格 | detectorRuns.evaluationStatus/sampleCount                                                                                                                              | `valid/insufficient/unavailable`字符串，执行成功不等于样本充分                           |
| 当前尝试     | attemptStatus/attemptId/attemptSequence/attemptVersion/attemptFrom/attemptUntil/attemptIngestedBefore/attemptStartedAt/attemptDeadline/attemptFinishedAt/attemptReason | running/succeeded/failed/expired；未运行为never_run。过期限时直接呈现expired，不依赖清理 |
| 最近成功     | ruleVersion/completedFrom/completedUntil/completedIngestedBefore/succeededAt                                                                                           | 只有成功发布事务推进；失败保留上次可信评估与成功窗口                                     |
| 来源健康     | sourceHealth.state/verified/reportScope/observedSince/lastFailureAt/reason                                                                                             | OBSERVED/NOT_OBSERVED/UNAVAILABLE，NODE/CLUSTER。社区无平台节点及失败计数                |

共享类型为FindingStatus、FindingSort、FindingCategory、FindingSeverity、FindingEvaluationStatus、FindingImpact、MonitorPeriod、MonitorPeriods、MonitorPeriodCount。API类别为API_SERVER/API_EXECUTION/API_AUTHORIZATION/API_PERFORMANCE；impact单位REQUESTS或DECISIONS，Logs为COMMANDS/TICKETS，MCP为CALLS。旧来源专用状态/排序类型不保留。

[Summary Schema](../../../../backend/api/lib/groupher_server_web/schema/monitor/sources.ex)提供六个来源摘要：community/platform × logs/mcp/api。activeTotal表示当前完整活跃选集，recentFindings最多三项，不受runtime的from/until裁剪。Groups是完整同筛选选集的独立查询；列表total也不是当前页长度。来源各自鉴权、加载与失败。

## API Stats口径与快照

| 指标                  | 分子 / 分母                                                                                                                   |
| --------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| serverErrorRate       | HTTP5xx / 已知HTTP100–599状态的完成样本                                                                                       |
| executionFailureRate  | partial_failed或failed请求 / HTTP<500且executionStatus为succeeded/partial_failed/failed的请求；5xx、not_executed、unknown排除 |
| authorizationRate     | mode=api且stage=field_authorization的deny / 该阶段allow+deny；无效凭据、Origin等前置拒绝不混入                                |
| slowRequestRate / P95 | 超过slowThresholdMs的请求 / 非负且非空耗时样本；P95使用相同资格                                                               |

每个比率返回numerator、denominator、ratioPpm、state、reasons。AVAILABLE与NO_SAMPLES不同；覆盖不可靠、未完成、未知执行结果、缺失耗时或根字段决定不完整时UNAVAILABLE，ratioPpm为空。实际计数仍保留，不把未知补零。前置阶段可列计数，但其拒绝率声明DENIED_ONLY_STAGE不可用。

API筛选使用recordType/after/before，Summary使用from/until；均为UTC半开窗口。snapshotToken/cursor绑定来源、范围、筛选、固定可见截止、留存与集合版本；请求完成时间晚于固定可见截止不能混入旧快照。相同时间记录用稳定身份排序，不能只靠timestamp断言最新。桶明确windowStart/windowEnd，每桶独立判断资格与coverage；不跨桶填零。实现依据：[Eligibility](../../../../backend/api/lib/groupher_server/monitor/api/eligibility.ex)、[Presentation](../../../../backend/api/lib/groupher_server/monitor/api/presentation.ex)、[Stats](../../../../backend/api/lib/groupher_server/monitor/api/stats.ex)。

## 最终旧名扫描

扫描范围为backend/api/lib、config、backend/mcp/src、frontend/core、frontend/dash/src、ops、scripts，排除依赖和构建产物；查找旧Observer领域namespace、共享旧类型与公开httpRequestId。只读执行，无mix或数据库操作。

- 未发现运行时代码中的GroupherServer.Observer、Web Schema/Resolver.Observer、DBPrefix.observer、ObserverPeriod、ObserverSeverity、McpFindingStatus/McpFindingSort领域引用。
- `scripts/monitor-v3/identity-fixture.exs`中的GroupherServer.Observer.Rehearsal刻意构造迁移前Oban值，属于身份往返验收夹具，保留。
- Repo的scenario_query_observer、CMS锁的transaction_observer是通用测试/测量钩子；浏览器IntersectionObserver/ResizeObserver/MutationObserver/PerformanceObserver及TanStack QueryObserver均不是旧监控领域名，不改。
- 初扫发现`frontend/core/lib/graphql/generated/monitor/graphql.ts`有13处httpRequestId类型与嵌入Document，涉及社区/平台Logs、详情和证据；已通知主代理及前端代理。最终SDL/codegen重生成后复扫为0处，Schema、当前Monitor UI与生成资产统一requestId；未手工改生成文件。
- 内部http_request_id属于上述可信上下文映射，不作为旧公开名漏改。历史migrations与Observer设计/演练文档保留原语义，不盲替换。

## 验证与交付边界

本地生命周期/摘要/查询/Logs联合62项通过，8.5秒，包含真实两连接乱序、同修订替代、超期未清理、无样本成功、人工处置和MCP复发修订。Summary4条SQL/1.347ms为小夹具实测，不代表生产p95。真实Plug Stats与ProducerHealth等8项通过；HTTP100次含10失败的口径及API/MCP耗时对照见[回放记录](plug-stats-replay.md)。本文件字段审计不重复运行mix。

完整BE08数据库副本B/最终回归及FE三来源联合浏览器场景仍由主代理登记。文档不将受控coverage注入、单个页面截图或类型检查等同于端到端采集完整性和生产验收。新入口统一从[Monitor指南](../../../monitor/README.md)进入；历史设计保留以便追溯。
