# EventHub E2.3 SQL 对照方案

基线 49ea61254，工作分支 dude/meh-02-work。已完成单事实及批次采样。既有 E2.1 单次计时只用于核对访问路径，不能用于比较成本。

## 运行边界

使用独立受管 test 库，工作树外无服务切换。确认数据库标记、版本集合、源码 SHA、工作树补丁及加载模块。预置无待派发来源和未结工作，固定同一数据库版本、队列配置、连接池、时钟及 Sandbox 条件。普通和互动分开，避免无关任务进入采样窗口。仅使用独立库业务夹具和手动 Oban，无真实供应商调用或自动派发。样本不进入 B0/B2 环境。

[原生对照夹具](../../../backend/api/test/performance/background/event_hub_sql_test.exs)从 backend/api 显式运行。先建立本树私有报告目录，使用新的报告路径，避免追加至旧批次。

```sh
EVENT_HUB_SQL=1 SCENARIO_SQL_ATTRIBUTION=1 SCENARIO_SQL_REPORT=../../.playwright/meh-02-e23/paired.ndjson mix test --include performance test/performance/background/event_hub_sql_test.exs
```

复用 [SqlCapture](../../../backend/api/lib/support/performance/sql_capture.ex) 和 [SqlCase](../../../backend/api/test/performance/support/sql_case.exs)，以单进程及其关联进程为边界。每个窗口保留执行顺序、来源表、动词、行数、queryUs、queueUs、decodeUs、elapsedUs、事务及错误。启用归因时记录规范化语句及调用点。压缩空白，参数占位符、字面量和数字替换为问号，对规范化 SQL 计算 SHA-256。按阶段、来源表、动词、指纹汇总，区分原语句和绑定集合，禁止输出参数值或正文。无归属查询和空采样均使样本无效。原始报告与 .sizes 分开，后者记录 pg_column_size 的 expected_routes、handoff、payload 字节，不计入业务 SQL。

## 比较窗口及预期指纹

| 入口                         | 现行路径                                                                                                                                             | 通用夹具                                                                                         | 对账与适用边界                                                                                                                 |
| ---------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------ |
| 普通文章更新首写与重放       | CMS.Outbox.send，defer_wakeup=true。预期 cms.outbox_events 的 INSERT ON CONFLICT DO NOTHING RETURNING；冲突重读业务键                                | EventHub.persist，public.event_hub_events 同类 INSERT；冲突重读 type、business_key               | 同类字段、不同合成身份，两路分别一份事实。检查是否有额外前台逐监听器写入。旧去重键含 operation_ref，通用夹具按文章、绑定、修订 |
| 普通交接                     | Dispatcher.dispatch，待派发扫描 FOR UPDATE SKIP LOCKED、Oban.insert_all、源标志更新                                                                  | Handoff.handoff，锁源、登记一个 WorkItem、确认来源和实际路由                                     | 只比一份来源交给一个接收方的存储成本。Oban Job 与 WorkItem 责任不同，通用调度尚未接入                                          |
| Post 点赞首写与 Receipt 重放 | CMS.Interactions.upvote，命令、Gate、Fact、Receipt 与 INSERT SELECT 结构化事件。单列 interaction_events 写入、Binding 与作者快照                     | 合成 reacted 事实，保留同形绑定、作者、事实变化及子操作字段，独立身份。只测持久化及同键重放      | 现行命令完整路径单列。通用夹具不代替 GraphQL 或事实事务的业务查询，禁止将两者总耗时直接相减                                    |
| 互动交接                     | InteractionDispatcher.dispatch，待派发集合锁、interaction_todos 批量登记、interaction_consumer_progress 合并、preview cache 请求、终止检查、来源确认 | 单次 Handoff.handoff，精确 WorkItem 和 Progress 按监听键登记、事件确认。逐次核对写入数和持久凭据 | 现行 Post add 预期 5 个精确待办和 3 个目标进度。通用夹具保留同一数量及目标范围。未迁入消费者效果，禁止用作 B3                  |
| 逐项领取及确认               | InteractionQueue.claim("analysis",1)，lock 后 confirm。检查 CTE、锁语句与按代次更新                                                                  | WorkItems.claim、confirm，按 id 领取，先锁行再按数据库时间核验                                   | 同一工作只确认一次。前者集合领取，后者指定 ID，分别报告查询和实际行数                                                          |
| 目标领取及确认               | InteractionProgress.claim("preview",1)，lock/confirm，核对 requested、applied                                                                        | Progress.claim、confirm，核对 captured_requested 及未覆盖请求                                    | 单一领取与确认对照，分别列出锁、失败和退避影响。合并后的请求代次与修订语义分开                                                 |

## 单事实实测

