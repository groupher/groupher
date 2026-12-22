# Interaction S2 后台消费效率

> 状态：本轮施工与验收完成，部分通过。后台 SQL 成本收益已复测；高压持续消费、发布时间及全部测试通过仍有缺口。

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

30 秒诊断窗口无法单独支持持续容量结论，300 秒结果见后文。资源保护：仅在独立 S2 数据库发压，观测磁盘剩余空间、数据库等待、错误和积压；异常时保留证据并停止新增写入。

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

### 第二版持续候选（987075057）

24 并发、64 篇分散 Post、300 秒，确认 49,217 次（164.0/s），请求 p95 501.353ms、p99 696.323ms，普通读 p95 807.275ms、p99 1097.051ms。零请求、读错误与死锁，Stats 计数对账无差异。峰值待办 26,676，最老 Todo 205.085s，停写 30.071s 未结清（1/2 测试通过，357.9s）。与相同开放模型基准相比，前台吞吐下降 3.28%，积压峰值下降 39.69%，但两侧实际输入并不完全相等，正常持续消费预算仍失败。

| 分钟 | 待办首尾        |   峰值 |
| ---- | --------------- | -----: |
| 1    | 24 → 9,641      |  9,802 |
| 2    | 9,542 → 13,374  | 14,202 |
| 3    | 13,236 → 15,946 | 17,927 |
| 4    | 16,235 → 19,510 | 20,119 |
| 5    | 20,004 → 25,429 | 26,676 |

末端 Notification 15,200、Analysis 9,013、Achievement 471，Ticket 275。Stats 累计 query 91.9s、Preview 48.4s、调度 48.0s，相比上一候选降低。两者归还连接后自身累计 queue 提高，其他角色及 Dispatcher 的累计等待有所下降；总 Ecto 后台 queue 仍为 972.6s。当前调度仅在相同资源内调整工作粒度，仍未证明高压下公平性及追平时限。

[第二版持续原始窗口](interaction-s2-evidence/candidate-v2-open-24-300s.json.gz) · [第二版重启恢复](interaction-s2-evidence/candidate-v2-open-recovery.json)

第二版恢复时剩余 876 条 Notification 待办，2.987s 自动结清。49,217 条源身份保持完整，Stats/Preview 和 Analysis 对账无差异。

## 同输入 50/s 对照

基准与第二版候选各使用空隔离 dev 库、24 操作者并发、64 篇 Post，固定输入计划 50/s、300 秒。13 个生产差异模块按固定 Git SHA 在独立测试 VM 加载，校验源码 SHA256、实际加载模块 BEAM MD5、BEAM SHA256。基准使用本轮起始 dev 代码，候选使用 `987075057`。两侧各 2/2 ExUnit 成功，原版后台检测到一次与 100/s 基准同型死锁，候选零死锁。实际输入差异约 0.58%，无请求错误、无读错误、最终计数差异 0。

| 指标                |              基准 |              候选 |
| ------------------- | ----------------: | ----------------: |
| 实际有效变化        |            14,951 |            14,878 |
| 实际有效/s          |             49.76 |             49.47 |
| 计划未发起          |                49 |               122 |
| 请求 p95 / p99 ms   | 479.302 / 775.233 | 446.390 / 750.497 |
| 普通读 p95 / p99 ms | 547.927 / 956.143 | 524.525 / 990.255 |
| 后台 SQL            |           530,405 |           429,546 |
| 后台 SQL / 有效变化 |            35.476 |            28.871 |
| 后台累计 query s    |           368.514 |           326.659 |
| 后台累计 queue s    |           289.395 |           289.424 |
| 峰值待办            |               617 |             1,051 |
| 最老 Todo 观测 ms   |             3,235 |             7,812 |
| 自动排空 ms         |                31 |               242 |
| 死锁                |                 1 |                 0 |

