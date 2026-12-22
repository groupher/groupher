# Interaction S2 后台消费效率

> 状态：进行中。以下为 S2.0 基线诊断，正式持续负载和候选验收仍待完成。

## 基准及环境

施工自 `d8ad327029b099ab87b95ca601c631ab4a3bb3d2`（PR #661 合入）开始。独立 worktree `dude/interaction-s2-consumption`，Dev Hub 登记 ID `7019c473959008f5`，dev/test 数据库分别为 `groupher_groupher_7019c473_7019c473959008f5_dev` 和 `groupher_groupher_7019c473_7019c473959008f5_test`，迁移至 `20261221000200`。S1 的 `mix.lock` 一致，独立克隆依赖源码及构建缓存后完整编译 1624 个 test 和 1632 个 dev 源文件。pnpm 从本机 store 离线复用依赖，Bun 1.5.0 使用已有用户安装。CodeGraph 在当前 checkout 初始化，但其索引未包含 Elixir，Elixir 以当前源码为准。

## 实际后台合同

```text
GraphQL -> Fact + InteractionEvent (同事务)
  -> InteractionDispatcher (200ms 补扫 / Oban 唤醒)
       -> ConsumerTodo + ConsumerProgress + 源确认 (同事务)
          |-> Stats: 当前 Fact、Fence、Bitmap、Count、revision、精确 Todo
          |     |-> Search: 远端文档期望及独立确认
          |     `-> Cache: 合并失效及独立确认
          |-> Preview: 独立合并进度、成员及 revision
          |-> Analysis: 按发生时间入账、精确 Todo
          |-> Ticket: 来源反馈 intent -> TicketFeedback Job
          |-> Achievement: 独立 credit / 确认
          `-> Notification: 聚合通知、邮箱投影、订阅 / 确认
  -> 终态数据满足恢复及留存合同后才可清理
```

[Dispatcher](../../../../backend/api/lib/groupher_server/cms/outbox/interaction_dispatcher.ex) · [消费调度](../../../../backend/api/lib/groupher_server/jobs/interaction_consume.ex) · [Todo](../../../../backend/api/lib/groupher_server/cms/outbox/interaction_queue.ex) · [Progress](../../../../backend/api/lib/groupher_server/cms/outbox/interaction_progress.ex) · [Consumer](../../../../backend/api/lib/groupher_server/cms/outbox/interaction_consumer.ex)

| 角色          | 触发条件                       | 确认及恢复                                                           |
| ------------- | ------------------------------ | -------------------------------------------------------------------- |
| Dispatcher    | 到期未派发来源，最多 500 条    | 同事务登记订阅并清除 source pending；跳锁领取，失败整批回滚          |
| Stats         | 点赞、收藏、表情等正式维度     | 最老目标公平领取，按维度八目标事务发布与精确 Todo 确认，Fence 防迟到 |
| Preview       | 同维度独立进度                 | 捕获 requested 代次，独立成员发布，失败拆批，租约恢复                |
| Analysis      | 文章互动历史                   | 精确 Todo 与历史入账同事务，独立修复及退避                           |
| Ticket        | Post 点赞/表情、注册来源及评论 | Todo 确认与反馈 intent 接力；TicketFeedback 独立完成                 |
| Achievement   | 点赞新增、收藏新增及撤销       | 按收件人或收藏身份分组，奖励和精确 Todo 同事务                       |
| Notification  | 点赞新增、合法收藏及评论       | 通知、去重、邮箱投影和 Todo 同事务；缓存提交后失效                   |
| Search        | Article Stats 发布及周期对账   | 捕获文档版本，外部交付后精确确认；迟到再登记对账                     |
| Cache         | Stats 发布                     | 按目标合并失效，成功后确认捕获代次                                   |
| Ticket Repair | Stats 独立修复                 | 独立 Progress，登记来源修复 intent 并确认                            |
| Retention     | 显式配置留存期限               | 只在确认、覆盖、回执及关联效果闭合时删除；默认关闭                   |

