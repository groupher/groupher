# Accounts 关注事务事实

基线 fedeb6bd9a28eed8c6eadc92d7cb08e9e3136efe。该批覆盖 E5.1 关系事务及 E5.4 的事实来源。现行单路投递仍是 Jobs.AccountEvent。EventHub 生产登记、消息事务、恢复授权及旧生产者退役待统一切换。

## 事务入口

[关注](../../../backend/api/lib/groupher_server/accounts/fans/commands/follow.ex)和[取消](../../../backend/api/lib/groupher_server/accounts/fans/commands/unfollow.ex)由 GraphQL 认证上下文提供操作者，按目标登录名解析账户。命令先拒绝自关注。[写入层](../../../backend/api/lib/groupher_server/accounts/fans/persist.ex)在事务内按账户 ID 升序以 FOR NO KEY UPDATE 锁定双方，复核两边登录名并读取当前资料。并发写入使用锁内的资料重新计算双方计数及元数据，空资料先补默认值。取消取得原 UserFollower 行锁后按该行主键删除，同时删除反向关系。任一失败回滚整个命令。

[事实](../../../backend/api/lib/groupher_server/accounts/fans/fact.ex)在增删后取实际返回的 UserFollower 行和当前操作 UUID，创建与取消分别为 user_followed、user_unfollowed。relation_ref 为 UserFollower.id，actor 为 follower_id，recipient 为 user_id；created 为原行 inserted_at 的 UTC 秒。Meta.occurred_at 在创建时取原创建时间，取消时取本次关系删除后的 UTC 秒。取消和创建共享关系身份，重建获得新实例。数据库核实 accounts.followers.id 为 bigint，序列增量 1、NO CYCLE。禁止重置或复用旧 ID。

[副作用](../../../backend/api/lib/groupher_server/accounts/fans/effects.ex)在相同事务取得目标成就锁，按关系变化增减成就，再从事实派生现有任务所需的双方 ID 与动作。提交后刷新两方资料缓存。旧任务仅保存双方和动作，当前事实只在命令事务内使用。禁止从旧任务推导原关系或重建撤销凭据。接管时须让同一事务登记原事实和唯一投递意图，核对历史任务排空和当前授权后启用新消费者。

## 联验

使用专属 test 库，基线已迁移至 20261226010500。双连接用例使用独立提交的测试账户，显式清理各自关系与成就，账户受物理删除保护。

```bash
pnpm devhub db migrate --target test
cd backend/api
TEST_REF_ISOLATED=1 MIX_ENV=test mix test test/groupher_server/accounts/fans/follow_instance_test.exs test/groupher_server/accounts/fans/fans_test.exs test/groupher_server_web/mutation/accounts/fans_test.exs test/groupher_server/accounts/events/notify_test.exs --seed 0
RAW_SQL_BASE=fedeb6bd9 MIX_ENV=test mix lint.style
```

22 项通过，0 失败，9.1 秒。[实例联验](../../../backend/api/test/groupher_server/accounts/fans/follow_instance_test.exs)覆盖首次关注、重复关注和取消、同一关系重建、非法身份、缺失目标、反向操作、无效引用，以及双连接并发增删、重复竞争和互关。验证双向行、计数、元数据及成就。

以原生浏览器会话和 GraphQL mutation 在独立 Sandbox 内采集同一对账户的三次命令。SqlCapture 排除事务控制，未归属 SQL 为 0。单位为微秒。首次窗口含冷启动，后两次同进程。测试环境跳过旧任务入队。样本用于核对访问路径，未执行负载测试。

| 操作     | SQL 数 | 查询时间 | 窗口时间 |
| -------- | -----: | -------: | -------: |
| 首次关注 |     22 |    13960 |   340590 |
| 取消关注 |     19 |     4456 |     8261 |
| 再次关注 |     17 |     4742 |     6717 |

真实消息回读、撤销先到、旧任务迟到、正式恢复和切换需在统一消息存储上复验。此批未注册 EventHub 路由或改变旧任务消费方式。