独立受管 test 库，PostgreSQL 14.23，报告 paired-2.ndjson。首次编译因动态声明使用 unquote 失败，改为直接传入 key 并以模块属性保存 scope。复测 seed 139603，2 项通过，2.0 秒。20 个窗口均为 collected，未归属查询和查询错误均为 0。SQL 数按 SqlCapture 口径排除事务控制，查询耗时取 query-us，窗口耗时取 elapsedUs，均为微秒。单次冷样本含首次调用开销。

| 窗口                           | SQL 数 | 查询 μs | 窗口 μs |
| ------------------------------ | -----: | ------: | ------: |
| ordinary/cms-first             |      1 |   12205 |   35113 |
| ordinary/cms-replay            |      2 |    2489 |    3838 |
| ordinary/cms-handoff           |      4 |   14173 |   29995 |
| ordinary/hub-first             |      1 |    3256 |   10172 |
| ordinary/hub-replay            |      2 |     994 |    1640 |
| ordinary/hub-handoff           |      3 |    4363 |   12470 |
| interaction/cms-command        |      7 |   17948 |   31927 |
| interaction/cms-receipt_replay |      3 |     706 |    1582 |
| interaction/cms-handoff        |      6 |   21119 |   28991 |
| interaction/cms-claim_item     |      1 |    9303 |   13136 |
| interaction/cms-confirm_item   |      2 |    1669 |    2551 |
| interaction/cms-claim_target   |      1 |     604 |    1162 |
| interaction/cms-confirm_target |      2 |     820 |    1675 |
| interaction/hub-fact_only      |      1 |    1563 |    2236 |
| interaction/hub-fact_replay    |      2 |    3383 |    3775 |
| interaction/hub-handoff        |     10 |    9084 |   12914 |
| interaction/hub-claim_item     |      2 |    3977 |    6092 |
| interaction/hub-confirm_item   |      2 |    1794 |    2575 |
| interaction/hub-claim_target   |      2 |    1117 |    2086 |
| interaction/hub-confirm_target |      2 |     928 |    1754 |

普通首次写入均为一条 INSERT，重放增加一次 SELECT。现行交接登记一个 Oban Job，夹具登记一个 WorkItem。互动命令含 Receipt、用户查询、点赞事实与事件写入，通用 fact_only 只登记来源，二者覆盖范围不同。现行互动交接以一次批量写入登记 5 个待办，分两次写入进度并更新待办及来源。通用交接锁定一条来源，逐监听写入 5 个 WorkItem 和 3 个 Progress，最后更新来源，共 10 条 SQL。当前领取用一条 WITH，通用领取用锁行查询及更新两条 SQL。两路均核对 5 个逐项去向、3 个合并去向，抽取 analysis 和 preview 领取确认。

通用事件的 payload、expected_routes、handoff 依次为普通 232、109、77 字节和互动 228、684、728 字节。以下为交接窗口按首次出现顺序列出的指纹前 12 位，重复语句注明次数，完整指纹见本树报告。

- ordinary/cms-handoff，SELECT outbox_events e498ea7d6a0a，INSERT oban_jobs 0aade57c2dcc，SELECT 无表 df967b7d9cbb，UPDATE outbox_events 656687e8fcc5。
- ordinary/hub-handoff，SELECT event_hub_events 4b6c42b30c89，INSERT event_hub_work_items d410fc9cfc7e，UPDATE event_hub_events 126c9dd7cc5a。
- interaction/cms-handoff，SELECT interaction_events b8188bfb4b43，INSERT interaction_todos 438027e3b391，INSERT interaction_consumer_progress 9763ecda38e5，INSERT interaction_consumer_progress 363c7613b0c2，UPDATE interaction_todos 829d76255f77，UPDATE interaction_events f4c3fc8709e6。
- interaction/hub-handoff，SELECT event_hub_events 4b6c42b30c89，INSERT event_hub_work_items d410fc9cfc7e ×5，INSERT event_hub_progress 6948a2c991ae ×3，UPDATE event_hub_events 126c9dd7cc5a。

## 10 与 100 项批次

独立测试库，基线 49ea61254。上述命令换用新报告名 batch-5.ndjson，seed 670964，9 项通过。80 个 SQL 窗口全部 collected，未归属与错误均为 0。测试套件耗时 21.6 秒。期间有其他工作树执行测试，正式计时留待独占环境。

普通更新使用相同文章、修订序列，分别登记现行 Outbox 与通用事实。互动使用真实 Post 点赞命令，按实际事件字段构造通用夹具，两者仅在独立 Sandbox 里同时出现。每次有效变化由不同用户发起。热点为单目标，冷目标每项一目标，混合为 80% 同一目标及 20% 各自独立。现行路径批量交接，通用路径先扫描再逐事件交接。每组核对来源数、逐项工作、合并目标与通用请求总数。现行目标代次按各消费者的规则计算。