普通 Post 点赞派发 5 个 Todo（Stats、Analysis、Ticket、Achievement、Notification）；撤赞派发 3 个 Todo（Stats、Analysis、Ticket）。Preview 是独立 Progress 代次。Search、Cache 来自已发布统计的合并工作，因此派发的事件数量与实际交付数量分别统计。

## 诊断归因

30 秒诊断窗口开启 SQL 与 Oban 角色归因和锁探针，四个窗口共 21,473 次确认有效变化，全部无错误、最终 Fact 与 Stats 计数无差异，测试 2/2 通过。后台 SQL 包含事务控制语句、调度及 Job 管理。

| 并发及分布 | 有效/s | 后台 SQL/有效变化 | 峰值待办 | 最老 Todo 观测 ms | 排空 ms |
| ---------- | -----: | ----------------: | -------: | ----------------: | ------: |
| 4 热点     |  167.3 |              6.99 |      505 |              1490 |     263 |
| 4 分散     |  149.0 |              9.41 |     1307 |              3737 |     888 |
| 12 热点    |  209.0 |              2.45 |      972 |              1960 |     783 |
| 12 分散    |  183.5 |              3.35 |     4487 |             21624 |    4109 |

| 角色             | 4 热点 SQL | 4 分散 SQL | 12 热点 SQL | 12 分散 SQL |
| ---------------- | ---------: | ---------: | ----------: | ----------: |
| 调度及未细分后台 |       6551 |       3020 |        3151 |        1680 |
| Dispatcher       |       4570 |       2763 |        1735 |         971 |
| Stats            |       4703 |       6217 |        1914 |        2938 |
| Preview          |       4114 |       4556 |        1556 |        2032 |
| Analysis         |       4507 |       1502 |        1559 |         559 |
| Ticket           |       2287 |        596 |         914 |         310 |
| Achievement      |       2492 |        668 |         971 |         381 |
| Notification     |       3097 |       7033 |        1992 |        6258 |
| Search           |       1669 |       9819 |         757 |        2026 |
| Cache            |       1619 |       6086 |         932 |        1464 |

12 并发分散窗口峰值时 Notification 1947、Ticket 1198、Achievement 661，通知工作在该负载暴露明显瓶颈。Notification 6258 条 SQL 中 1194 条访问 notices、870 条读取 communities_subscribers、631 条读取 users（均 SELECT），另有各 559 条对 notices、notice_actors、notice_dedup 的写入。Stats 累计 query 11.102s、Notification 8.808s，Dispatcher 7.836s。调度、Dispatcher、Cache 的累计连接排队分别为 28.668s、15.641s、12.452s，体现连接资源竞争但不能单凭累计值判断等待因果。

[诊断原始窗口](interaction-s2-evidence/baseline-diagnostic.json.gz) · [基准编译产物摘要](interaction-s2-evidence/baseline-build.json)

## 隔离批次账单

采用 TestMate 回滚事务，非作者普通用户真实 GraphQL 单次写入、重放和新命令同值后分别直接调用正式消费者，直到空批；另从 CMS 正式命令入口产生 1/10/100/1000 可靠事件，热点为单目标同一用户交替加撤，分散最多 64 目标同一用户轮转，保持相同业务合同。直接批次为后台诊断，未启动实际 Oban 调度，因此 Job 次数以运行时归因另记。SQL 计数为业务语句，事务控制单独记录。9 个用例通过（72.7s）。

| 角色          | 单次首赞含尾批 | 单次撤赞含尾批 | 空批 |
| ------------- | -------------: | -------------: | ---: |
| Dispatcher    |              7 |              7 |    1 |
| Stats         |             19 |             19 |    2 |
| Preview       |             14 |             14 |    4 |
| Analysis      |             38 |             28 |    5 |
| Ticket        |             15 |             15 |    4 |
| Achievement   |             20 |              5 |    5 |
| Notification  |             37 |              5 |    5 |
| Search        |             18 |             18 |    4 |
| Cache         |             15 |             15 |    4 |
| Ticket Repair |              4 |              4 |    4 |
| 合计          |            187 |            130 |   38 |

