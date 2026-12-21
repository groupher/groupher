# A0.4-b 批量调度原型

状态：已取得 A0.4-b 调度、故障、公平性与恢复观测；就绪表百万积压及当前 G4 逻辑一小时恢复均有超限负面结果，恢复预算未通过。六组162窗已结束，整体决策为不进入A1，详见[最终对照](05-comparison.md)。

## 隔离边界

实验使用同一归属已核验的 A0 test 库，`InteractionA0.QueueRepo` 独立连接池为 6；命名 Oban 实例 `interaction_a0_oban`，队列 `a0_protocol` 并发 2，真实 Basic 引擎，不使用 inline/manual testing 模式。实例由测试监督树管理，测试结束自动停止，不接入共享 Dev Hub。生产应用 Repo、队列、Dispatcher 和服务均不修改。

`a0_todos` 保存逐事件待办，索引 `(run_id, consumer, target_id, id) WHERE done=false`。`a0_ready` 保存合并目标，唯一键为 `(run_id, consumer, target_id)`，记录 requested/applied、generation、claimed、lease_until、oldest_at、available_at 和 failed。每个实验使用独立 run_id。

## 领取及确认

```mermaid
sequenceDiagram
  participant D as Dispatcher
  participant DB as PostgreSQL
  participant W as Oban Worker
  D->>DB: 数量或年龄满足，按 run/consumer 唯一唤醒
  W->>DB: FOR UPDATE SKIP LOCKED 领取，记录 G 与 token，提交
  Note over DB: 期间新输入只推进 requested，保留最早时间和失败状态
  W->>DB: 锁待办，检查 token、lease、failed
  W->>DB: 写本地模拟效果与 applied=G，同事务提交
```

失败目标保留 failed，追加请求不能自动解除。定向重投推进 generation，旧 Worker 确认被拒。该原型的消费者只是 `a0_effects` 本地确认记录，没有接入真实 Stats、Preview 或远端效果。它不能代替真实领域验收，也尚未实现源事件向多个消费者的原子派发。

## 测试范围

| 场景 | 注入与断言 |
| --- | --- |
| F18 领取后追加 | 领取 G=1，再追加到 3；只确认 1，剩余自动可领取；failed 后追加到 4 仍保持失败 |
| 过期租约 | 人工把租约改为过去，再领取更高 token；旧 token 无法提交 |
| 双领取者 | 20 个目标，6 并发领取；每个目标只出现一个有效领取 |
| 领域回滚 | 写效果后注入 rollback，待办不能误确认 |
| 数量与时间触发 | 达到目标数触发真实 Oban；只有一条时由测试轮询时间条件触发，无后续业务输入 |
| 双 Dispatcher | 对同 run/consumer 并发入队；检查 Oban 唯一性和待办最终结清 |
| 百万热点 | 同一 run/consumer 下 100 万条 target=1 待办，插入 target=2 普通待办；比较轮转游标与就绪表计划 |

## 执行方式

在 A0 checkout 的 `backend/api`：

```sh
MIX_ENV=test TEST_REF_ISOLATED=1 A0_OUTBOX_REPORT="$PWD/../../.playwright/interaction-a0/outbox.json" mix test test/performance/interaction_a0/outbox_test.exs --include performance
```

查询计划使用 `Ecto.Adapters.SQL.explain` 的 analyze/buffers，不手写业务 SQL。百万夹具由 Ecto insert_all 每批 10000 行准备，准备阶段不计入发现延迟。

## 早期原型缺口与后续证据定位

| 早期缺口 | 后续实验与仍保留的边界 |
| --- | --- |
| 持续热点、普通目标发现及发布 | 下文小规模与百万真实领域候选；存储发布时间不等于独立可见性，严格百万场景 3 秒预算未证明 |
| 原子派发、跨消费者与回滚 | 实际 G4 Dispatcher/Stats/Preview 与领域恢复；不外推全部正式消费者 |
| 毫秒触发、低频最后一次 Flush | 自主扫描器重启与 12 次真实低频可见性观测；不是高并发 p95 预算 |
| 崩溃、持续追加、定向重投与 GC 竞态 | Preview 捕获代次、Stats job kill、失败隔离、100 目标、F15 真实锁交错均见下文 |
| 一小时积压追平 | 已执行 720,000 条逻辑来源，120 秒预算失败；负面结果保留，不重建大夹具强行通过 |
| SQL、合批、CPU/WAL/连接成本 | 公平性保留实际服务记录与计划，当前保护版三种千次全成本另见 A0.5；可归因 WAL 与精确连接占用缺测 |

