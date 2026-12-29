# 管理员首发快照与独立恢复

2026-12-26，基线 8917710cdabfd3162ad8956d366770183b87b96b，前置读写提交 ed42d6bf79a82757bd1bd9c90706289c71c2de43。受管独立 test 库，PostgreSQL 14.23。[迁移](../../../backend/api/priv/repo/migrations/20261226010600_create_publication_snapshots.exs)与[首发样本](../../../backend/api/test/groupher_server/messaging/notification_snapshot_test.exs)只验证目标表和候选入口。

## 来源与授权

社区管理员通知按首次发布命令捕获，与绑定首次合法公开 P1 分立。原业务发生、原操作和首次发布业务时间由 CMS 冻结。当前旧事件不能证明完整发生和发布时间，夹具显式提供新发生和固定时间。原事件 ID 只作来源定位。同一发生换投递 ID 保留一份快照及原名单。空名单也冻结，后续管理员变更不能补发。原事件丢失后按本人、有效展示和原社区当前权限读取。

首发快照按社区与文章、社区与发生分别唯一。原名单用复合外键限定原快照、范围和本人事实。跨人、跨范围和错误发生均拒绝。去敏保留防重身份，清除作者快照与标题，重放拒绝恢复。真实账户注销、范围变更及保留期待联验。

## 演练

- 前置版本 912，239 张表，受管库空消息事实，用户 279，现役通知和提及均为零。实际版本集合逐项匹配本地迁移。私有备份 SHA256 为 `2fe0bdf3585e1cfa7aecd9e02dbe70209b74ef4c4001dcff76420fec1edf16fe`。备份和清单保留在本树 .playwright/MEH04-msg2-8917710cd。
- 另建独立恢复副本，恢复后核对版本、表、用户、现役消息数量一致。735 条约束中 43 条数组整体转文本数组与逐项转换的表示有差异，统一转换表达后逐条一致，SHA256 为 `617a7e32d8a981f4ac9f892de0c0292f95500d4b0c0ab36fc79f7afb8d2cb351`。核对归属和无其他连接后回收恢复副本。
- 空表回退至 912 再上行到 913，241 张表。插入一条专属去敏快照后执行回退，收到 publication snapshots are not empty，版本及快照保留。按独立样本 ID 清理该条。生产回退须先停写并核对归属，非空时不得用空库回退流程。
- 在 backend/api 执行以下回归，69 项通过，0 失败，3.8 秒。

```bash
MIX_ENV=test mix test test/groupher_server/messaging/notification_store_test.exs test/groupher_server/messaging/notification_race_test.exs test/groupher_server/cms/mentions_mg0_test.exs test/groupher_server/messaging/attribution_test.exs test/groupher_server/messaging/message_concurrency_test.exs test/groupher_server/messaging/message_facts_test.exs test/groupher_server/cms/request_detail_test.exs test/groupher_server/messaging/notification_snapshot_test.exs --seed 4
```

## 当前授权实测

单条首发冻结、重放、详情及已核准摘要分别执行 10、8、27、7 次 SQL，含事务控制。query_time 分别为 8830、3878、8016、7394 微秒，入口分别为 14952、6137、14225、13237 微秒。单次隔离观测仅用于核对访问形态。详情的当前 Gate 调用成本仍需复验。

真实文章解绑后，在失效投影尚未更新时检查原社区权限。详情拒绝，按来源批量授权的列表为空，核对摘要归零。该回调限首发，混合来源需按领域授权覆盖。正式接线还需验证授权变更与首次确认交错、失效延迟、额度和恢复、权威原时间、现役在途任务与旧凭据对账。

隔离对照的滞后游标随已见组数量增长，当前仅核对可见顺序。正式接管前需固定长度续查、授权修订和事实水位联验。阅读引用在同一 Single 换流后按当前分类扣减。现有确认只检查投影可见状态，需补原事实、连续权限和所见锚点的锁内复验。