[逐批 SQL 账单](interaction-s2-evidence/baseline-consumer-cost.ndjson.gz)，使用 `gzip -dc` 解压读取每行 JSON；压缩运行窗口同样可直接解压。

空批是逐角色主动探测的诊断成本。真实 Dispatcher 的 readiness 检查会跳过未就绪者。非作者首赞 GraphQL 14 SQL、撤赞 13、重放均 9、新命令同值均 13；首赞比 S1 作者本人场景多一条 `UPDATE accounts.users SET meta, updated_at`，同一非作者后续撤赞及重放无此更新；诊断样本已保留该语句的指纹。

| 事件规模 | 目标数热点 / 分散 | 热点 SQL | 分散 SQL | 分散 Notification / Search / Cache |
| -------- | ----------------- | -------: | -------: | ---------------------------------- |
| 1        | 1 / 1             |      188 |      188 | 38 / 18 / 15                       |
| 10       | 1 / 10            |      188 |      487 | 102 / 108 / 78                     |
| 100      | 1 / 64            |      188 |     2477 | 486 / 656 / 668                    |
| 1000     | 1 / 64            |      320 |     3128 | 980 / 656 / 668                    |

热点批次的重复动作最终按各消费者正式合同合并。分散目标要求独立通知、远端文档和失效确认，部分成本随独立目标自然增加。后续优先核查确认和无效领取的固定 SQL 成本、通知订阅存在查询、Search/Cache 每目标事务重复查询。

## 复现方式

使用当前独立 worktree 的正式源码及目标数据库。每个正式基准组开始前通过 Dev Hub 重建本轮 dev 库。`INTERACTION_S2=1` 时拒绝历史 S1 加载，采集实际编译 Dispatcher SHA256 和工作区提交 SHA。`INTERACTION_S2_INPUT_RATE` 指定每秒总发起计划，慢请求错过的节拍不补发突刺，报告实际尝试与计划差异。

```bash
cd backend/api
INTERACTION_S2=1 INTERACTION_A8=1 INTERACTION_A8_TEST_POOL_SIZE=2 \
INTERACTION_A8_BACKGROUND_POOL=2 INTERACTION_A8_SECONDS=30 INTERACTION_A8_PAIRS=1 \
INTERACTION_A8_CONCURRENCY=4,12 INTERACTION_A8_DIAGNOSTIC=1 INTERACTION_A8_DETAIL_SQL=1 \
INTERACTION_A8_REPORT="$output" MIX_ENV=test \
mix test test/performance/interaction_a8/runtime_load_test.exs --include performance --seed 0
```

```bash
INTERACTION_S2_COST=1 SCENARIO_SQL_ATTRIBUTION=1 \
SCENARIO_GRAPHQL_DIR="$PWD/../../docs/feature/interaction/roadmap/interaction-s1-evidence" \
INTERACTION_S2_COST_REPORT="$output" MIX_ENV=test \
mix test test/performance/interaction_s2/consumer_cost_test.exs --include performance --seed 0
```

持续窗口尚未完成，不据此给出容量结论。资源保护：仅在独立 S2 数据库发压，观测磁盘剩余空间、数据库等待、错误和积压；异常时保留证据并停止新增写入。

## 固定输入持续基准

配置 12 并发、64 个 Post、300 秒、总目标输入 100/s。实际确认 25,660 条（85.46/s），4,340 个节拍因写入延迟错过。输入计划与实际事件严格区别。最终无请求错误、无读错误、计数对账 0，后台 524,592 条 SQL（含事务控制）及 401.55s 累计 query 时间。实际积压峰值 858，最老 Todo 观测 3.248s，停写时已结清（探测 1ms）。两项 ExUnit 通过，数据库记录一次死锁，所以零死锁要求未通过。