Oban 负责可靠入队、队列并发和执行尝试；数量/时间组批、目标轮转、代次/租约和原子业务确认仍属于公共调度及领域协议，不能仅靠队列配置实现。合同选择索引扫描与目标轮转是最小结构的工程选择，不是两候选经过统计检验后的全局性能胜出；当前六组 G4 仍使用原 FIFO，不能混称已测轮转版。

## 本次执行结果

修正 notifier 配置后，seed 730974：4 passed，0 failures，20.8 秒；日志未出现 error。首轮虽为 4 passed，但 notifier 因实验 Repo 的应用配置缺失持续报错，不作为正常通知链路证据。已将实验 Repo 的同一隔离库配置提供给 notifier，未改生产配置。

[实际执行计划](evidence/outbox-plans.json)包含百万热点夹具下的 buffers、actual rows 与耗时。目标轮转通过 `target_id > cursor` 直接定位下一目标，不能替换成截取队首再去重。就绪表通过待处理部分索引定位。两者目前都未扫描一百万条热点，尚缺持续输入、轮转回绕和领域发布时间对照，不能选定最终方案。

## 自主补扫与扫描器重启

新增微秒 UTC 待办时间、25 ms 补扫和 200 ms 年龄触发。测试只写一条低频请求，启动扫描器后立即 kill，由测试监督树恢复；测试自身不调用 dispatch，也不再写业务事件。真实 Oban 最终生成一条效果，观察到 flush 为 270 ms。

最终 seed 744932：5 passed，0 failures，14.3 秒。该值包含轮询、队列及确认，单个样本不构成 p95 或严格预算。此次验证覆盖扫描器崩溃后的末条自动处理，不代表已覆盖 Worker/数据库故障或一小时积压。新增 dispatch_ms 会跳过未过期租约及失败目标；旧秒级接口仅保留作两项既有实验测试对照，不进入正式运行路径。

证据：[自主 Flush](evidence/outbox-auto-flush.json)、[同次计划](evidence/outbox-auto-plans.json)、[源码对应](evidence/outbox-auto-source-manifest.json)。旧证据所对应源码已按哈希归档于 `.playwright/interaction-a0/source-snapshots/`，不把新实现数字混入旧证据。

## 真实 Stats / Preview 公平性候选

新增隔离入口 `fairness_test.exs` 与 `fairness.exs`，复用 G4 的真实源事件派发、Fact 读取、Bitmap/Count 原子发布和完整成员 DTO Preview。普通目标通过真实 GraphQL、身份、Gate、Receipt 和 Fact 写入。热点额外源记录是同一个已存在 Fact 的队列压力夹具，**不冒充对应次数的有效互动或完整业务成本**。

两个候选均以 `(experiment_group, article_id, id) WHERE dispatched=false` 部分索引定位下一目标；Stats 使用已有待办部分索引。轮转游标持久化在 `a0_fair_cursors`，本轮最多处理一个目标的 500 条来源/待办，再推进游标并回绕。独立就绪表方案先按同一索引补扫发现一个目标，再用 `(run_id, stage, served_at, article_id)` 领取；仍有余量则更新服务时间，空目标删除。前台不更新游标或就绪目标共享行。

调度器只由测试监督树启动；命名 Oban `a0_fair_oban` 使用独立 jobs schema，Dispatcher 并发 2、Stats 并发 2、Preview 并发 1，后台池 2。每 20 ms 补扫，Oban 活跃任务唯一性防重复堆积；没有业务后续写入也继续唤醒。每个 stage 的游标在服务事务中加锁，因此双 Dispatcher 可以同时进入队列，但同一 stage 的目标选择/服务在游标处串行；本实验不声称实现了 Dispatcher 的并行吞吐。

新增 migration `20_991_218_000_009` 仅使用 Ecto DSL 创建两个部分索引及游标、就绪、服务记录表，不改正式业务 schema。`Background.dispatch/2` 的第二参数仅用于实验目标限制；原 `dispatch/0`、`dispatch/1` 保持原选择语义。

