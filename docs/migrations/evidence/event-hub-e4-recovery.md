# EventHub E4 恢复凭据迁移

本树 dude/meh-02-dispatch，基线 f0a314d7f。独立受管 secondary cb917718ca377113，PostgreSQL 14.23，直连 127.0.0.1:5432，用户 postgres。演练限本树的空测试库和一次性恢复副本。

## 数据与恢复基线

源为 groupher_groupher_cb917718_cb917718ca377113_test，登记 purpose=test。迁移前活动连接 0。Event、WorkItem、Progress、CMS CommandReceipt 均为 0 行。按版本逐一核对本地迁移 911 个，缺失与多余均为 0。最新 20261226010102，按升序版本号拼接的 MD5 为 17718f9b0280be68576fd76649dce66a。

pg_dump -Fc --no-owner --no-privileges 生成私有 before.dump，SHA-256 为 357d56011e88554d10c5fb5fe37b95f502a3567cf2be44f344c3452b941bdba4。恢复库 groupher_meh02_cb917718ca377113_e4_restore，purpose=rehearsal，run=meh-02-e4。执行 pg_restore --single-transaction --exit-on-error --no-owner --no-privileges 后，版本指纹、三张事件表和 Receipt 数量与基线一致。再次核对归属和连接为零后回收恢复库，确认已删除。私有备份保留至验收。

## 迁移与逆向验证

[迁移](../../../backend/api/priv/repo/migrations/20261226010400_create_event_hub_recoveries.exs)仅新增 public.event_hub_recoveries。操作 UUID 独立唯一，work_type、work_id 和 failure_generation 共同唯一。来源保留失败状态，执行工作另保留监听键和领取代次。凭据记录发起人分类、受控引用、原因、原错误和尝试次数。多态工作身份在恢复事务中按实际工作表核对。

从 backend/api 执行以下命令。空表且无额外连接时才回滚。

```sh
MIX_ENV=test mix ecto.migrate --to 20261226010400
MIX_ENV=test mix lint.db_columns
mix test test/groupher_server/event_hub_recovery_test.exs
MIX_ENV=test mix ecto.rollback --step 1
MIX_ENV=test mix ecto.migrate --to 20261226010400
MIX_ENV=test mix lint.db_columns
mix test test/groupher_server/event_hub_recovery_test.exs
```

首次迁移与重迁均为 912 个版本，最新 20261226010400，指纹 aebbd10ac561e3ba425d36c05c11407b。回滚删除新增表并恢复基线指纹。对照 pg_indexes 核对两个业务唯一索引和主键。pg_constraint 确认主键、身份与审计检查均已验证。最终四张 EventHub 表为空，无额外连接。

两轮列名检查均通过。[原生用例](../../../backend/api/test/groupher_server/event_hub_recovery_test.exs)两轮各 2 项通过，分别耗时 0.09 和 0.08 秒。用保存点验证重复操作 UUID、重复失败身份、不同代次和工作类型、非法审计分类、空发起人和非法错误码。测试事务已回滚。最终列名查询耗时 50.5 ms，解码 0.8 ms，连接排队 862.1 ms，包含首次连接准备。

本轮仅验证空库迁移顺序与审计凭据数据库边界。真实来源仍按各领域既有路径执行。

## 含数据回档

独立测试库同一迁移版本。使用受控 owner 和手动 Oban。首次本地采集脚本未启动 Oban.Registry，初始化中止。补上 Oban 应用初始化后，用单独连接提交夹具，生成 6 个事实、5 个逐项工作、1 个目标、1 份恢复凭据和 1 个唤醒任务。除夹具外未发现其他事件、工作、进度、恢复或 Job。按表内 ID 排序拼接 JSON 行计算 MD5，只记录计数和指纹。

pg_dump -Fc --no-owner --no-privileges 生成 with_data.dump，SHA-256 为 a0010b4b6f0a78953b9987f1fa93e17a8beb62c9883f5e06b0dd20f4ae9dfe48。恢复到独立副本 groupher_meh02_cb917718ca377113_e4_data，标记 purpose=rehearsal、run=meh-02-e4-data。按同一 pg_restore 命令恢复。来源与恢复副本均为 912 个版本，版本指纹 aebbd10ac561e3ba425d36c05c11407b。