| 分钟 | 待办首尾  | 峰值 |
| ---- | --------- | ---: |
| 1    | 12 → 179  |  548 |
| 2    | 155 → 84  |  858 |
| 3    | 169 → 163 |  422 |
| 4    | 115 → 89  |  407 |
| 5    | 226 → 53  |  676 |

Search 113,012 条 SQL、Cache 100,396 条，Notification 57,563 条。调度相关 SQL 53,736 条、累计 query 86.5s。本档位实际输入低于目标，积压未观察到持续增长，不能声称已稳定达到 100/s。

[固定输入原始窗口](interaction-s2-evidence/baseline-fixed-100-300s.json.gz) · [死锁两侧语句](interaction-s2-evidence/baseline-fixed-deadlock.txt)

死锁涉及一个事务锁可靠来源 `FOR UPDATE`，另一事务已经持有来源后尝试对账号资料执行 `FOR UPDATE`。现有复用 `Accounts.Profiles.Persist.rebuild_subscribe_state/1` 只修改用户计数和 meta，使用排他行锁会阻塞互动消费者的账号 `FOR KEY SHARE`。追加独立连接回归，旧版在共享身份锁持有时资料重建 3s 未完成，释放后才完成（1 失败、22 排除，5.3s）。候选应保持资料更新串行和账号身份脱离排他保护，消除这次锁升级。

## 开放持续基准

24 并发、64 篇分散 Post、300 秒。真实确认 50,907 条有效变化（169.56/s），请求 p95 466.017ms、p99 656.855ms，普通读 p95 760.002ms、p99 996.923ms。最终 Stats 计数对账无差异、零请求及读错误、零数据库死锁。但停写 30.145s 仍未排空，测试 1/2 通过（344s），整体失败。峰值待办 44,234，最老 Todo 观测 234.720s。

| 分钟 | 待办首尾        |   峰值 |
| ---- | --------------- | -----: |
| 1    | 24 → 16,417     | 16,837 |
| 2    | 16,998 → 23,164 | 23,164 |
| 3    | 22,999 → 29,915 | 29,915 |
| 4    | 29,957 → 36,483 | 36,544 |
| 5    | 36,652 → 43,458 | 44,234 |

最后采样未结清 Notification 19,292、Analysis 17,620、Achievement 5,724、Ticket 466、Cache 128、Search 63、Stats 57、Source 108。Notification 与 Analysis 是持续窗口需要优先处理的积压。Stats 虽然没有积压到同等规模，累计 query 126.4s 居首，调度相关累计 queue 281.8s、Dispatcher 151.6s、Cache 141.0s，说明独立后台连接存在显著竞争。

[失败原始窗口](interaction-s2-evidence/baseline-open-24-300s.json.gz)

首次窗口失败后保留全部 50,907 条来源。重启原版真实 Dispatcher 和消费者，开始观察时只剩 7,908 条 Notification Todo。19.427s 内全部自动追平，源数量不变、Stats/Preview 逐篇对账为零，Analysis 缺失为零（2/2 通过，25.7s）。此结果只证明重启恢复能力，仍未满足正常停写 10s 预算。

[恢复结果](interaction-s2-evidence/baseline-open-recovery.json)

## 候选实现

- Todo / Progress 的 `claim`、`recover` 从单事务先查 ID 再更新，替换为一条物化 CTE 集合更新。原有排序、上限、SKIP LOCKED、新领取代次和租约条件保留。
- 合并 Progress 的确认使用带精确代次、有效租约及覆盖范围的条件更新，正常路径省去重复锁读；错误路径仍区分无效 coverage 和 stale claim。Cache 的外部失效成功后可直接用原子确认，Search 文档键与 Progress 仍同事务确认。
- 通知同一批组先一次查已订阅的精确社区、用户组合，对缺失者复用既有订阅工作流和投影更新。已存在的通知组在首次读取时取得行锁，复用锁后的同版结果更新成员，避免第二次查同一通知。
- 自动订阅资料重建仅写非键字段，改为 `FOR NO KEY UPDATE`，允许同时持有互动身份 `FOR KEY SHARE` 的消费者；仍与账号脱离排他锁互斥。
- Analysis 对真实首次计数的参与者按文章累计一次集合 UPSERT，按文章 ID 有序取得冲突行，已有累计覆盖起点保持不变。