小规模 r1 已完成首个轮转样本的业务断言，但序列化二进制 UUID 失败，整轮 **0/1 passed**；保留失败日志，不计有效对照。将证据中的 UUID 规范为字符串后，r2 seed 632833：**1 passed，16.8 秒**，两方案均执行两个 Dispatcher lane，来源数、唯一待办数、Stats 确认数完全一致。

| 小规模单轮 | 轮转 | 独立就绪表 |
| --- | ---: | ---: |
| 起始热点积压 | 1,000 | 1,000 |
| 额外持续热点输入 | 11,900 | 12,300 |
| 普通目标 Preview 发布距首个普通请求 | 326 / 365 ms | 150 / 185 ms |
| 停止热点输入后排空 | 64 ms | 52 ms |
| 后台采样 SQL（含调度、观测和服务记录） | 8,719 | 10,163 |

以上是顺序单轮、不同实际输入量，不能按耗时或 SQL 总数宣称策略胜负。普通目标无后续写入，在持续热点输入停止前，Stats=1 且完整 Preview DTO 已发布。普通读取通过独立文章的正式 `articleStats` GraphQL 入口核对；候选目标的发布读回来自隔离模型，**不代表 A5 的公开查询接入已完成**。

`a0_fair_services.units` 在 Dispatcher/Stats 中是本批事件/待办数，在 Preview 中是捕获的 requested generation，不能把 Preview 的 units 求和当作消费事件数。SQL 遥测不含夹具准备和清理，未采集 WAL、CPU 或精确连接占用，不补零。

执行器 `run-fairness.py` 默认 1,000 条，仅 `--backlog 1000000 --million` 可启动百万专项；每组完整确认后清理本组来源和待办。原始结果先逐组持久化 NDJSON，再生成总报告，执行器还核对实际测试数与源码哈希，不能仅凭 exit 0 报告通过。

## 百万热点的真实领域负面结果与剩余积压恢复

执行 `python3 scripts/experiments/interaction-a0/run-fairness.py --backlog 1000000 --million --label fairness-million-r1`，仅各候选生成一次百万来源夹具。seed 338346：整轮 **0/1 passed，385.4 秒**；不能记为公平性全部通过。

- 轮转组：1,013,203 条来源、唯一待办和 Stats 确认数一致，两个 Dispatcher lane 均有执行；停止热点输入后 105.243 秒排空。两个普通目标 Preview 的存储发布时间距首个普通请求约 1,109 / 1,165 ms。后台采样 SQL 为 158,128，含实验服务记录、调度与查询探针；不能当作每次有效互动的全成本。
- 就绪表组：180 秒排空观察上限失败。退出后的数据库保留 20,301 条未派发来源、1,000 条未处理 Stats 待办及一个未完成 Preview；已确认派发 997,502 条、Stats 996,502 条。两个普通目标在失败前 Stats=1 且完整 DTO 已发布；Preview 存储时间分别晚于各自源事件时间约 1,761 / 2,923 ms。第二组完整 SQL/耗时遥测未在失败前序列化，标记缺失，不用第一组数据代替。

就绪表组的源事件时间不是请求开始时间；两组存储发布时间均早于外层事务提交，原测试也没有记录 UTC 可见性观察时刻。因此不能用这些数值宣称严格“请求至可见 ≤3 秒”预算通过。普通目标确实在大量热点未排空时达到正确 Stats 和完整 Preview，但正式可见性预算仍待更精确的窗口记录。

后续不重新生成百万数据、不放宽 180 秒上限，而是重启真实 Oban/扫描器，复用原组剩余持久化数据。seed 282762：**1 passed，25.0 秒**，无新增事件，7.587 秒自动追平。最终原有 1,017,803 条来源与全部 Dispatcher/Stats 确认对账，三目标 Stats=1、Preview requested=applied；该组来源和待办已按归属清理。此补充恢复通过不能抹掉原始超限。

当前两种调度的样本只执行一次，后组还受前组死元组、缓存和顺序影响，不能把耗时差全归因于就绪表。独立就绪表暂无足够证据支持选用；后文已补故障隔离、低频可见性和当前保护版成本；候选间调度/空轮询成本尚不能由本轮作稳定排名。

证据：[小规模真实领域对照](evidence/fairness-domain-small-result.json)、[百万负面结果与重启恢复索引](evidence/fairness-domain-million-result.json)。原始结果按源码哈希归档；大型事件夹具不会作为仓库交付物。