| 角色 SQL     |    基准 |    候选 |
| ------------ | ------: | ------: |
| Dispatcher   |  32,965 |  32,743 |
| Stats        |  40,819 |  39,785 |
| Preview      |  34,590 |  20,178 |
| Analysis     |  35,674 |  28,607 |
| Ticket       |  19,901 |  12,223 |
| Achievement  |   8,914 |   6,391 |
| Notification |  57,350 |  45,633 |
| Search       | 128,349 | 128,275 |
| Cache        | 116,754 |  61,744 |
| 调度及未细分 |  55,089 |  53,967 |

单位后台 SQL 下降约 18.62%，累计 query 降低 11.36%。Cache 及 Preview 固定工作成本改善明显，Search 在此输入速率的总语句数基本持平，需继续评估跨目标发布事务和实际交付代次。候选仍有最老 Todo 超过 5 秒的采样，正常时效预算未全部满足。两次固定负载测试均正常完成并写入完整报告，外层复现脚本在测试完成后的读取位置因运行中编辑脚本退出，两个已记录的 ExUnit 结果及逐窗口证据有效。后续运行中保持脚本内容稳定。

[50/s 基准](interaction-s2-evidence/fixed-50-baseline.json.gz) · [50/s 候选](interaction-s2-evidence/fixed-50-candidate.json.gz) · [基准死锁](interaction-s2-evidence/fixed-50-baseline-deadlock.txt)

## 正式三轮开放窗口

同资源前台 12/后台 2 连接，64 篇 Post、24 位操作者、4/12 并发、30 秒热点和分散。原版与第二版候选各 12 窗，顺序 B→C、C→B、B→C；每组通过 S2 Dev Hub 重建本轮 dev 数据库。开启角色归因并每 10 次读探针采集一次逐角色累计 Todo 完成、Progress 代次及最老待办。源事件、Todo 和 Progress 代次各自独立统计。采样包含测量开销，双方口径相同。

| 轮/并发/分布 | 有效/s 基准→候选 | p95 ms      | p99 ms      | 峰值待办  | 排空 ms   |
| ------------ | ---------------- | ----------- | ----------- | --------- | --------- |
| 1/4/热点     | 146.0→169.9      | 78.9→71.7   | 435.9→343.1 | 493→483   | 20→204    |
| 1/4/分散     | 120.5→170.5      | 125.9→76.8  | 428.9→255.4 | 1296→998  | 406→559   |
| 1/12/热点    | 187.3→252.2      | 222.7→158.0 | 610.3→454.8 | 892→860   | 938→411   |
| 1/12/分散    | 210.0→172.8      | 213.8→244.3 | 428.3→561.9 | 5033→3723 | 3898→3384 |
| 2/4/热点     | 150.3→119.2      | 89.5→103.7  | 322.6→508.1 | 583→424   | 204→503   |
| 2/4/分散     | 127.2→163.3      | 89.7→84.5   | 483.5→236.3 | 1283→1438 | 1255→1304 |
| 2/12/热点    | 220.3→222.3      | 192.6→192.1 | 450.8→469.4 | 926→4356  | 203→274   |
| 2/12/分散    | 219.1→246.1      | 172.5→163.1 | 466.4→387.1 | 6179→5137 | 5722→5200 |
| 3/4/热点     | 115.1→163.8      | 122.0→80.2  | 473.3→313.8 | 450→565   | 209→1     |
| 3/4/分散     | 96.9→183.8       | 116.0→76.2  | 558.9→235.0 | 1106→873  | 2156→201  |
| 3/12/热点    | 79.9→192.8       | 545.1→226.5 | 836.6→492.2 | 842→735   | 539→1     |
| 3/12/分散    | 129.9→220.6      | 368.5→207.1 | 625.0→488.2 | 5549→4386 | 6035→3872 |

