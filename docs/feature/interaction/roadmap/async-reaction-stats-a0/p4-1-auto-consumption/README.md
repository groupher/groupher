# P4.1 自动联合消费与故障恢复

> 状态：historical


## 判定

通过。两个定向功能用例均通过，ExUnit seed 335444，2 passed、0 failures，耗时 19.3 秒。本轮正式性能窗口数为 0。

P1 A 组完整 Plug GraphQL 路径、原 Gate、Receipt、Fact、同事务可靠 InteractionEvent 和私人状态读取保持不变。P1 与 P3 冻结源码、GraphQL 文档及配置的哈希在本轮前后均核对通过，沿用 P0 的前台 SQL 证据。

## 实际自动运行路径

- 测试监督树在首个业务请求前启动原 G4 BackgroundScanner、实际 Oban Dispatcher、Stats、Preview Worker。沿用前台普通连接池 20、后台池 2、队列并发 1/2/1、扫描周期 50 ms。
- 新增 P4.1 专用 SourceScanner GenServer，各用例在首个业务请求前固定 Article→Analysis target 映射并启动。每 50 ms 发现未交接源事件，单批最多 500 条，按原 AnalysisSource.dispatch 事务交接；出现回滚时按 20/40/80/160/200 ms 退避，最大退避 200 ms。源事件由数据库读取，前台无需新增写入口。
- 复用独立 AnalysisRecovery GenServer，以其原 consume、检查点计算和发布路径自动推进，AnalysisRepo 普通连接池 2，扫描周期 50 ms。
- G4 的 dispatched 是 Dispatcher 确认，Stats 以逐事件待办完成确认，Preview 以 requested/applied 确认，Analysis 以相同 event_id 的持久入账内容、consumed 状态和自身进度确认。Analysis 采用独立来源扫描。
- 测试只发 GraphQL 业务请求、读取现有状态、预置隔离目标映射及控制提交前故障开关。解除开关只执行 atomics.put，扫描进程随后按原定时器重试。观察函数不调消费接口，不主动 enqueue、Flush、改库或唤醒消费者。

## 正常及故障恢复

| 用例 | 有效变化 / 源事件 | 逐事件入账 | Adds / Removes / Net | Stats Count / Bitmap | Preview | 判定 |
|---|---:|---:|---|---|---|---|
| 正常加撤、交错、旧命令重放及无变化 | 4 / 4 | 4 | 3 / 1 / 2 | 2 / 2 | 2 个最近有效成员、顺序正确 | 通过 |
| Analysis 交接回滚期间 | 3 / 3 | 0 | 未交接 | 1 / 1 | 1 个有效成员 | 隔离成立 |
| 解除故障后的静默恢复 | 同一批 3 / 3 | 3 | 2 / 1 / 1 | 1 / 1 | 同一成员、版本不变 | 通过 |

正常组的同一用户先点赞后撤赞，另外两名用户留下有效成员。每次请求返回及持久化 Receipt 都核对 commandId、outcome、目标和当前私人 Fact。同一个旧 commandId 返回原 CHANGED 确认但当前私人状态为 false，无变化请求为 UNCHANGED。两者无新增源事件或重复 Analysis 动作。

两组逐事件核对源事件 ID、operation_ref、用户、动作、UTC 小时、Analysis delta、consumed。最终 Stats 成员精确匹配 Fact，Count 与 Bitmap 基数相等，Preview 成员及顺序、requested/applied 对账通过。Analysis 使用真实小时桶，不改变事件发生时间。

两组 AnalysisRecovery 均自动发布一次闭合区间检查点，锚点小时 499378，已闭合截止小时 499379，闭合值 0。两组业务事件位于小时 499379，当前小时按源完整度和已聚合账本读回有效值 2/1。当前小时读回的 complete 仅表示此次查询范围内已提交来源已入账且聚合清洁，该小时尚未闭合；未提前发布未来小时检查点。

## 故障时间线及自动重试

| 项目 | 正常组 | 故障组 |
|---|---:|---:|
| 停止互动至首次观测全部完成 | 974 ms | 1,349 ms |
| 故障开启期间真实交接回滚 | 0 | 6 |
| 停止互动至首次观测隔离成立 | N/A | 1,000 ms |
| 解除故障至首次观测全部追平 | N/A | 341 ms |
| 追平后有界只读观察跨度 | 408 ms | 465 ms |
| 追平后额外空扫描 | 7 | 7 |