本轮最终检查：[GraphQL 边界、文档门禁及百万夹具清理](evidence/fairness-round-validation.json)。隔离测试库中两组百万来源与待办均已不存在；未修改共享运行服务。

## 真实 Preview 领取追加与 Stats Worker 崩溃

新增 `domain_recovery_test.exs`，复用当前真实 GraphQL/Gate/Receipt/Fact、Dispatcher、Stats 和 DTO Preview，没有修改这些运行函数。通过实际 SQL telemetry 屏障控制事务交错。seed 372041：**2 passed，26.5 秒**。

1. Preview 取得进度行锁并捕获 G=1 后暂停；另一个账号通过真实 GraphQL 加赞，43.521 ms 提交。后续 Dispatcher 持来源事件并等待 Preview，`pg_blocking_pids` 确认阻塞者是旧 Preview backend。释放后旧发布只确认 G=1，Dispatcher 登记 requested=2/applied=1。无后续业务输入，实际扫描器与 Oban 用 538.785 ms 结清 G=2，最终 Stats=2。两次 Preview 发布事件为 `(G1,rev1,changed=true)`、`(G2,rev1,changed=false)`；即使旧发布已经读到新增成员，余下代次仍确认且不乱增内容版本。
2. 真正 Oban Stats Worker 已执行 Bitmap UPDATE、尚未提交时被 kill。观察期间暂停补扫器，数据库外读不到 Stats，发布事件为零、待办仍为一；然后恢复补扫器，Oban 自动对**同一 job 49**从 attempt=1 重试到 2。未调用手动 retry、未新增业务输入；17.914 秒后 Stats=1、待办清零、仅一份发布事件。该耗时包含实际 Oban 重试调度，不等于 Stats 计算耗时，也不据此判定严格恢复预算通过。

[原始对账、锁阻塞 backend 与源码](evidence/domain-recovery-result.json)。控制器暂停/恢复用于取得确定的回滚证据，Oban 本身始终运行；这些样本不覆盖所有租约接管或永久失败隔离。

## 永久失败后补扫与普通目标阻塞：已复现的接线缺陷

对一个新目标通过 Ecto CHECK 注入持续 Stats 发布错误，其余目标不受约束影响。三次真实 GraphQL 有效变更为坏目标两个账号、普通目标一个账号。首个 Stats job 显式设置 `max_attempts=1` 以快速观察终态，补扫新 job 仍保留默认 3；没有宣称默认 3 次已完整跑完。

seed 276219：**1 passed，7.7 秒**表示成功复现缺陷并完成补充恢复，**不表示 F03 隔离通过**。

- 首个 job 51 进入 discarded，坏目标原待办未确认。追加新输入后，补扫器创建 job 52，attempt 重新从 1 开始。
- 坏目标排在同一 Stats job 的普通目标之前，SQL 异常使整个角色 job 提前退出；此时坏目标待办为 2、普通目标待办为 1，两者均未发布 Stats。
- 现有 G4 没有按领域目标持久保存 Failed、累计尝试和可执行代次，也未在补扫选择中排除坏目标。单个 Oban job 的 discarded 不能代替这层协议；单纯调高 max_attempts 不解决终态后创建新 job 的问题。
- 移除临时 CHECK 并对两个 job 定向重试后，无新业务输入，26.178 ms 达到 Stats=2/1、待办均为零。该恢复没有消除原隔离缺陷。约束已删除，正式业务 schema 未改。

[失败状态、真实 job 错误、恢复及源码](evidence/domain-failure-isolation-defect.json)。此结果指出实验 G4 与前述通用 Failed/generation 协议尚未接线，不能据纯模拟消费者测试宣布实际消费者已具备故障隔离；也不能把缺少接线误当成目标架构不可行的结论。随后已补领域持久失败状态、逐目标失败隔离和明确的定向重投，见下节；原始负面证据保持不变。

## 失败隔离接线修正与实际成本

当前新增隔离表 `a0_boundary_consumer_progress`，唯一键为 `(consumer, article_id)`，只覆盖本原型的 Stats/Preview Post upvote。字段为 generation、attempts、failed、reason_code、available_at、total_failures。没有 Article/User 级联 FK，失败依据不会随 job 清理消失；前台与 Dispatcher 追加均不访问此行。DDL 通过实验 migration `20_991_219_000_011` 与 `...014` 应用，未改正式迁移或产品路径。