| 场景三轮中位数 | 有效/s 基准→候选 | 请求 p95/p99 ms         | 普通读 p95/p99 ms        |
| -------------- | ---------------- | ----------------------- | ------------------------ |
| 4 热点         | 146.0→163.8      | 89.5/435.9→80.2/343.1   | 535.2/1081.5→344.1/928.1 |
| 4 分散         | 120.5→170.5      | 116.0/483.5→76.8/236.3  | 519.9/958.9→252.0/341.1  |
| 12 热点        | 187.3→222.3      | 222.7/610.3→192.1/469.4 | 609.8/1283.4→396.7/586.2 |
| 12 分散        | 210.0→220.6      | 213.8/466.4→207.1/488.2 | 472.8/804.8→439.4/570.7  |

全部窗口无写/读错误、无数据库死锁、最终计数无差异。累计确认 54,489→68,752，按各窗口实际时间统计有效吞吐；单位后台 SQL 5.085→4.155，数据库 query/变化 10.893→8.034ms。峰值积压 6,179→5,137，最慢排空 6.035→5.200s。最老 Todo 24.455→16.141s，仍未达 5s。Notification 最老年龄 24.494→16.151s，Analysis 14.494→6.201s，Achievement 17.494→9.504s，Ticket 8.494→5.091s。Stats 1.945→3.062s。

保留所有不利样本。第二轮 4 热点吞吐下降，第一轮 12 分散吞吐下降，12 分散 p99 三轮中位数上升 4.7%。第三轮基准 12 热点只有 79.9/s，系统波动明显，因果缺乏更细的主机资源证据。不能把累计吞吐增幅全部归到生产优化。

- 第 1 轮：[基准](interaction-s2-evidence/matrix-1-baseline.json.gz) · [候选](interaction-s2-evidence/matrix-1-candidate.json.gz)
- 第 2 轮：[基准](interaction-s2-evidence/matrix-2-baseline.json.gz) · [候选](interaction-s2-evidence/matrix-2-candidate.json.gz)
- 第 3 轮：[基准](interaction-s2-evidence/matrix-3-baseline.json.gz) · [候选](interaction-s2-evidence/matrix-3-candidate.json.gz)

使用本轮固定入口 `bash backend/api/test/performance/interaction_s2/run_matrix.sh fixed|matrix|fairness`，保护条件为本轮专属 worktree 与至少 3GiB 可用磁盘，每窗口输出新文件，测试日志保存在 `.playwright/interaction-s2/`。

## 低频目标和混合热点公平性

同一 A8 原生混合负载，12 并发、30 秒热点（文章点赞/撤销、表情、收藏、评论反馈）叠加独立普通 Post 哨兵和读探针。实际 Ticket 来源绑定，Search 使用本地确认适配器。双方各 25 个有效哨兵样本、无删失、无探针错误。上界从写响应结束至首次可见读取算起，是真实可见时间的保守观测上界。

| 指标                          |          基准 |    第二版候选 |
| ----------------------------- | ------------: | ------------: |
| 有效/s                        |        110.45 |        125.83 |
| Stats p95/p99 上界 s          | 1.671 / 1.750 | 1.136 / 1.166 |
| Preview p95/p99 上界 s        | 1.695 / 1.766 | 1.108 / 1.149 |
| 峰值待办                      |           725 |           608 |
| 排空 ms                       |             2 |             1 |
| 写、读错误及计数/实际反馈差异 |             0 |             0 |
| 数据库死锁                    |             3 |             0 |

候选两项 p99 上界达到 2s 预算，p95 上界均仍超过 1s，无法证实达标。样本数有限，只能证明该低频目标有效推进，不能证明所有普通目标的 300 秒持续公平性。

[混合热点基准](interaction-s2-evidence/fairness-baseline.json.gz) · [混合热点候选](interaction-s2-evidence/fairness-candidate.json.gz)

## 最终消费者成本复测与 S1 注册场景

基准 `d8ad327029b099ab87b95ca601c631ab4a3bb3d2`、候选 `987075057617b20208370a6d7b9d2f5782b5b8ab`，两侧分别验证实际加载模块的源码及 BEAM 摘要。专属 test 数据库重建后先后执行 12 个成本用例，两侧均 12/12 通过（48.7s / 50.7s）。保留全量 SQL 指纹和消费者单批测量，空闲尾批计入以下 SQL 总数。

