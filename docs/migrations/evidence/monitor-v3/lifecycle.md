# BE-06A 生命周期与 BE-07 摘要实施记录

状态：本工作树实现与专项验收通过；尚未合入或生产验收。总体交付状态由 [progress](progress.md) 统一登记。[当前生命周期用法](lifecycle-contract.md) 说明入口与职责。

## 实现结果

- `Attempt.begin` 短事务登记身份、递增序号、版本、窗口与deadline；检测查询在事务外运行。发布重新持锁主动核对身份/status/deadline/from/until/ingested_before/version及成功进度，过期发布无需等清理先运行。
- 查询失败及发布回滚后独立条件回写失败；条件仅匹配当前running身份。旧失败不能覆盖新成功，失败回写自身不可用时发独立Telemetry。
- Lifecycle统一决定active、连续触发/恢复窗口和通知资格。insufficient/hold/unavailable不拼接贡献。冷却与active分开，同窗同版本修订不重复通知、不延长冷却。
- `group_baseline` 保存进入窗口前完整组集合及证据/人工版本/复查快照；首次恢复、新增、消失组均按基线重算。recovered也撤回本次先前计算证据；新组撤回后last_confirmed_at为空。规则版本变更重新累计连续贡献。
- MCP所有active写路径共用Lifecycle。人工Resolved/Ignored保留status/status_version/主证据；不足和失败不清空可信复发。ReleaseReview同窗修订先还原窗口前复查字段，避免把本次首次计算recurrence误当历史可信快照保留。
- Detector成功执行、Detector可判断性、分组判断、active、人工status分别表达。生产返回统一groups/policy/validity/sample_count，无候选列表旧形状。样本数来自真实聚合，不能用非空候选或attempt成功代替。
- Summary先Gate授权，当前active_total独立于运行窗口，recent_findings最多3且裁剪私有证据；Runs给出Attempt状态、期限、版本、最近成功完整窗口、资格和样本数。未清理超期running在DTO呈现expired。
- Logs入口独立Collection报告activity/写入失败，事务内不提前报成功；Command元数据缺失报告未知归属失败。Logs/MCP覆盖不可证明时评估unavailable、保留样本数且禁止触发/恢复。社区只得到未知归属资格时间，不取得平台失败计数。

## 数据库

- `20261218000400`：Attempt及窗口账本、Finding分组评估字段；本任务dev/test均迁移通过。
- `20261218000500`：Detector evaluation_status/sample_count；test迁移通过，dev交主代理批次统一推进。
- `20261218000700`：最近成功窗口completed_from；test迁移通过0.0秒，dev交主代理批次统一推进。
- 006 Logs字段迁移由主代理负责；本轮62项在test已到007时执行。没有drop/reset数据库，原pre-V3备份不变。

## 最终专项证据

日志：`.playwright/monitor-v3/be06a-final-specialists.log`。

62 passed，0 failures，8.5秒（async1.5秒、sync7.0秒）。包含Attempt、纯Lifecycle、持久化Lifecycle、DetectorMetadata、原Findings、原MCPFindings、Summary、新FindingQuery以及CMS Logs共九个文件。

覆盖真实两独立数据库连接的两个强制顺序：新窗口先成功后旧任务失败不能覆盖；同修订新身份先发布后旧身份晚发布只能stale且hits只贡献1次。另覆盖未清理的超期尝试拒绝发布、发布回滚后新身份重试、规则版本重计数、恢复后修订反转/不足/消失、首次新增撤回、MCP新发布首次复发后补正常样本的同窗快照撤回、Resolved/Ignored人工状态稳定、无样本但任务成功独立insufficient，以及有真实Logs样本但来源覆盖未证明时unavailable。

受控SQL归因：Summary真实领域入口4条SQL，端到端1347µs，各SQL265/221/240/271µs，分别是Runs、窗口Logs计数、active计数、有界recent列表。夹具规模小，此结果不代表生产p95。MCP既有批量复查SQL条数断言在同轮通过。

测试后仅补了Summary公开health的未知归属时间判断：当attribution_failure_at>=运行窗口from时返回unavailable/reason attribution_unavailable；由主代理下轮统一format/compile拾取。这一小补丁不冒称已纳入上述62项执行。

## 交付边界

本代理未提交、未push、未开PR、未改主工作区。测试中的coverage函数注入只表示受控规则条件；真实生产拓扑、Worker覆盖与生产样本阈值不以该注入冒充端到端证明。最后的全量回归、dev统一迁移/启动、GraphQL/UI和生产验收由主代理整合。

## 锁等待跨deadline的最终回归

staged review发现`Workflow.publish/5`在进入事务前读取now，随后取得DetectorState锁可能等待并跨过deadline，锁后仍用旧now错误发布。最小修复将`DateTime.utc_now(:second)`移到`Persist.lock_state`成功之后，期限检查使用锁内当前时间；人工状态、成功窗口、覆盖资格和失败独立回写合同保持。

新增真实两连接回归：一连接持有DetectorState行锁，发布连接已开始；以`pg_blocking_pids`确认它确实等待该持锁连接，跨下一个UTC秒边界后由持锁事务写入已过期期限再释放。最多等待约一个秒边界，不靠长sleep、不提高timeout。

- 旧已编译代码先运行LifecyclePersistence，精确结果7/8：新用例要求expired，实际却是`{:ok, %{result: :applied, findings: 1}}`，实证检出缺陷。
- 修复后运行LifecyclePersistence 8项及Attempt 2项，10/10通过，1.9秒；expired后上次成功进度、分组账本及Finding均不变。`warnings-as-errors`编译通过，命令局部`ERL_FLAGS='+S 4:4'`，test pool5。
- 原始日志分别为`.playwright/monitor-v3/be08-lock-deadline-before.log`、`be08-lock-deadline-after.log`、`be08-lock-deadline-compile.log`。这是先红后绿专项，不是完整后端通过证明。第二轮完整后端3556/3558、2失败仍由主代理保留真实记录。

## 原因分类及Cache测试边界

公共finding_scan的已知采集覆盖错误映射为collection_unavailable，真实pending请求造成的样本缺口映射为sample_coverage_incomplete，其他查询错误仍为query_failed。实际连续两窗发布active后分别触发这些失败，验证Attempt失败仅更新尝试、旧成功时间/评估/group ledger/Finding完全保持；相关12项通过2.0秒，日志`be08-attempt-reasons.log`。

Cache原文件独立fresh进程10项通过；随后仅测试fixture改为专属监督pool和唯一key，实际Helper.put expire_sec:1的expiration=1000、立即命中、persist确定未到期、expire_at已知过去真实缺失均保留，10项通过1.3秒。命令局部`ERL_FLAGS='+S 4:4'`，未提高TTL或timeout，**未改生产Cache实现**。日志`be08-cache-fresh-focus.log`及`be08-cache-deterministic-focus.log`。原因12项、Cache10项、锁等待10项各自是独立焦点，不合并冒充一轮完整后端结果。
