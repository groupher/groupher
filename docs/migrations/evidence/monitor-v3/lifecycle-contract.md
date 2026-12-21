# Monitor 检测生命周期当前用法

状态：current。描述当前工作树实现，专项验收与待整合边界见 [实施记录](lifecycle.md)。

## 写入与状态权威

`Monitor.finding_scan/3` 先构造 UTC 半开窗口，再通过 `Findings.Attempt.begin/4` 短事务登记唯一身份、递增序号、规则版本、目标窗口及deadline。检测在事务外读取；`Workflow.publish/5` 重新锁定状态并主动核验身份、running状态、期限、窗口、入库截止、规则版本和成功进度，原子提交 Findings、分组账本及最近成功窗口。查询错误或发布回滚通过独立条件更新回写失败，过期或被替代的失败不会覆盖新成功。

检测器返回 `{:ok, %{groups: groups, policy: policy, validity: validity, sample_count: count}}`。`validity` 为 `:valid | :insufficient | :unavailable`；`sample_count` 来自实际窗口聚合，不能用候选数或执行成功代替。每个group明确提供source/component/reason/outcome/sample_count；outcome为hit/recovered/hold/insufficient/unavailable，命中时可附candidate。policy显式给出step_seconds、trigger_windows、recovery_windows、cooldown_seconds。

`Findings.Lifecycle` 是active与连续窗口计数的唯一权威。当前窗口的任何修订从进入窗口前完整组集合重算；消失的组按insufficient处理。人工status与status_version单独管理。样本不足、采集不可用、窗口不相邻不会拼接连续贡献。规则版本变更重新累计。同窗修订不重复通知或延长冷却；冷却不阻止active和证据更新。

MCP新发布复查仍由ReleaseReview进行独立证据资格核验，结果进入同一Lifecycle。人工处置问题主证据保留，recurrence快照独立；复查写入与普通检测共享active判断。同窗修订使用窗口前的复查快照，人工status_version变化时不会覆盖新处置。

## 读取与采集资格

`Monitor.Summary.read(range, source, actor, facts, opts)` 先校验Gate，返回当前active_total、最多三条recent_findings、detector_runs、运行窗口runtime及source_health。active_total不受运行窗口过滤。`Findings.Runs.read/3` 将当前Attempt和最近成功窗口、规则版本、可判断性分别表达；running已过deadline时即呈现expired，无需等待清理。

Logs入口通过独立Collection报告activity/写入失败；事务内不提前宣称提交成功。Logs和MCP检测器在来源覆盖无法核实时返回unavailable并保留真实样本数，不能发布触发或恢复。测试的coverage函数注入仅表示受控领域条件，不能作为真实端到端采集证据。

## 修改与验收入口

核心实现为 `backend/api/lib/groupher_server/monitor/findings/{attempt,workflow,lifecycle,persist}.ex`，读取入口为`monitor/summary.ex`、`findings/runs.ex`。代表性测试为`attempt_v3_test.exs`、`lifecycle_v3_test.exs`、`lifecycle_persistence_v3_test.exs`、`detector_metadata_v3_test.exs`、`summary_v3_test.exs`及MCP原领域回归。真实两连接交错验证旧失败与新成功顺序，修订测试验证证据与人工状态恢复，SQL证据与结果持续登记于实施记录。
