# MSG2/3 隔离读写与授权对照

基线 8917710cd，受管独立 test 库，PostgreSQL 14.23。CMS 请求门面先行，MSG2/3 只依赖 MSG1 表。正式入口仍使用现有传输与存储。规模样本和限制见[MSG1.3～1.5](messaging-msg1-3-5.md)。

## 事实和阅读

- [事实写入](../../../backend/api/lib/groupher_server/messaging/notification_store.ex)按收件人升序锁定，按原范围和规范发生批量认领。每份依据保留原实例，迟到订阅不增加代次。已证评论和回复走 Attribution。Mention 先撤留终局，迟到确认不复活。组转 Single 保留阅读，原 Single 回落复用 ID。已知发生但缺证时走[待查](../../../backend/api/lib/groupher_server/messaging/notification_wait.ex)，恢复时复核原范围、发生时间与授权代次。变更代次或超期隔离。
- [关注交接](../../../backend/api/lib/groupher_server/messaging.ex)由调用方事务先按双方账户升序取得锁，核对原关系、创建及删除证据。原关系 ID、双方身份和创建时间必须一致。先撤到时无成员行，原操作者须由上游保存原创建证据。未完成 E5 真实工作流接线。
- [请求回读](../../../backend/api/lib/groupher_server/messaging/notification_request.ex)核对本人有效消息，再由 CMS 读取原请求。社区请求允许主体、创建人和当前管理人。共同作者先查当前文章访问资格，再限请求对象或管理人。系统过期允许无真人操作方。
- [阅读确认](../../../backend/api/lib/groupher_server/messaging/notification_read.ex)使用本人绑定的加密引用，按看见的上界推进组进度。全分类操作凭据保留首次计数。隐藏成员不参与计数和排序，恢复后按原代次与阅读上界判定。已追平列表及摘要要求调用方验证授权覆盖。滞后时按[活动顺序](../../../backend/api/lib/groupher_server/messaging/notification_scan.ex)有界续查并核对原事实。修订变化拒绝旧游标，摘要超预算拒绝返回部分计数。

## 复验

### 重放与撤销补验

原始回复从 Group 转为 Single 后，批次重放按原成员及其目标核对身份。原展示关联用于追溯，重放不能退回旧组。相同事实核对原操作者、范围、发生、目标和已确认代次。相同键但来源证据冲突时整批回滚。首发按原业务时间核对同批、跨批及快照入口。已撤销的订阅依据保留原代次和终局凭据，独立撤销不改变仍有其他依据的 Mention。先撤后到与同一事实的迟到确认不得重建已撤依据。

反例见[互动终局](../../../backend/api/test/groupher_server/messaging/notification_terminal_test.exs)与[首发快照](../../../backend/api/test/groupher_server/messaging/notification_snapshot_test.exs)。本轮基线 9b750caaf，单独执行两文件共 14 项通过。预先复现时，完整提及与订阅独立撤销已通过，回复转 Single 后重放和首发时间改写两项失败。

在 backend/api 运行以下命令。CMS 门面及相邻权限测试 7 项通过，1.5 秒。MSG2/3 及 MG0、MSG1 联合回归 64 项通过，3.6 秒。首次并发测试仅覆盖追加先于确认，补上确认先关闭旧组、追加另建新组的合法断言后复验通过。

```bash
MIX_ENV=test mix test test/groupher_server/cms/request_detail_test.exs test/groupher_server/cms/communities/admin_request_gate_test.exs test/groupher_server/cms/passport/article_co_author_test.exs --seed 4
MIX_ENV=test mix test test/groupher_server/messaging/notification_store_test.exs test/groupher_server/messaging/notification_race_test.exs test/groupher_server/cms/mentions_mg0_test.exs test/groupher_server/messaging/attribution_test.exs test/groupher_server/messaging/message_concurrency_test.exs test/groupher_server/messaging/message_facts_test.exs --seed 4
```

24 种跨日顺序按独立事务逐条提交，96 条形成 24 个组，反序重放不重复。双设备确认至 100 后保留 5 条新活动，撤销 103 后余 4 条，旧确认不能读掉新活动。隐藏 2、4 后读至 3，追加 5 并恢复，只有 4、5 未读。已读组关闭后重新建组，原历史仍可见。

## 访问成本与待验

本地单收件人小样本，包含事务控制，计时单位微秒。下表为候选开发阶段的单次观测，临时负载和首次编译会影响墙钟。不作性能预算。

| 操作                        | SQL 次数 | query_time 合计 | 入口耗时 |
| --------------------------- | -------: | --------------: | -------: |
| 同组追加 100 条             |        8 |            8267 |    12118 |
| 混合首发、请求、点赞 100 条 |       11 |           16095 |    20079 |
| 同组重放 100 条             |        5 |            2390 |     3883 |
| 单组 100 条列表与阅读引用   |        5 |            2479 |     9604 |
| 双分类摘要                  |        1 |             303 |      624 |
| 单条确认当前组              |        7 |           16922 |    32739 |

待验真实授权覆盖与失效、可恢复任务及保留期、百万组增量人数投影、滞后游标增长和真实 Gate 成本。统一切换前仍需全部来源在途对账、GraphQL、生成客户端、账户摘要与缓存联验。