| 消费者        | 普通点赞 | 普通撤赞 | 1000 事件分散 |
| ------------- | -------: | -------: | ------------: |
| Dispatcher    |      7→7 |      7→7 |         13→13 |
| Stats         |    19→19 |    19→19 |       150→150 |
| Preview       |    14→10 |    14→10 |         76→68 |
| Analysis      |    38→34 |    28→24 |       505→436 |
| Ticket        |    15→11 |    15→11 |         26→20 |
| Achievement   |    20→16 |      5→3 |         50→42 |
| Notification  |    37→34 |      5→3 |       980→909 |
| Search        |    18→13 |    18→13 |       656→584 |
| Cache         |     15→9 |     15→9 |       668→526 |
| Ticket repair |      4→2 |      4→2 |           4→2 |
| 合计          |  187→155 |  130→101 |     3128→2750 |

前台普通点赞首次 14→14，撤赞首次 13→13，重放均 9→9，重复无变化均 13→13。自身作者点赞、撤赞、热态再点赞的后台总 SQL 分别为 178→146、130→101、160→127；10 个不同 Actor 热点与分散分别为 309→276、603→536。空闲/重复/重放尾批 38→22。1、10、100 个单 Actor 热点均 188→156，1000 事件热点 320→274。10、100、1000 事件分散分别为 487→419、2474→2175、3128→2750。

[最终基准成本](interaction-s2-evidence/final-baseline-consumer-cost.ndjson.gz) · [最终候选成本](interaction-s2-evidence/final-candidate-consumer-cost.ndjson.gz)

运行 `pnpm scenario:run post.upvote post.undo-upvote background.outbox background.oban background.projection --check sql`。S1 已注册 SQL 场景有效样本 10/10，通过且 unattributed 均为 0；首次点赞、撤赞均 13，重放均 9，其他稳定及重复场景 13，间隔重放和恢复 9，与 S1 预算一致。三个 background 入口没有注册 SQL 维度，选择器未将其纳入本次 SQL 场景；后台行为由本轮消费者成本、定向和 A8 运行时试验覆盖。[注册场景报告](interaction-s2-evidence/s1-registered-sql-report.json.gz)

## 固定输入资源时间与剩余瓶颈

沿用前述 50/s 的实测窗口，以下为后台角色 SQL 累计 query / queue（秒）。并行连接时间可累加，不能将其作为墙钟时长。

| 角色         | 基准 query / queue | 候选 query / queue |
| ------------ | -----------------: | -----------------: |
| Dispatcher   |      37.07 / 55.33 |      38.61 / 32.30 |
| Stats        |       36.18 / 3.82 |      29.74 / 27.90 |
| Preview      |       21.64 / 3.47 |      14.37 / 34.48 |
| Analysis     |      23.79 / 22.27 |      22.78 / 21.70 |
| Ticket       |      15.95 / 21.06 |       9.27 / 16.50 |
| Achievement  |        8.20 / 7.59 |       5.90 / 12.49 |
| Notification |       36.21 / 9.27 |       29.29 / 5.93 |
| Search       |      52.15 / 30.18 |      57.29 / 25.46 |
| Cache        |      40.52 / 36.53 |      24.81 / 32.48 |

该固定负载 Search 的数据库时间居首，SQL 数几乎持平且 query 增加约 9.9%。低成本空领取和确认、通知订阅 N+1、Cache 重复事务、Analysis 单目标重复计数是已处理的放大项。剩余高压瓶颈集中在 Notification、Analysis 的独立 Todo 产消差，以及 Stats/Preview、Search 和调度对有限数据库连接的竞争。Dispatcher 存在空扫及确认固定成本，派发 fan-out 则由业务订阅合同决定。当前数据能确认连接竞争存在，无法将连接池独立认定为唯一容量上限。

