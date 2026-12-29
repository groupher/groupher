# 第三轮 MCP 调度修复

基线 `c736180f4`。负责历史不可补证窗口导致永久停住，以及新社区首批调用全部迟到、没有 DetectorState 时的发现和起算边界。

## 真实入口先红后绿

`r3-job-red.log`：原6项通过，新增5项全部失败。collection_failed、attribution_unavailable、health_history_truncated 三种历史原因都停在W1，不能到达仍pending的W2；新社区900秒和26小时全批迟到没有形成应有Finding。用例走真实Job、Repo、SourceHealth、ProducerHealth协议、Lifecycle和Evidence，不注入通过的coverage函数。

`r3-integrated-first.log`：原6项、留存2项、迁移2项通过；上述历史原因3项、新社区Global缺Finding2项，以及新追加的公开非Job scan后Job永久stale组合共6项失败。未修改这些业务断言去制造通过。

最终 `.playwright/monitor-v3/r3-job-focused-green.log`：**12/12通过、0失败、2.3秒**。完整综合回归由主代理另行记录，不能由12项推断。

## 当前游标与资格合同

DetectorState.scheduler_until 是独立UTC调度游标，不修改历史completed/attempt时间和Finding证据。存量非对齐时间的迁移由升级证据单独记录。每次调度读取现有游标和当前写入者的实际attempt/completed进度，取两者与其15分钟向上对齐值的最大起点，避免公开非Job扫描已推进后仍从旧游标永久stale。这是当前writer事实同步，没有版本判别或旧接口兜底。

新scope按本环境/社区留存范围内真实Call的最早发生时间定位首个闭窗；不能直接从最新窗起算。社区发现从旧1天改为MCP同一30天留存范围，并保留Finding/State联合发现。每scope/Detector单Job仍最多4窗；游标超过当前闭窗时不扫描未来。

只有当前真实发布applied、scope/detector、真实旧游标、当前成功window/cutoff均仍匹配，CAS才更新调度游标。旧任务、stale结果、并发已推进的游标不能倒写。

- 历史窗口存在已证明的采集失败、未知归属失败、健康历史截断或留存截断，继续保持unavailable，不能把旧窗改成healthy或据此恢复问题；可向后推进，避免永久停在已不可补证的窗口。
- 新窗口若仍producer pending或资格未知，继续停住；历史不可补证不等于允许盲跳未确认的新窗口。
- 每窗在读取样本前取得真实SourceHealth/Producer水位；当前与授权基线分别核验同一预读报告。内部revision cutoff取读取后下一整秒及上次cutoff下一秒的最大值，确保同秒立即重试或健康资格改善不会被旧秒精度快照判成已发布。仅用于已闭窗、已核验生产者的内部修订，没有放宽公开查询时间限制、调度阈值或执行deadline。
- 新鲜度继续使用实际完成窗口，不以本次补算的succeeded_at续期旧结果。

## 覆盖组合

三种历史故障都验证W1 unavailable能够推进至W2；W2 pending时不能越过，水位恢复后W2六条失败形成Finding和六条真实Evidence，W3不足保持活跃。新社区用例分别覆盖900秒与26小时首批六条全部迟到，且Global/Community的次数、固定refs和实际Evidence call_id集合一致。公开Monitor.finding_scan在既有调度游标之后前进W2，后续Job仍能正确到W3。

## 实际 SQL 成本

本次真实Repo telemetry包含完整Job的Global/Community及两个Detector，也包含BEGIN/COMMIT和游标CAS；不是单Detector成本或生产P95。未引入100/1000历史scope压测作为本轮阻塞。

| 场景            | SQL事件 | Job总耗时 | SQL执行合计 | SQL总耗时 | 排队合计 |
| --------------- | ------: | --------: | ----------: | --------: | -------: |
| 四窗追平        |     254 |  51.544ms |    31.544ms |  32.908ms |  1.222ms |
| 原窗修订healthy |     134 |  25.572ms |    15.762ms |  16.336ms |  0.518ms |
| 原窗修订pending |     134 |  25.954ms |    15.909ms |  16.484ms |  0.522ms |

四窗操作分布为BEGIN32/COMMIT32/INSERT32/SELECT94/UPDATE64；原窗两组均BEGIN16/COMMIT16/INSERT18/SELECT48/UPDATE36。新游标与完整修订需要额外SQL，不能把本次正确性修复宣称为SQL减少。原始脱敏JSON以`R2_MCP_JOB_SQL`前缀保留在本次日志中，前缀沿用测量工具，不代表旧轮次结果。

最终成熟Monitor172/0、追加升级5/0、完整空库3610/0及同批原生9/9通过；原始备份890实际Job、恢复869指纹与运行恢复均已完成。统一证据见[第三轮验收](review-r3-fixes.md)。
