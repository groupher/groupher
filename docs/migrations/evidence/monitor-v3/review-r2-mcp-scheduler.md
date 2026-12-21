# 第二轮 P1-03：MCP 调度迟到补算

基线 `324725cbe`。产品仍通过 `Jobs.McpFindings.perform/1` 使用 UTC 当前时间；`perform_at/1` 仅将同一 Job 的时钟显式化，回归不直接调用 Findings.scan 或手动修订。

## 先红后改

`mcp_job_coverage_review_test.exs` 新增两项真实 Repo、Job、Lifecycle 和 Evidence 联调：首轮仅4个参数失败样本，分别使用可信 healthy 和 pending Producer 协议；最后2条调用随后提交，下一次 Job 已跨入下一闭窗。旧实现直接推进新窗，未重算原窗，两个业务断言在 `.playwright/monitor-v3/r2-initial-red.log` 失败后才修改 Scheduler。

## 当前调度合同

- 15分钟窗口不等于记录留存。每个环境/社区/Detector 复用现有 DetectorState，先重算最近 Attempt/完成窗口，再按时间升序推进，每次最多4个窗口（包含旧窗重算）。剩余工作下一次 Job 继续。
- 调度先取得真实 Collector/Producer 覆盖证明，再执行样本查询。查询之后的 ACK 不追认先前查询完整。内部入库截止在证明取得后取下一整秒，避免已提交记录的微秒时间落在被截断的秒截止之后。公开查询的当前时间限制不变。
- pending 或未知资格的可恢复窗口保留 unavailable，并停在该窗口；后续 Job 自动补算。阈值、最低样本量、权限和采集资格均不放宽。基线覆盖仍独立核验。
- Collector/Producer 重启后覆盖起点已越过旧窗，或旧窗已超留存时，旧窗明确 unavailable，不能触发或确认恢复；允许继续向后追平，避免永远停在无法证明的历史窗口。原问题与证据保持。
- 社区发现包含 DetectorState 的社区 ID，只有不足/失败而没有 Finding、调用已滑出发现窗口的社区仍能继续调度。
- 本合同依赖可信 Producer 的 ACK/confirmed_until：完整水位之前的合法在途调用必须包含在该证明中。任意时间伪造已确认水位之前的 occurred_at 不属于无限历史回补承诺；不建设完整执行历史系统。
- freshness仍按完成窗口而非 succeeded_at；补算旧窗不会刷新旧结果的新鲜度。现有1020秒预算对应900秒Cron间隔与120秒执行预算。

## 验证边界

两项新增测试都要求下一真实 Job 在 pending 时不推进原窗，healthy 后旧窗达到6条阈值并发布6个稳定 Evidence 成员；随后模拟 Collector 覆盖起点重置，验证不能追溯的旧窗不会阻塞向新窗推进，也不会错误关闭已有 Finding。最终专项及综合回归结果由主代理统一记录。

## 本轮真实 SQL 测量

`.playwright/monitor-v3/r2-monitor-final.log` 的 `R2_MCP_JOB_SQL` 由原生 Repo telemetry 对完整 Job 本进程实测，包含 global/community 两个 scope、各两个 Detector 的查询与事务控制语句；fixture 创建和后续测试读回不计入。不能把下表解读为单个 Detector 的 SQL 次数、严格性能预算或生产 P95。

| 场景                           | SQL总数 | Job总耗时 | SQL执行合计 | SQL总耗时含解码等 | SQL排队合计 |
| ------------------------------ | ------: | --------: | ----------: | ----------------: | ----------: |
| 原窗修订，初始healthy不足      |     126 |  19.330ms |    11.269ms |          11.714ms |     0.389ms |
| 原窗修订，初始pending          |     126 |  19.712ms |    11.691ms |          12.174ms |     0.441ms |
| 无Finding历史社区，4窗有界追平 |     196 |  53.716ms |    35.521ms |          36.311ms |     0.712ms |

原窗修订两组的操作分布均为 BEGIN16、COMMIT16、INSERT18、SELECT48、UPDATE28；4窗追平为 BEGIN28、COMMIT28、INSERT28、SELECT76、UPDATE36。BEGIN/COMMIT也算SQL事件；这是完整Job及重复/不足样本分支的真实成本，没有为了压低数字排除事务操作。固定4窗上限由完成窗口断言验证，不提高阈值、执行预算或规模。

最终 Monitor 整合：162项通过、0失败，60.4秒（async2.9秒、sync57.5秒），包含上述6项真实Job回归及 SQL 测量；原始日志为`r2-monitor-final.log`。完整后端与浏览器回归另行记录，不能由领域通过推断。
