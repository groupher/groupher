# A0.4-a Stats 协议原型

状态：已取得 A0.4-a 原型与成本观测；六组对照162窗及最终证据核验已结束，整体决策为不进入A1。原型观测不代表性能预算通过。实验代码只在性能测试显式 require，不注册生产运行路径。

## 实际边界

`a0_facts` 用 target_id、actor_id 唯一键及 active 状态行协调同关系并发，保留不活跃行。这是原型选择，与现行物理删除事实的实现有差异；最终六组对照必须统一 Fact 合同，不得把此处数字直接当作 G1～G4 结果。`a0_receipts` 是简化协议，未接入正式 Receipt、身份和 Gate；因此只能验证其本地原子性。

前台实验事务：Receipt 唯一认领及锁 → 原意图校验 → recovery 返回或 new 过载回滚 → 本人 Fact 唯一键与行锁 → 有效变化事件 → Receipt 完成。前台不读写 Stats 或发布凭证。回滚在 Fact 和事件写入之后注入。

后台实验事务：首建独立发布凭证 → FOR UPDATE 锁凭证 → 领取目标事件 → 用新语句查询 Fact → Bitmap → Count → 版本凭证 → 发布事件 → 确认选中事件。Count 和 Bitmap 分两条 UPDATE，但处于同一事务，不会对其他连接暴露半成品。真实租约与公共领取协议另见 [A0.4-b](04b-outbox.md)，不属于本段早期原型。

本段描述早期协议原型，未启用最终合同中的Bitmap基数相等CHECK。若按最终DDL落地，Bitmap和Count必须在同一条行更新语句中同时得到合法值，不能照搬中间不相等的两条UPDATE。这里的12条SQL成本属于已测原型，不宣称是最终约束及完整载荷实现的固定SQL数；事务原子可见性与逐语句约束满足是两项要求。

首次实现增量路径仍读取全量 Fact，已在对照前修正：增量仅查询本批受影响用户，全量重建查询全部活跃用户。该修正已在下文第二轮及最终成本矩阵重跑，首轮结果不用于方案选型。

## 运行方法

在 A0 checkout 的 `backend/api`：

```sh
MIX_ENV=test TEST_REF_ISOLATED=1 A0_STATS_REPORT="$PWD/../../.playwright/interaction-a0/stats.json" mix test test/performance/interaction_a0/stats_test.exs --include performance
```

setup_all 核验指定隔离 test 库，再通过 Ecto migration DSL 创建 `a0_*` 表。不创建开发库，不写正式迁移目录。测试行使用独立目标身份，不清理其他用例的数据。

## 早期采集范围及缺口（最终矩阵见后文）

矩阵为 5 个集合规模 × 7 个批量 × 2 个策略，共 70 样本，包含实际事件数低于批量上限的情况。早期版本只采同步发布进程 Ecto telemetry SQL 数、query_time 与墙钟时间；query_time 包含语句内等待，不能当作纯执行或持锁时长。当时没有重复窗口、数据库 CPU、WAL、连接占用、计划与准确获锁时间；后文最终矩阵补充了三轮样本、计划和量化边界，仍不能把边界值等同精确归因，缺失项不能填零。

首轮 4 项测试通过（12.4 秒），但其增量查询范围有上述问题，因此不用于性能结论。修正后结果另附证据。本轮不能选定正式批量大小，不能宣称 A0.4-a 或新架构已通过。

## 修正后执行证据

第二轮 seed 534900：4 passed，0 failures，9.5 秒；70 条样本见 [逐样本结果](evidence/stats-protocol.json)。该执行同时验证发布回滚不留 Stats、Receipt 重放与过载分支、40 个不同用户并发及同关系交错、独立发布版本在 Stats 丢失后继续递增。旧 Worker 测试通过双连接 barrier 制造交错，不用 sleep 猜测顺序。

迁移首次尝试在 Sandbox 手动归属下失败（迁移 runner 进程无法取得调用方拥有的连接），当时 4 项均 invalid，不能记为通过。setup_all 已改为在专用 test 库自动连接模式完成迁移，再恢复 manual。修改未涉及生产 Repo 配置。

## 真实边界的缺行保护与修复

G3/G4 读回现在通过独立发布凭证 LEFT JOIN Stats：从未发布时才返回初始零值；已发布但 Stats 缺失或版本不一致时返回结果不可用，不返回伪零。后台发现凭证已有版本而 Stats 缺失时强制全量 Fact 重建，不能只应用本批用户集合。受控在线修复也复用同一发布锁。

真实 GraphQL 复测 seed 231234：6 passed、0 failures，12.9 秒。点赞发布后删除 Stats，重复点赞命令确认 UNCHANGED 但读回不可用；重建恢复 Count/Bitmap=1、版本高于原凭证，再用同 commandId 恢复原确认并读到新公共版本。未新增伪造互动事件。见 [真实修复证据](evidence/real-stats-loss-repair.json)。浏览器缓存接受与其他删除场景仍属于后续真实入口责任，不能据此宣称全部 F21 已通过。