固定窗口数据库统计：插入 165,881→166,016，更新 395,501→417,134，提交 261,712→268,348，回滚 1→0，记录的数据库体积增量 44,007,424→44,662,784 字节，BEAM runtime 109,499→107,931ms。候选的 SQL 语句减少与数据库行更新次数增加同时发生。前台 Ecto queue 累计 601.826→510.686s，前台 query 累计 1147.299→1073.935s；请求 p50 37.967→34.516ms，普通读 p50 24.683→25.404ms。数据库 CPU、WAL/事件、连接瞬时占用的精确归属缺测，PostgreSQL block I/O 时间字段未启用有效采集，不作零耗时解释。原始窗口含锁采样、数据库行与磁盘增量计数。

## 本轮剩余与后续工作

- 300s 开放 24 并发持续负载仍失败：候选峰值 26,676，最老 Todo 205.085s，停写 30s 后仍有待办。固定 50/s 正常排空达标，但最老 Todo 7.812s 超出 5s。短开放正式矩阵亦存在超龄样本。
- 混合热点中低频发布 p99 达标，Stats、Preview p95 上界仍超过 1s。采样只覆盖本轮哨兵目标，低频末条 3s 在更长持续负载仍缺正式对照。
- 后续 S3 按正式 Scenario 推广 Interaction 其他入口 SQL 优化；S4 完成真实浏览器行为、跨页面一致性和用户感知时效；S5 在更多持续固定速率、混合热点和部署资源配置下定位稳定容量边界；S6 补齐长期消费者级资源、WAL、CPU、积压和发布时效观测预算。保留 Search、Notification、Analysis 的高压成本与 Stats/Preview 连接排队为后续重点。

## 回归执行记录

初次全新专属 test 数据库执行 `MIX_ENV=test mix test --exclude skip_ci --max-cases 8 --seed 0`。943.5s，3660 通过 / 3663 执行，3 失败，57 跳过，104 排除。

- `AsyncDispatchTest:50` 集合就绪探针测试单条全库领取断言受到其他合法待办影响。重建 test 库后原用例定向 1/1 通过（1.4s）。修正测试为本夹具派发后使用独立 consumer 名称，同时追加未来到期过滤检查，当前模块 3/3 通过（2.4s）。无生产代码改动。
- `PipelineStaticCheckTest:75` 静态报告构建在 `GraphAnalyzer.reachable_keys/3` 超过 60s。全新测试库定向仍超时（60.0s）。
- `McpQuotaTest:9` 独立连接池授权窗口测试在 `Task.async_stream` 默认 5s 等待超时。新库定向仍超时（5.2s）。

已通过 `mix compile --warnings-as-errors`、本轮测试文件格式检查、`mix lint.style`、`mix lint.context`。两项测试辅助代码的模块引用及跨行 `if` 形式按 Lint 修正，语义保持一致。全量最终复跑在修正测试后再次重建 test 数据库并独立执行。

最终复跑使用同一命令、全新 test 库、无并行 Lint 或性能负载。862.8s，3661 通过 / 3663 执行、2 失败、57 跳过、104 排除。S2 新增 Dispatcher 测试在完整套件中通过；仅剩上述 Pipeline 和 MCP Quota 超时，均已在新库单独复现。两者的实现文件本轮无改动。后续将本独立 worktree 的 13 个生产差异文件临时恢复至起始 `d8ad3270`，校验生产源码与起始版本无差异，在重新建立的 S2 test 库分别定向执行两个失败用例；Pipeline 60.1s 同位置超时、MCP Quota 5.1s 同位置超时。恢复候选源码至 HEAD 后重新 `mix compile --warnings-as-errors`，生产路径无工作区差异。两项均在优化前于本地同环境复现，完整回归仍未达到全部通过。

## 实际短暂停机验证

第二版候选分别在专属 dev 数据库重建后执行原生 A8 混合场景的 `INTERACTION_A8_DOWNTIME_SECONDS=5` 和 `INTERACTION_A8_ANALYSIS_DOWNTIME_SECONDS=5`。4 并发，1 秒每 lane，实际暂停 5.918s / 5.670s；两侧均成功确认 20 次有效变化。