下表数字为交接 SQL 数与 WAL 字节。通用扫描另计 1 条 SELECT。WAL 来自独立的本地诊断 batch-2.ndjson.plans，5,384 个计划，先在保存点收集实际 SQL，回滚后以原绑定按顺序执行 EXPLAIN ANALYZE BUFFERS WAL，再回滚。只加总各语句根节点，避免重复计入子节点。含索引和锁写入，排除事务控制、回滚、后台任务及其他进程。原始语句回放触发仓库 SQL 规则，已从原生夹具移除，诊断脚本仅保留在本树私有目录。当前原生测试可复测 SQL 数和候选索引，WAL 仅报告该次观测。

| 规模 | 目标   |   普通现行 |     普通通用 |   互动现行 |      互动通用 |
| ---: | ------ | ---------: | -----------: | ---------: | ------------: |
|   10 | 热点   |  4 / 20474 |   30 / 16198 |  6 / 48716 |   100 / 66195 |
|   10 | 冷目标 |  4 / 20508 |   30 / 11866 |  6 / 69923 |   100 / 69474 |
|   10 | 混合   |  4 / 20494 |   30 / 16016 |  6 / 51363 |   100 / 66679 |
|  100 | 热点   | 4 / 207051 | 300 / 159570 | 6 / 529966 | 1000 / 654617 |
|  100 | 冷目标 | 4 / 206291 | 300 / 164510 | 6 / 750062 | 1000 / 710766 |
|  100 | 混合   | 4 / 204719 | 300 / 160422 | 6 / 565306 | 1000 / 688812 |

普通两路均每个来源写 1 条 SQL，互动命令每次 7 条，通用事实单写 1 条。命令包含业务事务与 Receipt，事实单写只用于核对前台没有逐监听登记。100 项热点互动交接通用实现逐事件锁定、写 5 个逐项及 3 个合并目标、确认来源，1,000 条 SQL 对现行 6 条。热点与混合 WAL 也较高，冷目标 WAL 低于现行。普通通用交接同样存在逐事件放大。保留现行 Interaction 专用结构化源和批量 SQL，普通 EventHub 的批量交接需再验证。

### 计划与并发

100 项普通现行扫描命中 outbox_events_pending_wakeup_index，互动现行命中 interaction_events_available_at_id_index，通用来源扫描命中 event_hub_events_available_at_id_index。通用逐事件锁源使用主键。现行互动领取及确认涉及待办与进度索引，通用指定 ID 领取使用主键。

batch-5.ndjson.plans 由 Repo.explain 采集，100 条合成事实生成 500 个逐项工作和 300 个合并进度。候选查询使用 FOR UPDATE SKIP LOCKED，均为 Limit、LockRows、Index Scan。逐项与进度各返回 25 行，命中 event_hub_work_items_due_index 和 event_hub_progress_listener_key_oldest_pending_at_id_index。各设 5 项过期后，分别返回 5 行并命中两表的 lease_until_id_index。这里只验证候选扫描，批量领取仍在 E3。

[工作回归](../../../backend/api/test/groupher_server/event_hub_work_test.exs)实际双连接等待行锁，确认与失败在释放锁时已过期，均拒绝写入。领取等待释放后才计算租约。三个并发请求交接两条来源，其中一条重复，结果为两份工作、一个目标和两次请求。反序提交后较小 ID 仍可扫描。锁等待分布、不同事务边界的成本和前台尾延迟留待独占采样。

## E2.4 保留证据

[保留夹具](../../../backend/api/test/groupher_server/event_hub_retention_test.exs)与工作回归共 15 项通过，13.0 秒。首次测试把已知目标与动态范围按位置识别，实际为规范键排序，改按稳定键核对。

- 仅重建目标时，完整文章与 Binding 可从 Progress 还原。两条来源共享操作身份，分别保留实际交接代次 1、2。覆盖至 1 时第二条仍欠账，最早等待保留。追平至 2 才清空等待。独立重建要求领域持有对应事实和必要删除键，夹具只证明目标与代次可表达。
- 历史监听按已知用户和 Binding 范围分别登记。用户项完成后，范围项失败代次为 1，首次入队时间保留，旧领取无法再确认。通过 WorkItem.event_id 可读原始快照和交接证据。目标已覆盖也不能据此释放仍有依赖的来源。
- 派发失败另有独立来源状态及代次。重放读取原交接凭据。清理、重提、外部结果和实际依赖解除仍需领域合同与 E4 验证。

## 待独占验证

固定同一业务结果、连接池、队列与时钟复测短事务与租约的锁等待、提交、尾延迟、停流追平、索引增长和失败恢复。E3 验证批量交接和隔离，E7 比较结构化适配，同一有效变化只保留一份事件。当前数据仅支持存储路径与候选索引判断。