## 真实物理 Fact 的顺序加撤、并发及精确事件对账

新增 G2 真实 GraphQL 用例，采用当前 ArticleUpvote 的 INSERT/DELETE，不保留 active=false 行。先执行 20 轮连续加撤（40 次有效变化），再执行同一账号 40 个重叠命令，并按原 commandId 重放检查；最后并发加入 40 个不同账号，停止输入后受控批量 25 消费。

并发零行复核复现原实现已有的 4635 community_admission_changed。实验没有削弱 Gate，也没有把它改成成功；只对该明确的 retryable 错误，确认失败没有留下 Receipt 后，用原 commandId 有界退避重试（最多 10 次）。其他错误立即失败。不同设备点击顺序不由本实验保证。

首次 7 项整体复测 seed 107427：7 passed、0 failures、15.7 秒。补充最终事件总数断言与原始计数后，针对性复测 seed 552998：1 passed、6 excluded、11.7 秒。40 个重叠命令中 23 次有效变化，发生 9 次准入重试；全部输入最终产生 **104 份有效事件**，与逐命令确认计算值完全一致。重放不新增事件。最终 Fact、Count、Bitmap 成员均为那 40 个独立账号。

证据：[整体结果](evidence/physical-fact-concurrency-result.json)、[精确计数与最终源码](evidence/physical-fact-concurrency-counts.json)。它补齐简化 active 行原型不能证明的真实物理删除并发路径；不是同一账号并发吞吐预算通过，也不是生产级全故障保证。

P2 六组真实入口的 SQL 预检另确认：G1～G4 前台 Repo 的 post_reaction_infos、analysis_metric_events、article_participants、article_participation_facts DML 均为 0，且 Fact/Receipt DML 为正、G2～G4 各有 8 次可靠事件 INSERT，G1 为 0。身份中间件及可靠 Command 日志仍属于共同入口成本，没有删掉以制造收益。[实际 DML 分布](evidence/p2-foreground-write-audit.json)。

## 真实发布锁与前台提交

seed 705056：1 passed，0 failures，8.6 秒。先通过真实 GraphQL 加赞、发布、撤赞；旧 Worker 取得 Stats 凭证锁后停在 barrier。此时新的 GraphQL 加赞仍在 35.008 ms 内提交，私人状态为 true，旧 Worker 仍持锁。第二个 Worker 使用另一实际数据库连接，被 PostgreSQL `transactionid / ShareLock` 阻塞，观察到等待下界 1.645 ms、调用到获锁上界 26.654 ms。

释放 barrier 后，旧 Worker 读到持锁后最新 Fact，发布 Count/Bitmap=1、版本 2；第二个 Worker 发布版本 3，三次真实有效变化的事件全部确认。该实验支持前台不依赖 Stats 发布锁、后台按目标互斥与锁后读，不证明租约恢复或吞吐预算。[原始结果、日志及源码哈希](evidence/real-publication-lock.json)。

此前成本矩阵 r3 覆盖 5 个集合规模、7 个批量上限、3 轮交错和 2 个策略，共 210 次发布。该轮走完断言，但最终 JSON 序列化因 Ecto explain 的 tagged tuple 失败，没有完整结果文件，不能记为通过。修正解包后的 r4 已完成，见下节。执行计划事务回滚与结果序列化均属于采集工具问题，不据此推断领域性能。

## 发布成本矩阵最终执行

seed 863791：1 passed、0 failures，209.0 秒。5 个集合规模 × 7 个批量 × 3 轮 AB/BA/AB × 2 个策略，共 210 个样本，其中 96 个未满批。每次发布记录实际 SQL、修改行数、锁与连接占用的调用边界、同形独立目标的 EXPLAIN ANALYZE BUFFERS，以及 CPU 量化区间和共享集群 WAL 区间。此前执行计划内层回滚及 JSON tuple 序列化失败的轮次不用于性能判断。

所有样本发布 SQL 均为 12 条（含事务语句），修改行数为实际确认事件数 + 4。每个目标都事先建立了发布行，包括零规模集合，因此这不是冷目标首建成本；真实 Fact/Receipt、其他领域消费者与保留期清理也不在该矩阵中。

集合规模 10,000 时，发布耗时如下，单位 ms，为三次中位数（最小–最大）：