| 验证项                                | Dispatcher 停机 | Analysis 停机 |
| ------------------------------------- | --------------: | ------------: |
| 恢复完整报告耗时（含 10s 可见性探针） |         10.537s |       10.458s |
| 30s 内自动恢复                        |            通过 |          通过 |
| source / Ticket feedback 待办恢复后   |           0 / 0 |         0 / 0 |
| 写入错误、最终计数差异、Analysis 缺失 |       0 / 0 / 0 |     0 / 0 / 0 |
| 独立历史早到事件确认                  |          不适用 |        已确认 |
| ExUnit                                |    2/2（43.0s） |  2/2（41.4s） |

恢复后实际业务对账包含混合互动 Stats/Preview 与 Ticket 反馈，Analysis 场景还验证暂停时未确认的来源及恢复期间的早期历史事件。恢复报告的耗时包含固定 10s 哨兵可见性探针，因此不能直接当成自动排空精确时延。保留此前三个高压重启恢复窗口。更长的整小时停机及各故障矩阵组合未在这轮复跑。[Dispatcher 恢复证据](interaction-s2-evidence/final-dispatcher-outage.json) · [Analysis 恢复证据](interaction-s2-evidence/final-analysis-outage.json)

## Stats 大积压真实执行计划

候选恢复并重新编译后，使用已有 A8 原生性能测试，在隔离 test 回滚事务内合成 1,000,100 条同一热点 Stats Todo。`INTERACTION_A8_FAIRNESS=1`，通过 `InteractionQueue.targets_query/3` 和 `Repo.explain(:all, analyze: true, buffers: true, format: :map)` 实际执行领取查询。两个用例 2/2 通过，耗时 107.0s。普通目标在两条候选目标中被领取，选择 6.160ms，Stats 正式发布 585.946ms，计数为 1。

计划实际执行 0.172ms，规划 0.328ms。Nested Loop 的外侧使用 `interaction_consumer_progress_pending_index` 扫描 2 个候选，内侧使用 `interaction_todos_unfinished_target_index` 两次各读取 1 行。12 个 shared hit、0 个 shared read、0 个临时块，未发生全热点 Todo 扫描。该场景验证既有 Stats 公平领取策略在百万热点样本下仍有效；Search 远程发布、Notification、Analysis 的高成本语句没有逐条执行计划对照，需继续保留为待办。

[实际 PostgreSQL 执行计划](interaction-s2-evidence/final-stats-fairness-plan.json)

## 验收结论

| 验收方向         | 判断     | 证据                                                                                                                             |
| ---------------- | -------- | -------------------------------------------------------------------------------------------------------------------------------- |
| 后台 SQL 优化    | 通过     | 固定 50/s 单位 SQL -18.62%、数据库累计 query -11.36%；隔离单事件点赞 187→155、撤赞 130→101、空闲 38→22                           |
| 消费效率         | 部分通过 | 24 个正式开放短窗口，单位 SQL 5.085→4.155，单位 query 10.893→8.034ms；300 秒开放高压仍有明显产消差                               |
| 正常持续消费     | 部分通过 | 固定 50/s 排空 0.242s 达标，最老 7.812s 超标；24 并发 300 秒开放后 30s 未追平                                                    |
| 发布时间、公平性 | 部分通过 | 低频 Stats / Preview p99 上界 1.166 / 1.149s 达标，p95 上界 1.136 / 1.108s 尚未证明满足预算；百万热点 Stats 普通目标公平领取通过 |
| 故障恢复         | 部分通过 | 定向代次、租约、来源并发测试及实际重启、两类短暂停机通过，未复跑全部历史 F01–F24 组合及长停机                                    |
| 前台 SQL 非退化  | 通过     | S1 已注册首次点赞、撤赞均 13 SQL，重放均 9；10/10 SQL 样本                                                                       |
| 前台延迟及吞吐   | 部分通过 | 固定输入写请求 p95/p99 下降，普通读 p99 上升 3.6%；开放 24 并发 300 秒吞吐下降 3.28%，不能宣称无退化                             |
| 完整后端回归     | 部分通过 | 3661/3663 通过，剩余两项超时在起始版本同环境独立复现                                                                             |

