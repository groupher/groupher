# EventHub E2.2 工作与进度演练

工作分支 dude/meh-02-work，基线 eb7ccd521。迁移与首轮原生验证在 #673 的 af6130076 工作树上完成。仅测试声明，无真实来源切换。

## 迁移与恢复

- 独立 secondary cb917718ca377113，PostgreSQL 14.23，127.0.0.1:5432，用户 postgres。受管测试库 groupher_groupher_cb917718_cb917718ca377113_test，purpose=test。恢复副本 groupher_meh02_cb917718ca377113_e22_restore，purpose=rehearsal、run=meh-02-e22。
- 迁移前核对归属、活动连接 0 和事件表 0 行。910 个版本，最新 20261226010101，按排序版本号拼接的 MD5 为 8bd9ee007811d1d39cfa91de0b3699ad。用 pg_dump -Fc --no-owner --no-privileges 备份，SHA-256 为 7f4d3f1f7fac9fdb82f0fdc0c667a637dc1c955e322114d63bc0c3c5d098923f。恢复副本执行 pg_restore --single-transaction --exit-on-error --no-owner --no-privileges，版本集合、事件与 Receipt 数量一致。副本已核对归属和连接数后回收，私有备份保留至验收。
- backend/api 执行 `MIX_ENV=test mix ecto.migrate --to 20261226010102`，核对三表空、额外连接 0 后运行 `MIX_ENV=test mix ecto.rollback --step 1`。回滚恢复原指纹。首轮 PostgreSQL 截断待办索引名，改用 event_hub_work_items_due_index 后再次迁移。最新 20261226010102，911 个版本，指纹 17718f9b0280be68576fd76649dce66a。保留专库供后续验证。
- pg_indexes 首轮核对 WorkItem 和 Progress 共 9 个索引，含各自主键、业务唯一键、待办及租约部分索引和 WorkItem 的 event_id 索引。pg_constraint 核对三表 11 项约束已验证，包括来源外键、状态及覆盖边界。重迁已核对短索引名。重迁后再次核对 11 项均为已验证状态。

## 交接边界

[迁移](../../../backend/api/priv/repo/migrations/20261226010102_create_event_hub_work.exs)要求现有事件表为空。发布时在同一行保存 expected_routes。明确无监听用途单独记录，其他事件固定监听键、回调模式、工作类型和事务责任。未交接来源遇缺失或新增监听器、未知合同及非法目标时隔离。已交接来源重复读取首次凭据，禁止扩大历史去向。

[交接入口](../../../backend/api/lib/groupher_server/event_hub/handoff.ex)锁定单一来源，在同事务保存精确子项、合并请求和实际 handoff。每目标申请独立代次，保存对应监听键及目标。若出现部分冲突，整次回滚保留待派发来源。领取时数据库保存 captured_requested。确认只接受高于已应用且不超过领取快照的覆盖。无独立持久证据时拒绝更高代次。失效领取不能补记失败。

当前候选上限为每事件 32 个监听器、每监听器 64 个子项、每事件共 256 个去向，单个子项或目标键最多 1536 字节。expected_routes 与 handoff 分别限制 JSON 编码 16 KiB。候选租约 30 秒，退避上限 86400 秒。以上均待实测校准。首次等待按事件插入或工作登记时间记录，部分推进、退避及重领保留原起点。

## 原生验证状态

```sh
mix test test/groupher_server/event_hub_test.exs test/groupher_server/event_hub_persist_test.exs test/groupher_server/event_hub_work_test.exs
RAW_SQL_BASE=eb7ccd521 MIX_ENV=test mix lint.style
```

首轮 25 项通过，14.9 秒。覆盖显式零监听、路由漂移、范围键、异型维度、过大证据、三去向冲突回滚、不同 Binding、重复交接、同目标并发、反序提交、领取上限、已过期重领及退避。初次双连接测试因 Sandbox 连接所有权失效而失败，改为在独立连接内读回后通过。

新增锁等待反例已复现旧实现问题。A 仅持有 FOR UPDATE 锁，B 在租约有效时发起确认，pg_stat_activity 确认 B 等待行锁。A 等待数据库判定租约过期后释放，B 仍写入 completed。已改为同事务先锁行，再检查数据库时钟。同样的等待使 30 秒租约在领取返回时只剩 28 秒。修复后领取按锁后数据库时间计算，确认和失败均返回 stale_claim。基线 eb7ccd521 上 28 项通过，15.0 秒，覆盖成功派发次数、空值、非法身份、失败分类及超界参数。

## 单次 SQL 采样

在受管测试库使用 Sandbox 和 Repo 查询遥测，按调用统计耗时，事务控制另计。一个逐项监听加一个合并监听，第二事件复用目标。首次调用包含预热成本。

| 操作                   | 实际 SQL                                       |     耗时 μs |
| ---------------------- | ---------------------------------------------- | ----------: |
| 持久化                 | INSERT                                         |       22110 |
| 扫描                   | SELECT                                         |        4905 |
| 首次交接               | SELECT FOR UPDATE、INSERT 两次、UPDATE         |       13951 |
| 重放                   | SELECT FOR UPDATE                              |         496 |
| 第二事件写入及合并交接 | INSERT、SELECT FOR UPDATE、INSERT 两次、UPDATE |        1135 |
| 逐项领取 / 确认        | 各一次 SELECT FOR UPDATE、UPDATE               | 1868 / 1091 |
| 合并领取 / 确认        | 各一次 SELECT FOR UPDATE、UPDATE               |   999 / 946 |

首次逐项领取另有两条连接初始化查询。两次交接产生两条逐项工作、一个进度行和两次进度请求，重放零写入。expected_routes 与 handoff 的 pg_column_size 为 192 和 204 字节。两行均已交接时，待办扫描走 Seq Scan 和 Sort，命中 1 个缓存块，执行 0.026 ms。索引选择、锁竞争、WAL 与尾延迟需按真实规模复测。
