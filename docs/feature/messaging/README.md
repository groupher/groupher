# Messaging 用户消息

> 状态：current

本页记录当前代码入口。目标由 Messaging 统一维护展示、未读摘要及投递安排，Accounts 提供用户入口。现役入口仍使用原存储，隔离实现按[Notification 与 Mentions](roadmap/messages.md)、[Accounts.Inbox 与 DeliveryMan](roadmap/inbox-and-delivery.md)、[实施与切换](../../migrations/messaging.md)验收。

## 隔离邮件投递

[MSG5.a 投递合同](roadmap/msg5-a-delivery-contract.md#隔离持久化)记录从规范 Notice 分配投递、领取、冻结到原键对账的测试入口。夹具只允许同步内存替身，现役消息消费与供应商接入仍待联验。

[受控地址与资格复核](roadmap/msg5-a-delivery-contract.md#受控地址与资格复核)覆盖独立库中的地址变更、原始邮件资格及调用前复核。仅用测试夹具登记邮箱证明。

## 当前路径

隔离验证的 `Messaging.DirectPreferences` 根据原 Post 首发和直接提及凭据核对站内渠道。只有发生时与当前属于同一启用代次、设置操作一致且原提及未终止，才返回可用的渠道证据。缺证待查，停用、代次中断和提及撤销终止该依据。资源权限仍由 CMS 复核。

隔离装配启用 `:direct_preferences` 后，受信本人通过 `Messaging.update_direct_preferences/3` 提交命令和预期代次。初次设置预期为 0，重放返回原回执。Post 首发事务按收件人升序锁定用户并冻结原提及的渠道证据。同一收件人多次被提及按原实例与范围区分。

调用方先通过 `CMS.publication_mention_receipts/1` 批量查询原实例和撤销、撤回时间，再在授权事务内调用 `Messaging.direct_mention_evidence_in_transaction/1`，每批最多 500 项。结果按发生、范围、实例和收件人定位。缺证沿用有界退避，关闭再开不补发。旧用户初始设置来源和消费接线仍待确认，现役通知沿用原路径。

独立评论联验同时启用 `:post_comment_joint` 和 `:direct_preferences`。`CMS.Comments.NoticeFact.registry!/0` 单独装配评论与回复工作。真实创建命令保存原绑定，首次公开时冻结直接角色、原提及实例及当时的站内偏好。普通评论取文章作者，回复取直属父评论作者。同一收件人的回复和 @ 共享一次发生，新增编辑提及另用 UUID。撤下 @ 后保留有效的直接角色及原已读结果。删除、审核变更和关闭渠道按原来源复核。消费重新核验原范围、当前权限和设置代次。缺证交由有界重试，关闭再开不补发。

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

## 隔离读写与授权

[事实写入](../../../backend/api/lib/groupher_server/messaging/notification_store.ex)只接受上游已确认的身份和证据。批量认领事实，独立核算理由、展示与摘要。互动完整证据经 Attribution 裁决，先撤理由保留终局，同一回复同时提及只展示一条 Mention。换流保留 Single 和阅读结果。

[多依据回归](../../../backend/api/test/groupher_server/messaging/notification_attribution_test.exs)使用上游核准的原事实调用 NotificationStore.reconcile。绑定首发和编辑沿用原文章 UUID、逻辑范围实例、发生 UUID 与业务时间。直接提及和每条订阅分别引用连续提及实例与 Match。提交完整证据时已确认的站内理由可独立回落。仅邮件资格不产生站内行。未决高优先级返回 unresolved，交由待查。原 Match 终止用 withdraw_subscription，事实整体撤回用 withdraw。已读退订只在当前授权明确有效时保留历史，拒绝或未知均不能恢复隐藏行。具体合同与边界见[MSG4.4a](../../migrations/evidence/messaging-msg4-4a.md)。

关注交接由调用方在原事务内按账户 ID 顺序锁定双方，核实 Accounts.Fans.Fact.capture 返回的 relation_ref、首次创建时间、当前关系或删除证据，再调用 `Messaging.record_follow_fact_in_transaction/2`。已知评论、首发或编辑发生但证据暂缺时，[待查](../../../backend/api/lib/groupher_server/messaging/notification_wait.ex)保留原范围和资格代次，恢复时在锁内复核，过期或代次中断转隔离。

[首发快照](../../../backend/api/lib/groupher_server/messaging/notification_snapshot.ex)使用 CMS 明确提供的原始业务发生与时间，冻结捕获名单和原作者。管理员首发与绑定首次公开 P1 分立。回读复核本人有效成员及原社区 Gate。[请求详情](../../../backend/api/lib/groupher_server/messaging/notification_request.ex)经 CMS 领域门面核验原资源、当前权限与请求身份。

共同作者及社区管理员请求的隔离来源由 [CMS.RequestFacts](../../../backend/api/lib/groupher_server/cms/request_facts.ex) 在原命令事务固定请求、修订、动作、原收件人和发生时刻。启用隔离装配时替代旧 Outbox，只登记来源，消费与当前授权仍需联合验证。共同作者使用共享范围，管理员按社区 ID 与稳定 ref 核验原资源。过期或被替代的创建事实保留原身份并返回终止状态。

[Post 联合归因](../../../backend/api/lib/groupher_server/messaging/post_inbox.ex)只在测试构建、隔离发布开关及来源事务中使用。调用方先核验当前权限、原 P1、完整提及实例和 Match，传入同一收件人的全部依据。未知返回 `:direct_evidence_pending`，由原工作保留并有界退避。已证直接提及和订阅共用一行，终止提及后按有效订阅回落。[夹具回归](../../../backend/api/test/groupher_server/messaging/post_inbox_test.exs)使用实际消息写入和阅读确认，渠道、来源与授权由夹具提供。正式读取权限仍待验收。

[Post 直接提及任务](../../../backend/api/lib/groupher_server/cms/articles/post_direct_events.ex)在隔离发布与直接偏好开关同时启用时登记原提及、编辑撤销和绑定关闭。任务消费复核原发布与收件人，撤销单条提及时保留有效订阅，原范围终止时撤回整个发生。[联合测试](../../../backend/api/test/groupher_server/cms/articles/post_publication_joint_test.exs)覆盖真实工作认领、停流恢复和迟到重放。偏好变更主动重查与正式调度仍待接入。

[滞后续查](../../../backend/api/lib/groupher_server/messaging/notification_scan.ex)由服务端分批验证当前权限。调用 NotificationScan.page 传入本人、分类、授权修订、页大小和单批预算，首次游标为 nil。扫描未完成时仅给续查游标。完成后按最后可见活动与展示 ID 排序，游标只含固定数量的定位字段。扫描冻结首次成员上界，新增留待刷新。授权回调在锁内返回当前修订及可见事实集合，缺证拒绝推进。

[阅读确认](../../../backend/api/lib/groupher_server/messaging/notification_read.ex)先核对本人和原成员，再按所见上界推进。大组复用完整覆盖证明，受限小样本按实际事实核对。checked_summary 要求两类使用同一授权修订，返回前再次核对。等价重放保留进行中的标读，实际依据或展示变化使旧工作失效。全分类确认以操作编号防重，每批最多 500 个展示。收到 `pending` 时以相同操作编号续作，完整完成时返回累计确认数。已提交的操作遇到过期、确认撤权或原扫描失效时，返回 `%{state: :partial, affected_count: count}`，只报告原操作已经提交的展示数。相同收件人、分类与操作号的重放返回原终态，不查询消息，也不启动新工作。暂时无法确定授权时返回不可用，仍可在原扫描有效期内重试。正式接管仍需联验真实授权修订、缓存、GraphQL、生成客户端和在途任务。

[扫描回归](../../../backend/api/test/groupher_server/messaging/notification_scan_test.exs)和[独立连接回归](../../../backend/api/test/groupher_server/messaging/notification_race_test.exs)覆盖失效、迟到和标读。[MSG3 实测记录](../../migrations/evidence/messaging-msg3.md)说明复验方式、规模和限制。早期对照见[MSG1.3～1.5](../../migrations/evidence/messaging-msg1-3-5.md)。

## 名称和数据现状

[前序 Notices 计划](../../migrations/messaging-notices-refactor.md)记录 M1/M2 已有本地实现、尚未发布。其[迁移](../../../backend/api/priv/repo/migrations/20261118017000_cutover_messaging_notices.exs)将 notifications 重命名为 notices、action 改为 type，投递凭据改为 notice_dedup。代码中仍有 [Notifications.Query](../../../backend/api/lib/groupher_server/messaging/notifications/query.ex) 和 [Messaging.page_notifications](../../../backend/api/lib/groupher_server/messaging.ex) 的旧读路径。**两个 Schema 名称不代表同一数据库中同时存在两份可合并的通知数据。** 实际库版本、外部调用和发布情况须在 MSG0 核实。

当前通知合同来源是 [notice.contract.json](../../../packages/contracts/notice.contract.json)。[生成器](../../../packages/contracts/scripts/generate-notice-contract.mjs)、数据库约束、GraphQL 使用者及生成物要同批核对。新方案采用 Notification 业务名称，不恢复旧 action 字段或旧查询。
