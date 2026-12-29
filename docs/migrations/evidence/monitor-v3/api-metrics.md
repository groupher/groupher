# API 指标与读取合同

本记录说明 BE-05 本地实现及已取得证据；综合权限、升级恢复与浏览器验收仍由 BE-08 / FE-03 完成。

## 共同资格

`Monitor.API.Workflow.selection/4` 提供列表与统计共用的权限和时间选集。社区来自已采集的真实目标，不从凭据授权集合推断。`Eligibility` 同时供 `Measurement` 与四类 API Detector 使用，防止页面和检测器出现两套分母。

| 指标               | 分子                                 | 分母与排除                                                                       |
| ------------------ | ------------------------------------ | -------------------------------------------------------------------------------- |
| HTTP 服务端错误率  | 500–599                              | 已完成、已可见、HTTP 100–599 的请求；不混入决定                                  |
| GraphQL 执行失败率 | partial_failed、failed               | HTTP 小于 500 且明确执行 succeeded/partial_failed/failed；排除未执行、未知和 5xx |
| 慢请求比例         | 耗时严格大于受控阈值                 | 合格且非负的完整耗时样本，缺耗时不推作 0                                         |
| 字段授权拒绝率     | field_authorization deny             | field_authorization allow + deny；无效凭据与其他阶段不进入分母                   |
| P95                | 原始有效耗时的 percentile_cont(0.95) | 不对每日分位取平均，不把三根字段请求算三次                                       |

比例以 numerator / denominator / nullable ratioPpm / state / reasons 返回。零合格样本是 NO_SAMPLES、比例 null；覆盖不可靠是 UNAVAILABLE、比例 null，保留已观察数量。来源无活动、保留截断、启动晚于窗口、未完成、未知执行、耗时缺失、决定缺失、拓扑不明和独立采集失败分别表达。前三准入阶段只采拒绝，不能由现存行数构造完整准入拒绝率。

## 时间与聚合

窗口为 UTC 半开区间。前端传入本地日界线换算出的 UTC 显式桶；后端验证连续、有序、最大 96 桶，每桶不超过 48 小时，允许 DST 的 23 / 25 小时日。未来尚未观测桶 total 为 null，observedTotal 保留真实观察数量。

总体与各桶直接查询同一原始选集。请求与决定各用分组聚合，不逐桶重复数据库查询。统计开始与结束都校验签名选集版本；完成补写、迟提交、排序或可见集合变化使旧快照明确失效。

## 本地证据

- 共享统计 / Workflow / Collection 核心回归已通过；Stats 与 UTC 桶专项 7 项通过，真实 Schema Stats 专项通过。
- 真实凭据经 Plug / Absinthe 的 90 成功 + 10 执行失败回放，Stats 为 10/100；API / MCP 对同一 100 个耗时样本得到相同 P95。SQL 数量及原始测量见 [回放证据](plug-stats-replay.md)。该小规模回放用于口径验证，不作生产性能预算。
- 既有 100,000 行分页聚合规模测量见 [API 读取](api-reading.md) 与 [计划记录](api-query-performance.json)。它测量列表版本摘要，不能冒充完整 Stats 大规模性能验收。