以上为本地小样本的单调时钟观测值。源事件发生时间和请求开始、响应确认分别保存于证据。观察标记是首次满足条件的采样时间，不作为逐事件真实发布时刻或性能预算验收依据。

故障组的六次回滚均来自真实交接事务 before_commit 注入。每次失败后事务返回并释放锁，调度退避实际请求依次为 20、40、80、160、200、200 ms。最后一次回滚完成后保持故障开关，确认源待交接 3、Analysis ledger 0、待聚合 0、当前查询 partial/null；同时 Stats 和 Preview 已完成。解除故障后没有新互动，没有重启或主动调度。下一次原定时扫描交接 3 个同一源事件，AnalysisRecovery 自动消费 3 个事件，当前查询 complete、value=1。

| 消费者 | 正常组自动完成 | 故障组自动完成 | 最终待办 | 重复业务效果 |
|---|---|---|---:|---:|
| Dispatcher | 1 个实际 Oban job | 1 个实际 Oban job | 0 | 0 |
| Stats | 1 个实际 job、发布 1 次、revision=1 | 1 个实际 job、发布 1 次、revision=1 | 0 | 0 |
| Preview | 1 个实际 job、发布 1 次、revision=1 | 1 个实际 job、发布 1 次、revision=1 | 0 | 0 |
| AnalysisSource | 3 次提交，4 条入账 | 6 次回滚、1 次自动成功，3 条入账 | 0 | 0 |
| AnalysisRecovery | 自动消费 4，闭合 checkpoint 1 次 | 自动消费 3，闭合 checkpoint 1 次 | 0 | 0 |

故障解除前后的 Stats/Preview 内容、版本、发布次数完全一致。两组追平后继续只读观察，源事件及 ledger 不变，累计转移和消费量不变，未出现重复发布或入账；各 Oban 队列完成 job/attempt 增量均为 1。

## 证据与复现

- [正常完整证据](evidence/normal.json)
- [故障保持期](evidence/fault-held.json)
- [自动恢复及静默观察](evidence/recovered.json)
- [测试日志](evidence/runner.log)
- [源文件及原始日志 SHA256](evidence/manifest.json)

完整原始采样 NDJSON 保留在 A0 checkout 的 .playwright/interaction-a0/p4-1-auto-20261220-01/，含 normal、fault、recovered 及各阶段 idle 观察。每轮只读观测包含来源派发、Stats/Preview 进度、Analysis ledger、当前和闭合读取、进程统计、故障尝试时间线，超时也会保留采样。原始运行目录唯一，所有历史证据保留。

运行位置为 /Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher/backend/api。HEAD 27025a9753034cdaa73a4b31097c2248b8844998，使用该 checkout 已登记隔离 test 库 groupher_groupher_d6af7f10_d6af7f107ce11860_test，复用已有本地 Mix 依赖与构建缓存。

复现需新建 A0_P41_REPORT 独立目录，SCENARIO_GRAPHQL_DIR 指向该 checkout 的既有完整 GraphQL 文档目录：

    MIX_ENV=test TEST_REF_ISOLATED=1 A0_P41_AUTO=1 SCENARIO_GRAPHQL_DIR=/path/to/graphql A0_P41_REPORT=/path/to/new-report mix test test/performance/interaction_a0/p4_1_auto/auto_test.exs --include performance

测试进程结束，监督树退出，原 Runtime 的 on_exit 恢复测试 Repo 配置；隔离测试数据及日志保留以供复核，未重建或删除数据库。共享 Dev Hub、产品代码、正式表结构及迁移未改动。

## 边界

独立自动来源扫描已具备同源交接、独立确认和故障后自主追平的功能证据。未验证持续负载、长期稳态、积压规模、生产成本、逐事件发布可见百分位、Analysis 来源扫描进程重启或其他消费者的联动。此次采用固定目标映射，仍未验证生产订阅注册与删除生命周期。

P4.2、P4.3、P5、A1 未启动。