**最终判断：部分通过，可以进入人工 PR Review，仍需补足容量、时效与资源证据。** 本轮保留本地分支、原始测量和失败证据；是否 push 或创建 PR 由用户另行授权。主仓库工作区不参与施工和发压。

## S2.6 — 第二轮消费诊断和复现入口

第一轮 PR Review 确认固定 50/s 下后台 SQL 与 query 时间下降，但峰值积压与最老 Todo 退化。本轮从 `b3a5099155053556cf1fc256a4205cb6669c67e1` 继续，保留第一轮历史记录。

`bash backend/api/test/performance/interaction_s2/run_matrix.sh probe round1 100 120 2` 将目标速率、秒数及后台连接数明确作为诊断参数，`round1` 为第一轮固定版本，`candidate` 为当前提交。每次在 `.playwright/interaction-s2/run-*` 独立目录输出报告、日志和状态。数据库清理仍由 Dev Hub 执行，限已登记且停止运行的 secondary 数据库，校验实际归属。原始证据归档为独立文件。

每十次正常读探针累计采样 Todo（总数、完成、送达、终态、最新完成时间）和 Progress（requested/applied、最大代次差、连续待处理年龄），以及同角色的 SQL 和 Oban job累计时长、实际非空 claim CTE 的返回行数。`python3 backend/api/test/performance/interaction_s2/summarize_role_series.py <report.json[.gz]>` 计算首末有效采样之间的产消差；Todo 与 Progress 代次分开统计。每 Job 工作量是区间估算，非空 claim CTE 单独提供实际领取批次和行数，历史原版实现的非 CTE 领取不能从该字段推算。进度年龄为连续未完全覆盖时间，不能直接视作用户可见延迟。

第一轮 30 秒固定计划 50/s，实际 47.389/s，2/2 通过。[原始诊断](interaction-s2-evidence/round2-start-50-30s.json.gz)。补充 120 秒固定计划 100/s，实际 78.375/s，确认 9,431，有效错误及最终差异均为 0，排空 1ms，最大积压 1,693，最老 Todo 11.584s。23 个有效角色采样，区间 115.966 秒。其实际输入不足计划 100/s；不可将此窗口视为 100/s 稳定容量证明。

| 角色 | 输入/s | 完成/s | 净积压/s | Job/s | 非空 claim/秒 | 每次领取行数 | SQL/Job |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Notification Todo | 39.736 | 39.736 | 0 | 0.362 | 0.819 | 48.505 | 375.905 |
| Analysis Todo | 78.739 | 78.040 | 0.698 | 0.931 | 2.104 | 37.090 | 63.611 |
| Achievement Todo | 39.736 | 39.736 | 0 | 0.414 | 0.698 | 56.889 | 29.125 |
| Search Progress 代次 | 41.115 | 40.969 | 0.147 | 0.690 | 1.587 | 15.674 | 475.750 |

第 56.9 秒附近 Notification 344 条（11.589s），Analysis 312 条（10.589s），Stats 83 条（4.589s）；在第 73.6 秒三者待办均为 0。该窗口显示短时调度或连接争用，不能仅凭结束时整体追平认定通过。[原始角色时间序列](interaction-s2-evidence/round2-start-100-120s.json.gz)

此前 1000 分散事件消费者真实 SQL 账单中，Notification 的订阅关系 SELECT（20 次、累计 304.2ms）、送达键 UPDATE（128 次、291.8ms）和通知 INSERT（64 次、284.7ms）居首。Analysis 的 Todo 确认（182.0ms）及周期检查点修正（52 次进度 UPDATE、52 次事务结束）为可进一步核查的成本。优先尝试减少每个效果组的共享锁、订阅、邮箱和检查点事务开销，并保留实际交付、代次、身份及事务失败隔离合同。