| 表       | 行数 | 恢复前后相同的 MD5               |
| -------- | ---: | -------------------------------- |
| events   |    6 | 1035d8625f8fa72385faaffc758bc870 |
| items    |    5 | 69959b36299ef88fa3eeff5576a20940 |
| progress |    1 | f242eed71496a5474203253a2c12d0b3 |
| recovery |    1 | 01dd0daee339be7ad4a26e504db155f5 |
| jobs     |    1 | cb04a5b762f8160c5ed2689dd8d4b60e |

副本只读确认 1 条未派发来源、1 个已完成工作、1 个已过期领取、1 个未知结果冻结、1 个尚未到期的延期和 1 个已重投待领取工作。合并目标 requested=5、applied=2。审计原失败代次和原领取代次均与当前重置行一致。验证后释放副本，按来源操作 UUID、工作身份、目标键和已确认的 Job ID 在独立测试库事务内清理样本。四张表与本次 Job 均为零行，额外连接为零。私有备份保留。

## 恢复与清理回归

[保护夹具](../../../backend/api/test/groupher_server/event_hub_protection_test.exs)使用限定测试装配。两连接同时重投同一失败代次，一次重置和一次既有凭据读回，只有一个唤醒任务。错误权限、已替代、过期、外部未知和等待期未到均拒绝。Oban 未启动时重置与凭据一起回滚。清理只处理显式候选，保留未完成子项、原事实依赖、尚有审计的记录及待处理失败。独立重建夹具按完整目标推进，过期重提由测试 owner 拒绝。范围交接回滚后重领，分页替身在第二页写入后终止，恢复只补第二页，旧领取不能确认。

初次清理查询依赖错误的表别名，改为对唯一真实表使用 FOR UPDATE。随后保留分支误入删除处理，增加列表守卫后复测通过。原生 11 项保护回归通过。无 owner 时 `MIX_ENV=test mix event_hub.status --failed --listener notices` 返回 unauthorized，默认拒绝。测试装配只读查询验证角色、失败筛选、截断、来源凭据与覆盖，未暴露正文或目标键。

### 实际 SQL

另用 Sandbox 采集一次小样本，Repo 查询遥测以每个调用为窗口，业务 SQL 数排除事务控制。采样脚本首次有尾括号错误，修正后在准备额外来源时收到测试 owner 的 expired_fact，移除该额外写入后复测。全部 5 个窗口均 collected，未归属和错误均为 0。计时含首次连接、语句准备和监测开销，不能用于预算。

| 窗口                 | 业务 SQL | 窗口 μs |
| -------------------- | -------: | ------: |
| 已授权逐项恢复与唤醒 |        8 |   54493 |
| 同操作重放           |        2 |    3017 |
| 状态列表             |        4 |    8282 |
| 单来源交接与覆盖     |        3 |    2364 |
| 未完成子项阻止清理   |        2 |    2600 |

64 项 E3 回归、2 项数据库约束和 11 项保护测试组成的聚焦运行共 77 项通过，本轮 77 项耗时 17.1 秒。直接调用测试 owner 和手动 Oban，不启动共享服务。出库验收仍需真实 owner 的权限、作用域、目标有效期、供应商接收未知、已删除身份保护及长期清理条件。测试的范围游标和分页效果以独立夹具进度行代替。重放与清理测试只覆盖受控业务身份，未证明真实领域可释放去重凭据。

## 退役凭据与重提

迁移 20261226010401 在独立 test 库新增 public.event_hub_retirements。event_id 主键，event_type 与 key_digest 联合唯一，约束类型 1 至 128 字节、摘要 32 字节。迁移前四张业务表及命令凭据为空。原 912 个版本，最高 20261226010400，指纹 aebbd10ac561e3ba425d36c05c11407b。备份 SHA-256 为 c955b41d0404f010e239501f5ee5f43ede20dc5829824ce635d63e5c1cb8f452。临时演练库单事务恢复及空表回退均复核相同指纹。再次前进后 913 个版本，指纹 f3f0004018b69ef79a66f954341ad1b9，主键与检查约束有效。演练库已删除。以上为合入 Messaging 迁移前的快照。已产生退役记录时必须保全凭据和对应业务状态，禁止单独回退此表。含退役记录的回档待验。

