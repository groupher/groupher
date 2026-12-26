# Messaging 用户消息

> 状态：current

本页记录当前代码入口。规划中，同次回复并 @ 只展示一条 Mention，按 Notice 独立保存提醒依据与渠道结果。目标由 Messaging 统一维护展示、未读摘要及投递安排，Accounts 提供用户入口。新设计尚未实施，按[Notification 与 Mentions](roadmap/messages.md)、[Accounts.Inbox 与 DeliveryMan](roadmap/inbox-and-delivery.md)、[实施与切换](../../migrations/messaging.md)阅读。

## 当前路径

查阅[MSG0 入口和在途清单、MSG1.1 候选及反例](roadmap/msg0-msg1-1.md)。身份仍待 MG0 联审，纯裁决尚未接入生产路径。

```text
Accounts.Fans / CMS / Interaction
   +-- request / first publication --> Messaging.Notify --> Notices
   +-- activity ---------------------> SendNotice --------> Notices
   '-- direct mention ---------------> SendMention -------> Mentions
                                                              |
                  Accounts.Mailbox <----- unread projection --+
GraphQL mailbox
   +-- status ------> Accounts.mailbox_status --> User.mailbox
   '-- list / read -> Messaging.Inbox ---------> Notice / Mention
```

- [Mailbox resolver](../../../backend/api/lib/groupher_server_web/resolvers/accounts/mailbox.ex)从当前登录用户取身份。列表经 Messaging.page_messages 和 [Inbox](../../../backend/api/lib/groupher_server/messaging/inbox.ex) 进入 Mentions.Query 或 Notices.Query。按类型标已读时，[Inbox.Persist](../../../backend/api/lib/groupher_server/messaging/inbox/persist.ex)只改本人尚未读的行。
- [Accounts.Mailbox](../../../backend/api/lib/groupher_server/accounts/mailbox.ex)维护账户摘要与缓存。[MarkRead](../../../backend/api/lib/groupher_server/messaging/commands/mark_read.ex)和 [MarkReadAll](../../../backend/api/lib/groupher_server/messaging/commands/mark_read_all.ex)的 change 直接调用 Persist。现有代码能改行，不据此认定所有入口都已在同事务刷新摘要。用[查询](../../../backend/api/test/groupher_server_web/query/accounts/mailbox_test.exs)、[已读操作](../../../backend/api/test/groupher_server_web/mutation/accounts/mailbox_test.exs)及[账户摘要](../../../backend/api/test/groupher_server/accounts/mailbox/mailbox_test.exs)交叉验证。
- [SendNotice](../../../backend/api/lib/groupher_server/messaging/commands/send_notice.ex)区分独立命令和调用方持有事务的批量操作。前者在事务中更新摘要，提交后失效缓存。后者返回受影响收件人，外层负责同事务同步摘要和提交后失效。[Notify](../../../backend/api/lib/groupher_server/messaging/notify.ex)包含请求和首发的专门路径，逐类核对实际落库，不能把返回成功直接当作送达。
- [Mentions.Persist](../../../backend/api/lib/groupher_server/messaging/mentions/persist.ex)按目标、内容版本与收件人防重。文章过滤作者自身，评论分支在该函数中不做同样过滤。修改前核对上游过滤和[提及测试](../../../backend/api/test/groupher_server/messaging/mention_test.exs)。

## 名称和数据现状

[前序 Notices 计划](../../migrations/messaging-notices-refactor.md)记录 M1/M2 已有本地实现、尚未发布。其[迁移](../../../backend/api/priv/repo/migrations/20261118017000_cutover_messaging_notices.exs)将 notifications 重命名为 notices、action 改为 type，投递凭据改为 notice_dedup。代码中仍有 [Notifications.Query](../../../backend/api/lib/groupher_server/messaging/notifications/query.ex) 和 [Messaging.page_notifications](../../../backend/api/lib/groupher_server/messaging.ex) 的旧读路径。**两个 Schema 名称不代表同一数据库中同时存在两份可合并的通知数据。** 实际库版本、外部调用和发布情况须在 MSG0 核实。

当前通知合同来源是 [notice.contract.json](../../../packages/contracts/notice.contract.json)。[生成器](../../../packages/contracts/scripts/generate-notice-contract.mjs)、数据库约束、GraphQL 使用者及生成物要同批核对。新方案采用 Notification 业务名称，不恢复旧 action 字段或旧查询。