真实 Worker 现在逐目标执行：

1. 锁消费者进度，检查 Failed、available_at 和可选的捕获代次，再调用现有原子 Stats/Preview 发布。成功与进度推进同事务提交；该代次属于后台执行凭证，不是公开统计版本。
2. 错误回滚后，另一个短事务只在代次仍匹配时记录失败。成功、失败及显式重投都会推进执行代次，迟到失败不能反写更新状态。永久数据库错误立即 Failed；其他错误前两次按 50/100 ms 到期重试，累计三次后 Failed；写入至多 200 ms 的 available_at 不会使 Failed 自行恢复。
3. 一个目标失败不再中断同 job 后面的普通目标。补扫与目标选择均排除 Failed/尚未到期目标；wakeup job 完成不冒充领域待办已确认。失败待办仍保留在积压报告中。
4. `ConsumerProgress.requeue` 锁进度、推进代次并复位本轮 attempts，扫描器在无新业务输入时恢复待办；追加、移除故障或重新唤醒本身均不能清 Failed。

累计 total_failures 在成功和重投后保留；新采样窗口从空 test 库开始，没有为旧原型回填历史统计。`metrics` 按本轮目标统计消费者/目标失败记录，进程在登记前被 kill 的错误仍归 Oban job 错误，不能混成同一计数。新对照报告保存领域失败计数差，出现非零值不能按正常窗口验收；完成成本采样若发生已恢复的领域失败亦单独标记。

基本保护版 seed 407866：**12 passed，38.4 秒**，包含真实 Preview 领取追加、同 job 崩溃重试及原七项 GraphQL/并发/缺行修复。补累计指标后 seed 941367：**3 passed，11.4 秒**，覆盖：

| 场景 | 当前实际结果 |
| --- | --- |
| Stats 永久错误后追加 | Failed/attempts=1 保留，坏目标两条待办未被误确认；普通目标 Stats=1 且待办清零 |
| 故障移除但未重投 | 仍跳过坏目标；显式领域重投后约 49 ms 达到 Stats=2，旧执行与旧失败标记均被拒 |
| Preview 永久错误 | Stats 两目标正常发布，普通 Preview 正常；坏 Preview 保留 requested=2/applied=0/空内容，重投后按最新事实发布两人 |
| 累计瞬时回滚 | 三次真实发布事务回滚，attempts=1/2/3 后 Failed；重投恢复后 attempts=0、total_failures=3，不能把历史失败清成零 |

[完整回归、各状态与源码](evidence/consumer-progress-result.json)。为避免与框架迁移顺序混淆，临时错误约束用更后的专用版本，测试结束已移除。

新增保护有成本。seed 496839 的 8 个冷目标真实请求和清理审计通过：前台仍为 272 条 SQL，即 34/次；16 次 Stats/Preview 发布产生消费者凭证 INSERT/锁读/UPDATE 各 16 条，共 **48 条新增凭证 SQL**。本次核心总 SQL 为 625，领域记录中 Stats/Preview 各八个目标，失败数均为零。调度和定时器次数随小窗口变化，不能把两个小样本总数相减当成纯功能成本；只有这 48 条能直接按来源识别。

[SQL 及清理原始索引](evidence/consumer-progress-cost-audit.json)。旧千次成本版本没有该进度保护，保留为旧配置观察；后续正式对照必须归档当前代码并重新衡量，不能用旧成本宣称新版本通过。两份独立对照 checkout 已同步同份实验代码，正式基准实现未修改。

这修复了已复现的真实领域隔离缺口，尚不表示清理/重投竞态、全部故障或持续预算已完成。

## F15 在线清理与定向重投

[完整证据](evidence/retirement-result.json)：`retirement_test.exs` seed 61033，3 passed / 7.4 s，仅 3 个目标及 5 次真实 GraphQL 变化。Failed 来源在追加后仍保留；重投先行时旧清理代次失效；清理先行时数据库阻塞图确认重投等待，但新的前台 Fact 正常提交（35.182 ms），旧水位只清除旧来源，新的未派发来源保留并最终发布为 count 2。重投不重新创建已清除来源，旧失败标记仍被代次保护拒绝。

原型只清理已确认且测试恢复窗口已过的 Stats/Preview 来源与待办；保留消费者进度、累计失败和发布凭证。其他消费者的可靠交接、正式保留期及物理空间回收未在此测试中证明，F15 仍标记部分验证。

