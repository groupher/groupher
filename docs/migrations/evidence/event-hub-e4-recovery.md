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