### 批次 SQL 对照

候选重跑前重新创建本 worktree test 库，9/9 用例通过，67.1s。首次新增对账断言直接读取包含 `roaringbitmap64` 的全 schema 导致 9 个断言失败，失败样本不计入对照；改为读取实际 Count 列，重新在清洁库复现。新断言逐目标对照 Fact、Stats，逐收件人核对通知与实际通知成员，核对成就次数。

| 场景             | 基准业务 SQL | 候选业务 SQL |  减少 |
| ---------------- | -----------: | -----------: | ----: |
| 单次首赞及尾批   |          187 |          155 | 17.1% |
| 单次撤赞及尾批   |          130 |          101 | 22.3% |
| 全部角色主动空批 |           38 |           22 | 42.1% |
| 1,000 条热点     |          320 |          274 | 14.4% |
| 1,000 条分散     |        3,128 |        2,750 | 12.1% |

| 1,000 条分散角色 | 基准 | 候选 |
| ---------------- | ---: | ---: |
| Dispatcher       |   13 |   13 |
| Stats            |  150 |  150 |
| Preview          |   76 |   68 |
| Analysis         |  505 |  436 |
| Ticket           |   26 |   20 |
| Achievement      |   50 |   42 |
| Notification     |  980 |  909 |
| Search           |  656 |  584 |
| Cache            |  668 |  526 |
| Ticket Repair    |    4 |    2 |

[候选逐批账单](interaction-s2-evidence/candidate-consumer-cost.ndjson.gz)

本批定向 Dispatcher、租约、发布、效果及恢复用例 43/43 通过（32.5s），资料锁升级的独立连接回归通过（2.4s）。

### 第一版持续候选（fd341787d）

24 并发、64 篇分散 Post、300 秒，确认 43,722 次（145.60/s），峰值待办 29,948，最老 Todo 208.459s。请求 p95 576.497ms、p99 873.630ms，普通读 p95 930.528ms、p99 1291.971ms；停写超过 30s 未结清（测试 1/2，360.1s）。与基准相比有效输入下降 14.1%，因此不能将积压下降 32.3% 当作同输入容量收益。有效变化均成功、零死锁、Stats 计数差异零。最后积压 Notification 15,113、Analysis 11,061、Achievement 1,966。

实际 Oban Job 累计排队 Notification 200.3s、Analysis 204.5s、Achievement 218.4s，Stats 11.5s、Preview 16.8s。后台 Ecto Queue 累计等待 853.1s，Dispatcher 扫描所在进程 104.5s，Oban Producer 115.8s。Stats 累计 query 128.6s，调度扫描及入队 45.9s，连接占用与共享效果队列等待仍是主要问题。

[第一版持续候选](interaction-s2-evidence/candidate-open-24-300s.json.gz) · [第一版重启恢复](interaction-s2-evidence/candidate-open-recovery.json)

重启后，原版候选剩余 2,418 条 Notification 待办，7.291s 自动结清，源数量 43,722 不变、Stats/Preview 和 Analysis 对账无差异。

新增候选以保留现有接口为前提：Stats / Preview 每组独立事务提交后归还连接；只读取可靠事件而不修改载荷的 Analysis 和 Effects 使用 `FOR SHARE`，仍排斥来源身份擦除与留存删除。Dispatcher 一次用相关 `EXISTS` 探针读取各类未被已调度 Job 覆盖的就绪 Todo 和发布进度，保留原角色顺序、到期条件及补扫周期。

第二版候选 Dispatcher、效果、Analysis、发布和恢复定向 44/44 通过（27.8s），真实自动调度与独立消费者来源共享锁专项 2/2 通过（7.3s，24 项排除）。
