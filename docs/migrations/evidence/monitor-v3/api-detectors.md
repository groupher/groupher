# BE-06B API 检测器

状态：实现中，未执行编译及测试，不代表验收通过。

四条规则采用受控本地 v1 参数：最少 30 个样本，900 秒窗口，每 300 秒调度，等待 120 秒迟到，连续两窗触发及恢复，1800 秒冷却。Server / Execution / Authorization / Slow 触发分别为 100000 / 150000 / 200000 / 250000 ppm，恢复分别为 20000 / 30000 / 50000 / 50000 ppm；中间区间保持。慢阈值严格超过 1000 ms。这些是待受控回归验证的本地策略，不是生产校准结论。

执行及耗时按部署显式注册操作（当前 analysis_trends_overview 和 mixed）分组，未知类别不会创建任意分组；字段授权仅按稳定 Passport action，其他阶段不混入分母。样本不足、未知执行/耗时和采集不可用不恢复问题。每次读取最多 100001 行用于检测上限，超过 100000 返回错误，不截断分母。

完成样本要求真实 completed_at 不空且不晚于 ingested_before。一次 SELECT 同时读取所有分组判断和稳定证据；请求引用实际 UUID，决定使用确定性 UUID 引用并保存实际 bigint ID。后续证据仅按保存引用读取，并重新约束环境和范围，不能实时增添新样本。证据换代由共享 Findings 快照入口校验。

## 已执行验证

2026-12-18：API 四规则 / SourceHealth / Stats / Buckets / APIStats GraphQL 组合 18 passed（3.6 秒）；MCP / API / Scope 组合 24 passed（4.1 秒）；统一 FindingStatus 后 MCP / 显式恢复 / API实际发布回归 13 passed（2.6 秒）；四规则完整发布与恢复 2 passed（1.9 秒），均为隔离测试库。

覆盖固定阈值两侧、30 样本边界、5xx 执行排除、历史未知完成与截止后完成、900 次凭据拒绝、1000/1001 ms、证据引用稳定及跨社区拒绝、JSON持久化后detectedRecord恢复、真实两窗发布及缺窗后两窗恢复。健康注入只用于受控规则测试，不冒充真实 Worker 传输验证或生产校准。截止时未完成样本会使规则不可用，保留旧状态，不按遗漏分母恢复。

SDL 已生成；warnings-as-errors 编译通过。Style 发现本模块与父Measurement的require顺序，ApiQuery已修；父Measurement由主代理修复。最后补充的 Detector validity/sample_count 元数据及SourceHealth全局本源RPC复用尚待005迁移后的联合复验，不将之前结果冒充这些新增行的验证。

## API Findings GraphQL 权限矩阵

新增真实 Schema 用例 `test/groupher_server_web/api_findings_scope_matrix_test.exs`，通过 `--no-compile` 执行 3 项全部通过（3.3 秒），原始结果保存 `.playwright/monitor-v3/be07-api-findings-matrix.log`。独立环境夹具经实际检测两窗口发布社区 A、社区 B、平台三个 API Finding；覆盖资格使用受控 callback，证据持久化与 GraphQL 读取为真实路径，不能将该夹具声称为生产流量校准。

- 六个 Findings roots：平台/社区各自的分页、详情和证据；另检验两种独立 groups roots。
- 社区 A/B 仅有 `api.monitor.read` 的不同操作者只能读取本社区；仅有 `api.monitor.platform.read` 的操作者只能走平台字段，不能借全局权限进入社区。
- 无权限操作者在列表、详情、证据、groups 和直接 Record 均被拒绝；API 单来源权限不能读取 MCP/Logs 字段。
- API root 拒绝同社区 MCP Finding 身份，跨社区 Finding / snapshot 组合也被拒绝。Finding→Evidence→Record 均重查范围与来源；平台直接 Record 允许当前平台身份，社区 Record 不接受平台权限替代。
- API 证据通过真实 GraphQL 返回 `detectedRecord.recordId/recordType/occurredAt/status`，验证落库 JSON 的固定键和时间恢复。社区证据 30 条完整，平台 60 条证据依照最大 50 条分页展示首批，不绕过分页上限。