| 批量 | 增量 Bitmap | 全量重建 |
| --- | ---: | ---: |
| 1 | 8.142（3.471–11.914） | 14.679（11.180–42.200） |
| 5 | 6.057（3.102–6.694） | 19.512（7.107–35.678） |
| 10 | 3.509（2.490–4.687） | 30.941（15.088–79.047） |
| 25 | 12.190（10.567–15.963） | 45.882（16.103–165.553） |
| 50 | 7.876（4.742–29.870） | 22.769（20.805–132.771） |
| 100 | 9.774（5.098–192.572） | 54.872（15.240–70.604） |
| 500 | 57.916（25.947–151.496） | 19.361（14.373–35.967） |

不能预设增量始终更快，也不能从这些有明显波动的三次样本选定切换阈值。实际 Fact 计划中，增量批量 500 返回 500 行，全量返回 10,500 行；两者该语句实测约 1.3 ms，整段发布时间差不能仅按返回行数解释。CPU 为发布 backend 的 10 ms 分辨率区间，观察值 0 不能解释为零 CPU。WAL 为共享集群插入 LSN 区间，不能归因于单次互动；当前 Ecto explain API 不支持 WAL 选项，逐语句 WAL 明确缺测。队列时间没有 telemetry 样本时保留 null。

[70 个组合的三次范围、边界及源码哈希](evidence/stats-cost-result.json)链接完整 210 条原始数据及查询计划。大型计划保留于 `.playwright`，不嵌入 Markdown。

## 真实整体成本与有界清理补充

新版完整 DTO Preview 的同篇千次、千篇各一次、900 热点加 100 冷目标已各执行 G0-sql/G4 一轮。G4 三种形态及原版热点排空对账通过；原版分散、混合均在 120 秒后超限。参见 [三种形态与清理成本](05-comparison.md#dto-preview-v2三种千次形态及清理成本) 和 [阶段原始索引](evidence/whole-cost-v2-result.json)。

真实 Receipt 压缩、身份到期删除及已确认来源/待办/完成 job 的有界实验回收已计量。未确认发布意图保留；停止消费者后的清理不代替在线清理竞态。G4 每次 SQL（含此清理）依次为 35.153 / 57.036 / 37.358，前台均为 34 条，冷目标增量主要来自独立发布。原版超限组没有完整每次成本值，不填零、不参与完成成本比率。

以上为领域失败保护接线前的历史成本。当前保护版本的三种千次成本另见 [whole-cost-progress-result.json](evidence/whole-cost-progress-result.json)：同篇 / 千篇 / 冷热混合含清理 SQL 分别为 **35.282 / 63.025 / 38.023 条/有效变化**，均完成对账。不能混用两个版本作同轮比较；精确连接占用与可归因 WAL 仍为 null，不能据本地矩阵宣布整体架构通过。

## 低频发布的独立可见性补证

真实低频 GraphQL/Oban 样本的 Stats 观测延迟上界 p95/p99 为 703.650 ms，12 次输入全部完成，无后续输入依赖。此值来自独立前台 Repo 读回的时间区间，而非发布事务里的时间字段；[方法和边界](04b-outbox.md#低频最后一次输入的实际可见性)。它不替代高并发发布延迟或用户界面集成验收。

## 需求与证据核对

| 原任务 A0.4-a 要求 | 当前证据与结论 | 边界 |
| --- | --- | --- |
| Fact + Receipt、可靠事件成本 | 六组统一入口区分 G1/G2；[真实前台 DML](evidence/p2-foreground-write-audit.json)、[当前千次成本](evidence/whole-cost-progress-result.json) | 六组最终重复汇总仍在 A0.5 进行，早期简化 Receipt 不代替真实入口 |
| 同用户并发加撤、不同用户同目标 | [物理 Fact 精确对账](evidence/physical-fact-concurrency-counts.json) | 保留 4635 准入拒绝及有界重试，不承诺设备点击顺序 |
| 目标互斥、旧 Worker、在线修复 | [真实发布锁](evidence/real-publication-lock.json)、[缺行重建](evidence/real-stats-loss-repair.json) | 独立凭证保证锁后读和版本下界；全产品删除/缓存验收另见故障映射 |
| 增量/全量、七档批量、非满批 | [210 条成本样本](evidence/stats-cost-result.json)，5 种集合规模、7 档、3 轮、2 策略，96 条未满批 | 不能从有明显波动的三次样本定出普适切换阈值 |
| 原子发布、凭证与发布事件写放大 | 协议回滚及真实对账；最终矩阵每次 12 SQL，修改行数 N+4 | 12 SQL 是早期隔离发布实现；最终行 CHECK 需 Bitmap/Count 单语句一致更新 |
| 计划、锁、WAL、CPU、连接及确认成本 | 最终矩阵保存计划、query/queue 样本、调用边界及 CPU 量化区间 | 精确持锁/连接占用和独占 WAL 缺测或仅有上下界，不填零；全链路成本另计清理 |

本表登记的是可复核的实验覆盖及限制；预算是否成立须同时看 A0.5 和恢复负面结果。