双连接反例中清理事务已删源并写凭据，保持未提交。第二连接 INSERT 等待唯一键，pg_stat_activity 确认锁等待。清理提交后，写入在默认 READ COMMITTED 下执行独立查询，命中凭据强制回滚，即使外层忽略结果也无新事实。无 owner 及策略改为 :retain 后重提仍拒绝。异类型同键和同类型新键可登记。来源查询区分退役和未知。恢复逐项工作按来源、工作顺序锁定，和清理一致。

独立 Sandbox 单次采样，业务 SQL 排除事务控制。初次采样夹具未交接额外来源，补齐交接后复测。以下窗口均 collected，未归属为 0，首次执行含准备开销。

| 窗口           | 业务 SQL | 窗口 μs |
| -------------- | -------: | ------: |
| managed 首写   |        2 |   48235 |
| managed 重放   |        2 |    2343 |
| retain 首写    |        2 |    1220 |
| retain 重放    |        2 |    1141 |
| 逐项恢复及唤醒 |        9 |   13907 |
| 恢复重放       |        3 |    1356 |
| 状态列表       |        4 |    2055 |
| 来源检查       |        3 |    1717 |
| 保留           |        2 |    1311 |
| 移除并登记退役 |        9 |    3899 |

首写由单条插入增加一次退役检查，重放仍为冲突插入和首次事实读取。恢复增加一次来源锁。前批成本样本在新检查前采集。真实权限查询和实际准备成本另验。新基线 59f1d5440 上 78 项聚焦回归通过，种子 557958，耗时 16.0 秒。到期夹具改用固定过去时间，避免一秒临界值。

## #693 补验

本树 dude/meh-02-recovery，HEAD 8774c63f2044943864612437e39b1691b530bb7d，无迁移文件改动。仍在本树 cb917718ca377113 的受管 test 库直连 PostgreSQL 14.23。五张 EventHub 表、Oban 和 CMS CommandReceipt 初始为零，额外连接为零。914 个迁移版本与本地文件数量一致，最新 20261226010401，版本指纹 cfc248c6c4b03b44e6ed0c85f265cc6c。使用私有备份 empty42.dump，SHA-256 为 b72839fdad0f0d4297075cc8d85d4210be3560d485e704f06b200297cf21b187。

### 含退役记录的恢复

通过独立测试脚本在 backend/api 用 `MIX_ENV=test mix run --no-start` 仅启动 Repo、手动 Oban 和测试装配。首次脚本缺右括号，确认零行后修正。提交已交接且完成的事实，清理后由 Query 读回 retired，再写同类型新版本。备份 retired.dump，SHA-256 为 1a4e26c9720c2e2027d8f1cf99e0b6c5ec63a4cdde082ad9d91f62a5572cd60b。按前述 pg_dump 和 pg_restore 选项恢复至 groupher_meh02_cb917718ca377113_e4_retired，标记 purpose=rehearsal、run=meh-02-e4-retired。备份耗时 1.05 秒，恢复 1.87 秒。

| 表                    | 行数 | 恢复前后相同的 MD5               |
| --------------------- | ---: | -------------------------------- |
| event_hub_retirements |    1 | bc2bf216c26f62e3ac3bc49f27038610 |
| event_hub_events      |    1 | 22c0cce84cf7c96218c316596f531946 |
| event_hub_progress    |    1 | 051d06c887e822a2020c7d4b4c754efe |

副本版本指纹一致，工作、审计、Job 和命令凭据均为零。按同身份前一版本重算 SHA-256 匹配一条退役凭据，旧来源 ID 无事实，新来源待派发。核对主键与联合唯一索引，在回滚事务内执行同键冲突忽略。副本只做数据库级比对，应用拒绝重提由原生用例验证。核对归属及零连接后回收副本。私有备份保留至验收。

### 独立进程调度和中断

各次通过独立 BEAM 进程加载同一测试声明，使用 PostgreSQL 共享待办。手工调用 EventHubWake.wake/1 和 EventHubConsume.consume/2，用实际 Oban 任务行核对入队及去重。计时为单次调用窗口，包含首次执行开销，无吞吐推断。

