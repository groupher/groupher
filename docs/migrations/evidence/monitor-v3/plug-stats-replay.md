# BE03 / BE05 真实 Plug 与完整统计读取证据

## 执行边界

2026-12-18 在 Monitor V3 工作树执行 `PlugStatsReplayTest`：通过真实浏览器会话创建 API Credential，经 `MonitorApiPlug` 的 JSON 解析、RequestLogger、GraphQL Execute、Authorize、Passport 和 resolver 路径发出 100 次请求，随后从公开 `Monitor.api_stats` 读取。所有夹具使用独立 `monitor_environment=plug-stats-f470a67f-1a9c-4e22-9fdf-7aa6c0095d9f`，查询同时约束自己的社区；没有依赖数据库全局为空。

请求中 90 次执行成功、10 次 resolver 返回执行错误，均 HTTP 200。真实归属与完成事实全部落库；Stats 返回 `numerator=10, denominator=100, ratio_ppm=100000, state=available`，服务错误率为零。覆盖没有通过受控 callback 绕过。为满足真实完成截止点的严格半开语义，测试等待实际时钟跨秒，未篡改完成时间。

## P95 可比性

将上述 100 条 API 请求的实际 `duration_ms` 逐条作为同样本 MCP 摘要，经 `Monitor.mcp_call_record` 保存，通过公开社区 `Monitor.mcp_view(:overview, ...)` 读取。API 与 MCP 使用同一组整数耗时、同一发生时间和社区，均约束当前唯一环境。两者结果均为 `15.499999999999956ms`，测试还独立按排序后第 95 / 96 项的连续插值核验。

这证明相同样本上的聚合算法和读出一致，不声称 API 与 MCP 在真实生产中的执行耗时分布相同；该 MCP 摘要是同样本算法对照，不冒充 Worker 实际投递回放。

## 完整 Stats 实际 SQL

在 `Monitor.api_stats` 调用之前挂载 Repo query telemetry，调用返回后解除。包括权限边界内同步数据库访问、快照复核、缺失检测、聚合与分桶；采样不含夹具写入、创建 credential 和之后的独立断言。四次读取均断言结果正确。原始逐条 SQL 保存于 `.playwright/monitor-v3/be07-producer-and-plug-stats.log`。

| 入口              | SQL 次数 | 总耗时 µs | 数据库执行 µs |
| ----------------- | -------: | --------: | ------------: |
| 请求汇总          |        4 |    147744 |         99545 |
| 决定汇总          |        4 |     48109 |         40613 |
| 请求汇总及 2 个桶 |        5 |     16292 |         10670 |
| 决定汇总及 2 个桶 |        5 |      2785 |          1810 |

请求汇总的 4 条分别为：选集版本 checksum、请求未完成/授权审计缺口、请求率与连续 P95 聚合、选集版本复核。决定汇总的 4 条分别为：决定选集 checksum、同范围请求缺口、阶段/action 分组聚合、决定选集版本复核。

启用 2 桶后缺口改为一次 bucket-rank 分组，指标增加一次 bucket-rank 分组，因此均为 5 条；未逐桶重复查询。明细模型未全量读入应用内计算统计。

首两次为冷态、后两次为热态，不能用这些时间宣称分桶更快；这是本地代表性正确性和 SQL 取证，不是生产 P95、容量或并发预算。

## 验证结果

- `MIX_ENV=test mix compile --warnings-as-errors` 通过。
- ProducerHealth 协议、MCP 显式恢复、SourceHealth 拓扑与隔离、真实 Plug Stats 共 8 项通过，4.7 秒。
- 测试入口：`test/groupher_server/monitor/api/plug_stats_replay_test.exs`。

## 100k 规模与证据体积

在 BE08 直接来自不可变原始备份的独立副本 B 升到 007 后，独占运行 `ScaleEvidenceTest`，1 项通过，47.2 秒。唯一环境 `api-scale-a646e649-18d0-494e-b1cb-52a465c49bb3` 自建 100000 条请求（每批 1000）。没有依赖已有测试数据，没有修改原始备份、dev 或其他环境，测试后由 BE08 统一回退/恢复。

| 操作                   | 总耗时 µs | SQL 次数 | 数据库执行 µs |
| ---------------------- | --------: | -------: | ------------: |
| 100k 请求 Stats 汇总   |    593799 |        4 |        546123 |
| 100k 请求 Stats + 2 桶 |   1267407 |        5 |       1254172 |

这批历史合成请求发生在新进程启动之前，因此真实 Stats 覆盖资格为 `coverage_started_late`，未通过 callback 假装完整覆盖；Stats 仍准确报告已观察总数 100000。聚合、快照复核与分桶 SQL 实际执行，非仅对原始 Measurement 函数计时。

规则发布部分显式使用受控覆盖 callback，连续三个 300 秒步长窗口都处理完整 100000 样本。耗时分别 1731141 / 8577274 / 20485592µs。Finding 实际保存 100000 个稳定 refs 与 100000 个 detected snapshots；未截断证据、未缩小分母。

| 实际存储/响应                           |     字节 |
| --------------------------------------- | -------: |
| `pg_column_size(Finding 整行)`          | 14020904 |
| `pg_column_size(evidence_refs)`         |  1600020 |
| `pg_column_size(evidence_metadata)`     | 12420414 |
| 第三窗口 `DetectorState.group_baseline` | 15759452 |
| Evidence 50 条分页 JSON                 |    49819 |

第三窗口需保存前一版完整证据基线，实际成本明显上升。以上是容量和持久化成本证据，不声称达到生产性能预算；基线约 15.8MB、Finding 约 14MB 与第三窗口约 20.5 秒须纳入后续规模预算，不能通过静默截断掩盖。原始日志：`.playwright/monitor-v3/be08-api-scale-100k.log`。