## 精确 100 目标的永久失败与持续追加

[证据](evidence/domain-hundred-result.json)：只执行新增的 `a0_hundred_targets` 用例，seed 367787，1 passed / 3 excluded，16.1 s。100 个真实目标中一个目标的 Stats 被 CHECK 永久拒绝，其余 99 个由真实 Oban/Scanner 正常发布。坏项在 Failed 后再接收五个新账号的有效加赞，仍为 attempts=1/generation=1/total_failures=1，六条待办保留；另一个正常目标追加后继续达到 count=2。共 106 次真实 GraphQL CHANGED。

移除故障并显式领域重投后，无新业务输入，坏项达到 count=6、待办零；全部目标 Preview 最终结清，累计失败仍为 1。它精确覆盖“100 中 1 个坏项”和追加隔离，不声称同时覆盖百万持续热点与该错误的组合，也不替代 Notification/Achievement 等后续消费者的隔离验收。

## 低频最后一次输入的实际可见性

[可见性结果与原始上下界](evidence/publication-visibility-result.json)：seed 744871，1 passed / 29.9 s。12 次真实 GraphQL CHANGED，每 2 秒一次，3 个新目标各 4 个账号；实际 Oban/Scanner 自动派发与发布。普通前台 Repo 的独立连接每 10 ms 查询已提交 Stats 和 Preview，不读取事务内的 published_at 来假装提交时刻。全部 12 份 Receipt、12 份源事件与最终三个 Fact count=4 对账，领域失败为零，来源及 Stats 待办为零。

命令真正提交位于请求开始与响应返回之间；首次可见查询结束减请求开始是延迟上界，此前未见查询的开始减响应返回是下界（下限零）。这些是保守观测区间，既不是精确提交时间，也不是配置推算。

| 模型 | n | 上界 p50 | 上界 p95 / p99 |
| --- | ---: | ---: | ---: |
| Stats | 12 | 455.094 ms | 703.650 / 703.650 ms |
| 完整 DTO Preview 且 requested=applied | 12 | 934.306 ms | 1,154.595 / 1,154.595 ms |

该小样本的观测上界满足冻结的低频发布/最后 Flush 预算。12 样本的 p95 和 p99 均取最大样本，不据此外推总体分位。它只证明当前隔离模型的数据库可见性；不是高压、百万热点、A5 公共查询/UI 或 Ticket/Search 的端到端预算通过。高压及积压恢复仍独立验收。

## 300 秒真实加撤的后台容量