- 第一进程补扫后领取 notices 第 1 代并退出，未登记后续唤醒。第二进程在 30 秒租约内只发现 search，完成目标且不能重领 notices，耗时 26.85 ms。到期后第三进程补扫两次，新增任务数为 1、0，消费两次分别处理 1、0。最终第 2 代完成，目标 requested=applied=2，补扫为空，耗时 81.714 ms。全程无新增来源。
- 两进程分别准备好后由标准输入屏障同时放行。补扫新增数为 0、2，耗时 19.416、75.967 ms。实际仅 notices 和 search 各一条任务，来源仅交接一次，工作一项，目标 requested=1。第三进程逐条消费，两个角色各处理一项，补扫为空。
- 交接在锁定待派发来源后的 work_keys 回调中终止整个进程。连接消失后来源仍待派发，工作及进度均为零。新进程重扫，健康目标追平。隔离监听器模拟持续不可达，前七轮均延期，立即重领均为空。每轮用夹具将到期时间移至过去，第八轮隔离为失败代次 1。补扫为空，清理保留来源。每轮均为 8 条业务 SQL，未归属为零，耗时依次为 5843、5447、5208、4846、4065、8251、5733、5684 μs。状态复核首次查询字段歧义，限定表别名后确认失败 8 次。

每组按操作、源、工作、目标、退役摘要和实际任务 ID 清理本组夹具，末次五张表、Job 和命令凭据均为零，额外连接为零，版本指纹一致。手动消费后 Oban 任务行仍为 available，仅验证持久工作排空。自动调度和单连接中断另见下文。网络分区仍待验证。

### 放行边界

- E0.A 沿用 B0、B2 及旧入口盘点。接管前按实际部署核对旧任务、混合工作和在途凭据。E0.B 的 Asset、Press、CDN、Review 和 Email 仍须逐目标确认期限、原键、供应商受理与查询能力、未知冻结及授权恢复。直接 HTTP 和动态调用另查。
- E1 静态声明、未知版本拒绝和环路报告已有原生覆盖。真实接入时须重新核对两端 Registry、派生终止、无变化不发布、事务责任及跨版本路由。当前装配为空。
- E4.1 至 E4.3 受控重投、退役防重、脱敏查询有夹具证据。真实权限范围、已受理但确认丢失的对账、匿名化后重提和清理与人工恢复并发仍须验证。E4.4 真实范围扫描及分页见 Subs S2。长期积压与受限准入、解除保护后追平、自动调度故障恢复另验。
- 本轮仅签收独立测试入口与上述故障样本。E5 按 INT-07 验证实际关注、撤销及通知；E6、E7 按来源验收，禁止据此切换真实工作。

### Oban 自动调度与单连接中断

同一 HEAD 和独立测试库。单次 `MIX_ENV=test mix run --no-start` 进程内临时编译 Registry，将空装配替换为合成事件、普通 search 和隔离 notices。加载受控 owner。仅启动 Repo 和 Oban，使用实际 Jobs.event_hub_options 配置，testing 为 disabled，peer 为 Isolated，notifier 为 PG，cms_outbox 并发 2，event_hub_isolated 并发 1。插件仅保留 Cron，生成每分钟 EventHubWake。未手工触发补扫或消费。启动后 23227 ms 内观察到 3 个任务均首次完成，普通队列补扫和消费各 1，隔离队列消费 1。来源已交接，一项工作完成，目标 requested=applied=1，复扫为空。等待包含分钟边界与 250 ms 轮询，只用于验证调度。停止 Oban 后按本次 3 个任务 ID 和来源清理。生产装配仍为空。

断连脚本首次缺右括号，确认无写入后修正。独立进程领取 notices 第 1 代，监听器在执行事务中写入临时进度后、确认前标记专用连接。仅由另一测试连接按本库、事务内随机标记、当前后端 PID、客户端类型和事务状态精确匹配该连接并终止。下一次查询返回 DBConnection.ConnectionError，临时进度回滚，工作仍为 claimed，未写完成时间，健康 search 已追平。未中断数据库服务或共享连接。

在 30 秒租约自然到期后，新进程补扫只发现 notices，第 2 代完成，旧代次确认返回 stale_claim。临时进度只登记一次，复扫为空。恢复消费单次采样 7 条业务 SQL，22925 μs，未归属为 0。按本次来源与目标身份清理，五张表、Job、命令凭据及额外连接均为零，914 个版本指纹一致。此次为提交前断连，提交结果未知和外部受理后断连须另验。
