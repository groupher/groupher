# EventHub E2.1 持久化演练

基线 fbffa5c2c，E0 补漏 3aa60961b，分支 dude/meh-02-e2。新增迁移 [20261226010101](../../../backend/api/priv/repo/migrations/20261226010101_create_event_hub_events.exs)。本地独立测试库验证合成事实，当前装配无真实来源。

## 目标和恢复

- Dev Hub secondary cb917718ca377113，127.0.0.1:5432，PostgreSQL 14.23，用户 postgres。测试库 groupher_groupher_cb917718_cb917718ca377113_test，标记 purpose=test。恢复库 groupher_meh02_cb917718ca377113_e2_restore，标记 purpose=rehearsal、run=meh-02-e2。写前核对数据库名称、标记及活动连接。
- 迁移前 909 条，最新 20261221000200。按版本排序拼接后 MD5 为 ec752c7fcef9762159f6f671170d0953。public.event_hub_events 不存在，cms.command_receipts 0 行。
- 直连用 pg_dump -Fc --no-owner --no-privileges 备份，SHA-256 为 4edfdc4cdb2751945d8e09c09790d183ef1138bb34f9cd78562d424992324308。使用 pg_restore --single-transaction --exit-on-error --no-owner --no-privileges 恢复至独立空库。核对迁移集合、Receipt 数量、事件表缺失和标记一致。恢复库核对无活跃连接后回收，确认已删除。备份仅保留在本树私有临时目录。
- 在 backend/api 依次运行 `MIX_ENV=test mix ecto.migrate --to 20261226010101`、`MIX_ENV=test mix ecto.rollback --step 1`、再次 migrate。回滚前事件表 0 行、外部引用 0、额外连接 0。回滚后恢复原基线指纹，重迁后 910 条，最新 20261226010101，指纹 8bd9ee007811d1d39cfa91de0b3699ad。保留已迁移测试库供后续批次使用。
- pg_indexes 核对主键、唯一索引 (type,business_key) 和待派发部分索引 (available_at,id)。pg_constraint 核对身份和派发状态两组 CHECK。测试结束时事件表 0 行。带在途工作恢复与自动清理留待 E4。

## 合同和原生回归

现有 Accounts 关注与撤销通过 direct_pipeline，command_pipeline/runner.ex 生成或校验 UUID，旧 Job 忽略该操作身份。后续接管须直接传入命令的 operation_ref。CMS 的 command/receipt/runner.ex 校验 Receipt.operation_ref，cms/outbox.ex 强制 UUID。Interaction 的 upvote 经 receipt_pipeline，interactions/events.ex 以 Ecto.UUID 写入操作身份，子变化另存 suboperation_ref。通用持久化要求原始 UUID 字符串，缺失或错误时失败，禁止补造身份。

UTC 时刻沿用仓库 :utc_datetime 秒精度。来源使用 DateTime.utc_now(:second) 或原业务时刻。ISO 时间只含零微秒时规范为相同秒，非零微秒拒绝，禁止截断改变发生时间。保留原时刻和直接父事件，派生子操作由来源另行声明。

```sh
mix test test/groupher_server/event_hub_test.exs test/groupher_server/event_hub_persist_test.exs
RAW_SQL_BASE=fbffa5c2c MIX_ENV=test mix lint.style
```

15 项通过，8.7 秒。验证声明上限、真实 Ecto 读回、错误字段、JSON 编码大小、版本、操作身份、同事务回滚和双连接同键竞争。冲突回滚验证用户行、Receipt 和已登记事件均撤销，先前事实仍在。样式检查通过。

## 单次 SQL 采样

在独立测试库以 MIX_ENV=test mix run --no-start 启动 Repo，使用 SQL Sandbox 和原生测试 Facts 夹具，监听 [:groupher_server, :repo, :query]。分别以 0 和 2 个已登记监听器写入不同 Binding，重复同一事实，再改变关键快照。用 :timer.tc 记录外层事务时间，SQL 取 telemetry total_time，单位微秒。每项执行一次，包含冷启动和日志开销，禁止用作吞吐预算。

| 操作             | SQL 顺序                                        | 事务耗时 |
| ---------------- | ----------------------------------------------- | -------- |
| 首写，0 个监听器 | BEGIN 3169，INSERT 5229，COMMIT 2586            | 28912    |
| 同事实重放       | BEGIN 269，INSERT 413，SELECT 367，COMMIT 245   | 6701     |
| 关键事实冲突     | BEGIN 183，INSERT 353，SELECT 205，ROLLBACK 125 | 1026     |
| 首写，2 个监听器 | BEGIN 161，INSERT 530，COMMIT 136               | 934      |

两个新事件均只执行一次 INSERT。冲突走 ON CONFLICT DO NOTHING 后按唯一键重读，未更新旧记录。对 pending 且 available_at 到期的事件按 available_at、id 排序，LIMIT 25，EXPLAIN ANALYZE BUFFERS 返回 2 行，使用 event_hub_events_available_at_id_index，执行 0.023 ms，Heap Fetches 4。样本仅说明当前访问路径。E2.3 仍需普通与 Interaction 对照、热点等待与排空证据。