固定 24 个账号、一个热点连续执行 300 秒，共 82,768 次真实变化；299 个样本的积压峰值 347，最老等待上界最大 839 ms，停写后 211.050 ms 自动结清，未登记领域或 Oban 作业错误。该有界样本中未检测到持续积压增长；[原始点、事前判定和正确性](evidence/sustainable-result.json)。随后复现长期请求进程的测试响应消息积累，r2 吞吐及下降趋势暂不作为架构证据，随后完成仅修正响应回收的 r3 补测（见下段）；详见 [工具问题及判定边界](05-comparison.md#300-秒持续真实输入)。不以后台通过替代整体性能结论。

r3 修正后已通过：[正确性、299 个样本及精确集合读回](evidence/sustainable-corrected-result.json)。133,395 次真实变化、窗口内 444.57 次/s，三个百秒段未再持续下降；积压峰值 383、最老等待上界最大 919 ms，停写后 1.824 ms 结清。请求、领域和 Oban 作业错误为零；最终 Fact 与 Bitmap/Count 精确一致。24 个请求进程邮箱均为 1 条，原预算和趋势规则不变。只支持该有界热点样本，不外推完整业务或无限时长容量。

## 一小时逻辑积压：当前 G4 未通过恢复预算

[原始结果、源码快照及清理记录](evidence/outage-recovery-result.json)：r1 缺用户 helper，在编译阶段失败，未灌入夹具；修正后先通过 `mix run --no-start` 编译检查，再独立运行 r2，seed 70277，0/1 passed / 160.9 s。这是已完成的负面观察，不是测试通过；预算 v1 的 120 秒保持不变。

固定逻辑一小时、200 来源/s，共 720,000 条来源；热点 712,800（99%），72 个普通目标合计 7,200（1%）。73 个目标各先经真实 GraphQL 创建一次 Fact/Receipt/事件，另 719,927 条是有界批量插入的调度夹具，重复 add 载荷仅模拟传输压力，**不冒充 72 万次有效业务变化**。发生时间仅在隔离夹具回拨，不实际等待一小时。队列配置与公共实现保持当前 P3 的 G4：前台池20、后台池2、dispatcher1/stats2/preview1、50ms扫描、每派发批500，无恢复期间新来源输入。

| 观察 | 结果 |
| --- | --- |
| 初始未派发来源 | 720,000 |
| 恢复观察时长 | 120.034 s，未结清；完成耗时为 null |
| 观察结束后来源 / 未派发 | 720,000 / 80,000 |
| 已创建待办 / 未确认 | 640,000 / 500 |
| Preview pending | 0 |
| 已登记领域失败 | 0；Oban重试/错误未单独采集，保持 null |
| 实际73目标Fact/Bitmap/Count检查 | 73/73一致，不能代替全部来源确认 |
| 恢复期SQL | 前台Repo 12,971、后台Repo 76,585；含观察及普通读取，排除夹具与最终校验 |

后验计数按表顺序读取，停扫描后已执行 Job 仍可能完成少量工作，不是原子120秒水位。普通 GraphQL 读取基线100次、恢复1853次，全部返回预期值；p95为98.301 / 41.250ms，观察比率0.420。基线抖动明显、没有单独声明读取预热，仅说明此样本未观察到p95恶化，不宣称稳定改善或替代正式 hot_read 三轮对照。原始所有点保留。

源码推断：当前 Worker 的唯一约束按 worker/args/活跃状态，使同一角色只有一个活跃任务；Stats队列配置2并不自动形成两个Stats任务。每次dispatcher Job仅执行一批500，50ms扫描还包含多个领域探测和Oban登记。这些限制是下一步优化候选，但本次聚合指标不能量化各项占比，也不能把另一个20ms双Dispatcher公平性原型的速度直接归给单一参数。本轮保持负面，不为通过预算改动正式矩阵或重复灌入72万数据。

后续建议在相同连接预算下比较“单次唤醒有界连续排空＋目标轮转”的公共调度粒度，并保留普通目标份额、代次及失败隔离；这属于明确的参数/执行粒度调整建议，尚未验收。完成该实验后通过公共 Dev Hub test 重置清理夹具，原始结果保留，矩阵已恢复。

## 需求与证据核对

| 原任务 A0.4-b 要求 | 当前证据 | 结论范围 |
| --- | --- | --- |
| 运行时组批、逐事件与合并待办、数量与时间触发 | [协议计划](evidence/outbox-plans.json)、[自主 Flush](evidence/outbox-auto-flush.json) | 初期消费者为模拟效果；真实低频发布另有独立观察 |
| 双 Dispatcher、两候选、百万热点与普通目标 | [小规模](evidence/fairness-domain-small-result.json)、[百万与重启恢复](evidence/fairness-domain-million-result.json) | stage 游标串行服务；就绪表超限，不能称双 lane 实现双倍吞吐 |
| 领取追加、租约/旧 Worker、崩溃恢复 | 协议租约及下文真实 Preview/Stats 恢复 | 模拟通用 token 与真实业务接线分开登记 |
| 永久失败持续追加、故障隔离、重投 | [领域保护](evidence/consumer-progress-result.json)、下文精确 100 目标 | 初次缺陷和修复后回归均保留，不以模拟消费者代替实际领域 |
| 低频最终 Flush、持续输入、停止后排空 | [持续负载](evidence/sustainable-corrected-result.json)、低频可见性、F15 清理交错 | 300 秒样本为有界活跃用户加撤，不是无限新增用户容量 |
| 恢复成本及普通读取影响 | [一小时逻辑积压](evidence/outage-recovery-result.json) | 73 次真实变化 + 719,927 合成运输记录；120 秒内未排空，普通读一次顺序样本不替代 hot_read 矩阵 |
| 扫描/计划、写放大、合批与年龄 | 公平服务记录、原始计划、持续 backlog 采样及 [当前三形态成本](evidence/whole-cost-progress-result.json) | Preview units 是捕获代次，不能当事件批量；各场景缺失的 CPU/WAL/连接指标明确缺测 |

完整 A0 是否交付仍由总览及 A0.5 对照矩阵决定，本节不把负面预算改成通过。
