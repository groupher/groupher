# Messaging 用户消息

> 状态：current

本页记录 #770 统一候选树 `4c20a11b9` 的实现。Messaging 维护原事实、消息展示和阅读确认，Accounts 与 GraphQL 提供本人入口。候选仍需同窗切换和运行联验。生产启用、真实外发和历史数据处置见[切换检查](../../migrations/messaging.md#770-候选切换检查)。

## 隔离邮件投递

[受控调度](../../../backend/api/lib/groupher_server/messaging/email_scheduler.ex)默认关闭。仅测试构建可以显式启用 `email_delivery.scheduler`，传入 `enabled: true`、`interval_ms`（1000～60000）和 `batch_size`（1～100）。[隔离供应商](../../../backend/api/lib/groupher_server/messaging/email_adapter.ex)要求本机收件进程、账号、凭据和持久账本。调度器每轮核对配置，按游标对账、恢复缺证及领取到期项目，关闭或更换配置后停止。账本只保留不透明请求证据，地址和固定模板仅在隔离收件进程内使用。

[MSG5.a 投递合同](roadmap/msg5-a-delivery-contract.md#隔离持久化)记录从规范 Notice 分配投递、领取、冻结到原键对账的测试入口。夹具只允许同步内存替身，现役消息消费与供应商接入仍待联验。

[邮箱验证与偏好](../../../backend/api/lib/groupher_server/messaging/delivery_route.ex)绑定当前账号地址和修订。隔离收件进程接收一次性令牌，15 分钟内确认后仍须显式启用。换址、关闭或重新启用使旧授权失效。缺凭据或未配置本机隔离供应商时拒绝签发和投递。

[邮件队列](../../../backend/api/lib/groupher_server/messaging/email_queue.ex)在原发生事务保留首次同意或拒绝，按收件人和原 Notice 合并邮件理由。站内展示有独立资格。隔离环境由 [EmailWorker](../../../backend/api/lib/groupher_server/messaging/email_worker.ex) 单次领取即时项目，重启后可用 `dispatch_page/2` 按投递 ID 分页补扫，核对直接消息或 Match 的原授权、当前资源权限和地址，使用固定私有模板。旧地址排期作废，暂时缺证可用 `recover_page/3` 重新核验。未知受理用 `reconcile_page/2` 按原账户和游标对账，缺证继续冻结。原尝试确认和账户回执摘要同事务提交。

[账号验证测试](../../../backend/api/test/groupher_server/messaging/email_preferences_test.exs)、[队列测试](../../../backend/api/test/groupher_server/messaging/email_queue_test.exs)和[原来源联验](../../../backend/api/test/groupher_server/messaging/email_source_joint_test.exs)覆盖一次性验证、评论及订阅合并、重放拒绝、无展示行及断连恢复。当前只在测试构建中启用隔离供应商，正式外发保持关闭。

## 当前路径

| 来源                      | 候选写入口及默认传输                                                                                                                                                                                                                      | 受控或历史边界                                                                                            |
| ------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| 关注和撤销                | [Fans.Effects](../../../backend/api/lib/groupher_server/accounts/fans/effects.ex)在原事务核实连续关系并写统一事实                                                                                                                         | 已启用的 EventHub 路由按同一原关系投递。只携带双方身份的旧任务明确失败，交停流核对。                      |
| 请求与社区首发            | [Notify](../../../backend/api/lib/groupher_server/messaging/notify.ex)按原创建、结果及首发事实进入统一存储                                                                                                                                | 读取资格由当前领域 Gate 决定。旧任务必须具备原请求、原范围及原收件人据以恢复。                            |
| Ticket 公开发生           | [Ticket 通知 Effects](../../../backend/api/lib/groupher_server/cms/tickets/effects/notifications.ex)同事务冻结原名单；范围关闭时由原 CMSOutboxTicket 交付冻结引用                                                                         | 受控范围走 EventHub。以持久原事件路由约束重放。无原名单的旧意图明确失败并隔离。                           |
| Post 评论、回复、直接提及 | [评论原事实](../../../backend/api/lib/groupher_server/cms/comments/notice_fact.ex)冻结原绑定、角色、提及实例和偏好代次，经受信来源和 [Comment Outbox](../../../backend/api/lib/groupher_server/cms/comments/notice_outbox.ex)进入统一存储 | 按原评论发生归并回复与提及，编辑按独立发生核对。受控装配以相同原证复验。                                  |
| Doc 评论提及              | 同一 Comment Outbox 按原稳定 Doc、逻辑绑定、评论和原提及证据交付；[Doc 读证](../../../backend/api/lib/groupher_server/cms/comments/doc_notice_access.ex)验证当前公开状态和原定位                                                          | 只覆盖真实 inline @。永久移除拒绝展示。未公开首次交付暂缓，生产未配置原等待期限时不放行恢复首次交付。     |
| Blog / Changelog 评论提及 | 创建、回复、编辑新增 inline @ 均用该线程的原事件和原 R，经同一 [Comment Outbox](../../../backend/api/lib/groupher_server/cms/comments/notice_outbox.ex)交付；创建与回复各用原评论 ID，编辑新增 @ 用原编辑 UUID                            | 只支持直接提及。原收件人偏好和当前 Gate 同时有效才可交付。Post 的直接角色和资源订阅规则不扩展到这些线程。 |
| 点赞和收藏                | [互动消费者](../../../backend/api/lib/groupher_server/cms/interactions/consumers/effects.ex)经 [InboxAccess](../../../backend/api/lib/groupher_server/cms/interactions/inbox_access.ex)核对原发生、演员、收件人和范围后写统一事实         | 表情没有通知资格。缺失社区上下文的普通收藏不能推成共享范围。                                              |

[站内直接通知偏好](../../../backend/api/lib/groupher_server/messaging/direct_preferences.ex)覆盖直接提及和评论回复。普通账号默认启用。新发生在收件人锁内冻结首个正代次和账号专属标识，旧缺证仍待核验。首次确认启用延续原区间，关闭终止原资格，重新开启只影响新发生。已确认历史按来源和当前权限复核。

Post 编辑把直接提及和话题命中归并到同一收件人、绑定及编辑操作。原 Match 继续指向选版事件，读取分别复核原提及和订阅依据，任一有效理由均可保留同一展示。私有成员凭据在原发生时冻结，撤销再加入不恢复原资格。站内扫描按私有边界复验。参见[编辑联合回归](../../../backend/api/test/groupher_server/cms/communities/subscribe/mixed_edit_inbox_test.exs)及[直接提及回归](../../../backend/api/test/groupher_server/cms/articles/default_article_mention_test.exs)。

Post 标签变更首次命中话题时，站内按收件人、原绑定及标签操作 UUID 合并多个条件。每个条件保留独立 Match 和偏好代次。列表、详情及标读核对原操作、标签修订和当前读取权限。撤销一个条件时其余有效理由仍可展示，撤下标签后重新添加也不能恢复旧的未读通知。参见[标签站内回归](../../../backend/api/test/groupher_server/messaging/tag_inbox_test.exs)。

[Doc 发布站内交接](../../../backend/api/lib/groupher_server/cms/doc_tree/publish/subscription_inbox.ex)按封存选版、原绑定和收件人合并提及与发布订阅。私有社区发布冻结当时的成员边界，扫描只匹配符合该边界的成员实例。列表、详情和标读同时复核原实例与当前 Doc 读取权限。撤权后重新加入须重新选择，旧发生不可恢复。参见[公开与私有发布回归](../../../backend/api/test/groupher_server/cms/doc_tree/release_effects_test.exs)。

本人通过 `directPreferences { enabled generation }` 读取设置，未显式保存时版本为 0。用 `updateDirectPreferences(enabled: false, generation: 0, commandId: "UUID") { enabled generation }` 提交，重试复用命令 ID，回执返回原操作结果。站内设置独立于邮件授权。参见[账号回归](../../../backend/api/test/groupher_server_web/query/accounts/mailbox_test.exs)及[评论回归](../../../backend/api/test/groupher_server/cms/comments/notice_delivery_test.exs)。

```text
原命令或受信任务 -> 原发生、原收件人、当前授权 -> 统一事实与展示
本人 GraphQL -> Accounts.Inbox -> ViewerInbox -> 授权版摘要、分页、详情与标读
```

### Blog、Changelog 和 Doc 的评论提及

[批量读证](../../../backend/api/lib/groupher_server/cms/comments/notice_access.ex)按原事件声明的线程核对原 R、评论与父文章、原逻辑范围和物理绑定，并复验本人及当前公开 Gate。其他社区或镜像的可见性不能替代原绑定。墓碑、未公开内容与已失权详情不披露目标。有权时使用实际评论锚点。Blog 和 Changelog 的原绑定隐藏状态也进入扫描证明；恢复使旧扫描失效，重读仍有效的原条目和已提交的已读进度。

Blog 与 Changelog 的平台和社区审核变化由 [NoticeFact](../../../backend/api/lib/groupher_server/cms/comments/notice_fact.ex)按原范围登记复核。邮件及其他外发仍未纳入本轮验收。原偏好或 R 被撤销时，不通过新设置或重新提及恢复旧事实。已确认历史在原关系、原范围与当前权限仍有效时恢复显示；普通权限恢复不触发未确认历史的首次交付。

[等待证据](../../../backend/api/lib/groupher_server/cms/comments/doc_notice_wait.ex)按原事件记录。Doc 的隔离样本可以明确给出截止时间；该值不用于 Blog 或 Changelog。生产缺少原期限的等待项继续悬置，禁止根据旧 Outbox 的年龄推断截止时间或补发。审核恢复、真实队列和生产范围仍须同窗联验。

### 本人查询与缓存

[Mailbox resolver](../../../backend/api/lib/groupher_server_web/resolvers/accounts/mailbox.ex)只取登录上下文，经 [Accounts.Inbox](../../../backend/api/lib/groupher_server/accounts/inbox.ex)进入 [ViewerInbox](../../../backend/api/lib/groupher_server/messaging/viewer_inbox.ex)。`me.mailbox` 提供摘要，`pagedMentions`、`pagedNotifications` 各用不透明续查，`mailboxDetail` 按展示 ID 重新核对本人及目标，标读沿用服务端签发的 `readRef` 或分类操作编号。摘要、列表、详情及标读使用统一存储。新路径不从旧摘要缓存、Notices 或 Mentions 读回。

[账户菜单指南](../../../frontend/core/ui/AccountUnit/README.md)说明测试挂载、重验与切号隔离。[混合入口回归](../../../backend/api/test/groupher_server_web/query/accounts/inbox_cutover_test.exs)覆盖跨人隔离、旧引用和部分标读重放。

## 统一读写与授权

[事实写入](../../../backend/api/lib/groupher_server/messaging/notification_store.ex)只接受上游已确认的身份和证据。批量认领事实，独立核算理由、展示与摘要。互动完整证据经 Attribution 裁决，先撤理由保留终局，同一回复同时提及只展示一条 Mention。换流保留 Single 和阅读结果。

### 互动通知

候选的 CMS 在有效 Upvote、Collect 的原事务中登记 `fact_ref`、原作者、演员、发生时间、目标和逻辑范围。带绑定的事件按 `BindingInstance.id` 固定原范围，无绑定的 Collect 才使用 `shared/0`。自操作没有收件人。现有互动通知消费处理原事件和撤销，先撤后到保留终局，同演员再次操作使用新事实。当前投影复用原分组、标读、扫描和未读摘要。

[互动授权](../../../backend/api/lib/groupher_server/cms/interactions/inbox_access.ex)按原事实核验当前演员、收件人、文章或评论 Gate 与逻辑范围。缺证拒绝整批，已证失权排除该成员。撤销和关闭范围在原事务中推进受影响收件人的授权修订。身份脱离清除来源、统一展示及旧历史通知中的个人引用，推进收件人授权修订，并在提交后失效被脱离账号的资料缓存。旧邮箱投影停止重算，迟到任务不能恢复已清除的身份。参见[联合回归](../../../backend/api/test/groupher_server/messaging/interaction_inbox_test.exs)。

受控队列的容量、接管与部署仍须随切换验收。外发保持关闭。

文章与评论表情只更新各自的互动事实和统计，无站内通知资格。旧表情通知任务仅确认终局，不补发、不复用点赞身份。切换前按 `consumer=notification`、`type=emotion` 和任务状态清点，核对待处理、已领取、失败及已交付记录。过期领取按原代次恢复后终止，历史已交付记录按来源审查，禁止按参与者批量撤销真实点赞。

普通收藏入口要求原社区上下文，缺失时由 Gate 返回 `scope_context_missing`。只有上游已证明无范围的原收藏事件才允许 `shared/0`，当前普通入口无该正向路径。

### 评论、回复和订阅

评论与回复统一按原评论 ID 认领发生。普通评论使用规范小写 Article UUID 作为分组目标，回复使用直接父评论的正整数 ID。内部目标引用按原字符串回读，回复用十进制。分组还须匹配收件人、逻辑范围和活动类型。[分组与标读回归](../../../backend/api/test/groupher_server/messaging/notification_store_test.exs)核对原目标、跨组隔离、重复确认及身份冲突。

[评论读授权](../../../backend/api/lib/groupher_server/cms/comments/notice_access.ex)按批核对原事件、逻辑绑定、当前可见范围、评论与父评论、收件人和提及凭据。列表、摘要和标读均复验；提及失效后，仅原回复或评论资格仍有效时允许回落。偏好关闭后重新开启不恢复原代次。缺少原证据时拒绝披露。

[多依据回归](../../../backend/api/test/groupher_server/messaging/notification_attribution_test.exs)使用上游核准的原事实调用 NotificationStore.reconcile。绑定首发和编辑沿用原文章 UUID、逻辑范围实例、发生 UUID 与业务时间。直接提及和每条订阅分别引用连续提及实例与 Match。提交完整证据时已确认的站内理由可独立回落。仅邮件资格不产生站内行。未决高优先级返回 unresolved，交由待查。原 Match 终止用 withdraw_subscription，事实整体撤回用 withdraw。已读退订只在当前授权明确有效时保留历史，拒绝或未知均不能恢复隐藏行。具体合同与边界见[MSG4.4a](../../migrations/evidence/messaging-msg4-4a.md)。

关注交接由调用方在原事务内按账户 ID 顺序锁定双方，核实 Accounts.Fans.Fact.capture 返回的 relation_ref、首次创建时间、当前关系或删除证据，再调用 `Messaging.record_follow_fact_in_transaction/2`。已知评论、首发或编辑发生但证据暂缺时，[待查](../../../backend/api/lib/groupher_server/messaging/notification_wait.ex)保留原范围和资格代次，恢复时在锁内复核，过期或代次中断转隔离。

[首发快照](../../../backend/api/lib/groupher_server/messaging/notification_snapshot.ex)使用 CMS 明确提供的原始业务发生与时间，冻结捕获名单和原作者。管理员首发与绑定首次公开 P1 分立。回读复核本人有效成员及原社区 Gate。[请求详情](../../../backend/api/lib/groupher_server/messaging/notification_request.ex)经 CMS 领域门面核验原资源、当前权限与请求身份。

共同作者及社区管理员请求的隔离来源由 [CMS.RequestFacts](../../../backend/api/lib/groupher_server/cms/request_facts.ex) 在原命令事务固定请求、修订、动作、原收件人和发生时刻。启用隔离装配时替代旧 Outbox，只登记来源，消费与当前授权仍需联合验证。共同作者使用共享范围，管理员按社区 ID 与稳定 ref 核验原资源。过期或被替代的创建事实保留原身份并返回终止状态。

[请求事件消费](../../../backend/api/lib/groupher_server/cms/request_delivery.ex)在隔离装配中使用原收件人工作项。收件人锁内核对原事件、动作、时间、原范围和当前请求权限，终局结果先收回旧创建。共同作者结果按文章当前权限校验，管理员结果缺少独立可见证明时只终止旧提醒。列表、摘要和标读均以同一原发生重新核验。

[共同作者请求批量复核](../../../backend/api/lib/groupher_server/cms/articles/co_authors/query.ex)核对原请求 UUID、原文章 UUID、当前请求修订和事件，拒绝过期的待处理请求；同一篇文章复用一次详情所用的文章权限和管理 Gate。

[共同作者请求终态](../../../backend/api/lib/groupher_server/cms/articles/co_authors/effects.ex)在原命令事务内推进原创建通知收件人的授权修订：邀请对应请求对象，申请对应文章所有者。文章锁之后按账号 ID 升序锁定收件人与其他参与者，再锁请求；更新请求后使旧扫描和标读引用失效，并在同一事务内登记结果通知。回滚时三者一并恢复。重新申请使用新 UUID，旧结果任务重放不会再次推进授权修订。未决请求在回读时按当前时间核对有效期；持久化过期终态时才推进修订。

成员权限实际更新、移除或退出时，在持有相同账号锁的事务中推进该文章有关联请求的成员修订。移除同时取消待处理请求时，原创建通知收件人与成员去重后批量失效。请求对象仍按当前文章权限独立判断，退出未必失去公开文章的请求资格；重新取得资格也不会恢复旧引用。

普通文章进入或退出回收站、迁移、解绑或有效修改单个绑定的隐藏状态时，批量推进原请求收件人的修订。写入遵循文章及绑定准入、待更新社区行、账号 ID 升序锁的顺序；命令回执重放不再次失效。一个绑定消失后，其他可读绑定仍可满足请求对象的公开读取分支。管理资格读侧沿用相同 Gate 策略，不在收件人锁内反向取文章锁。移除带 `review.read` 的非 Lord 成员时，仅查询该成员在该社区有生效审核限制的关联请求，命中后只推进该成员的收件箱修订。普通订阅退出不影响公开读取分支。

当前没有独立的社区私有开关；社区进入非公开 Lifecycle 状态会撤销依赖该绑定的读取。[收件箱核验器](../../../backend/api/lib/groupher_server/messaging/notification_access.ex)从本人原事实定位共同作者请求，再从权威请求定位文章。每批复用当前文章 Gate，并核对普通文章所有实际绑定的社区 Lifecycle 版本。仍有其他可读绑定时，新扫描可以继续显示；旧证明引用过变更的社区就必须重新签发。关注继续按原关系和账号修订核验，不依赖社区版本。

[扫描证明](../../../backend/api/lib/groupher_server/messaging/notification_authority.ex)随批次累积已核验的依赖，最多 128 个社区。续查与批量标读对照原扫描的证明；单条引用只携带该事实自己的证明。缺失证据、未知来源、超预算均拒绝推进。版本不一致会终止旧扫描；已提交部分标读以 `PARTIAL` 和原计数重放。尚未被扫描核验的成员由后续批次按当前授权评估。社区锁依 ID 排序，以 `FOR SHARE SKIP LOCKED` 核对；争用不等待，返回可重试的不可用，不生成撤权终态。社区写入不逐账号扇出。[迁移演练](../../migrations/evidence/messaging-inbox-community-versions.md)覆盖隔离 schema。

管理员首发的扫描证明还记录最多 500 个原逻辑绑定的隐藏或开放状态，包含当前隐藏的成员。绑定隐藏、恢复或可见请求到期后，首页重建失效的扫描，摘要重新核验当前资格。使用旧扫描签发的续查位置不会移入新扫描。收件箱游标 `first` 可省略以使用平台默认值，显式值必须为 1 至 100 的整数。

共同作者请求仍只支持现有 Gate 配置中的 Post、Blog、Changelog 和 Doc。Doc 工作区回收由 Docs 命令处理：按受影响文章批量推进请求收件人的修订，扫描排除 Trash 中的 Doc；恢复时再次推进修订。已发布 Doc 的公开页面仍由 Queue Release 撤下。Docs 永久清除移除所在站点的绑定并保留文章历史身份；普通文章永久删除在原 Gate 事务内先撤销引用，再按外键顺序清除该文章的共同作者事件、请求和成员。永久删除后，迟到事件不能再以已失效的请求来源投影；原收件箱事实在隔离扫描中被排除，混合批次里的关注仍按原关系核验。

`ca477d45d` 验证的普通全局权限 `community.application.review` 和社区凭据授权不参与这条用户请求准入。受审核限制的公开分支使用不同权限：社区管理员替换权限、授予和撤销路径修改 `review.read`，Passport 全局授予和撤销事务修改 `review.platform.read`。全局路径是内部事务接口，未新增 GraphQL 字段。文章审核限制施加、解除与这两种权限编辑共用[审核授权复核](../../../backend/api/lib/groupher_server/cms/articles/co_authors/review_access.ex)：锁定关联账号，在同一事务复核前后 Gate，只推进请求读资格实际改变的收件人修订。无关权限、无关账号和仍被其他权限覆盖的变化不推进修订。

`ViewerInbox` 的分页、摘要、单条与批量标读统一核对关注、共同作者请求、管理员创建请求和社区首发的原收件人及当前权限。各入口复用收件人修订及社区证明。缺证与未接入来源拒绝推进，已证失权的事实不显示。Root 能通过管理 Gate，但现有 Seed 临时 Root 在持有账号锁的事务内恢复原值；新增持久 Root 编辑入口时须联验。归档保留当前公开和共同作者管理资格。

### 社区管理员请求接入边界

[请求详情 Gate](../../../backend/api/lib/groupher_server/cms/communities/admins.ex)先匹配原社区，再分别检查创建人、请求对象或当前拥有 `admin.invite` 的管理人。当前管理分支允许 Lord 或 Root；普通管理员即使有 `review.read` 也不满足。创建人失去管理资格后仍可读自己的请求；仅靠管理资格读取的人在撤权后失去资格。这些角色只决定当前读取资格，不能让没有原通知事实的账号直接获得一条收件箱消息。

管理员请求的创建事实纳入收件箱授权。创建事务在请求行保存原收件人名单：邀请为请求对象，申请为**当时**的 Lords。取消、接受、拒绝与过期（含过期后重建）沿用社区优先、账号 ID 升序的锁序，在同一事务中批量推进原收件人的授权修订。Outbox 只负责交付；创建事件在收件人锁内核对请求 UUID、社区、创建修订、动作和名单。有效但已结束的创建事件重放不投递；没有持久证明的旧记录拒绝创建投递及上述状态转换。

收件箱在收件人锁内批量核对原请求 UUID、社区、创建修订、收件人名单、是否待处理且未到期、社区 Lifecycle 版本及当前身份。已在名单内的创建人和请求对象各自满足身份条件；其他收件人须通过 `admin.invite` 的当前 Lord/Root 判定。Seed 撤销和恢复 Lord 的事务在已有账号锁下同步更新授权修订。结果通知目前没有独立的收件人证明，继续拒绝作为候选。存在被拒绝的未读事实时，缺少完整覆盖的批量标读继续拒绝；已获授权的其他条目仍可单条标读。

成员移除在原事务中使该成员及被取消请求的原收件人修订失效。管理员通知详情只向原名单中仍获授权的收件人提供。直接管理 Root 资格和其他来源仍须验收后才能统一切换。

原作者首发去敏在收件人锁内撤回原事实、清除标题与作者快照，保留终局凭据。互动身份脱离只终止该用户的互动并移除其成员和扫描身份，其他组员和读界保留。两种操作都同步失效旧引用、重算受影响展示与摘要。账号整体注销和旧源信息清理仍需独立核对。

在统一收件箱中，[管理员首发投递](../../../backend/api/lib/groupher_server/messaging/notices/first_publication.ex)首次认领返回 `:captured`，同一业务发生重放返回 `:replayed`。缺少原发生、原时间、逻辑绑定实例或合法文章分类时拒绝认领。首发与绑定 P1 分立，管理员通知按原社区及原名单确认。读侧在收件人锁内核实原逻辑实例仍活动、文章和社区匹配、当前管理员资格、作者及 Gate。原物理行重新开启新实例不会恢复旧首发。可用[首发入口回归](../../../backend/api/test/groupher_server/messaging/first_publication_test.exs)验证冻结名单、读回、重放、空名单与整批失败。

[Post 首发授权](../../../backend/api/lib/groupher_server/cms/articles/post_inbox_access.ex)核对原 P1、直接提及 R 与订阅 Match，列表、摘要、标读和定位使用同一证明。公开范围、原收件人或有效理由无法证明时拒绝披露。独立管理员首发继续按社区首发凭据读取。

退订后的 Post 首发已读历史可沿用原 Match。当前公开范围与收件人 Gate 仍须通过，退订后的未读条目不会据此恢复。

[普通文章编辑提及](../../../backend/api/lib/groupher_server/cms/articles/edit_mention.ex)按原 R、收件人与逻辑绑定识别文章编辑来源，独立于评论编辑。只有原发生与当前权限均核准时提供原资源定位。原已证提及撤回后，旧阅读引用与详情立即失效。

[解答发生](../../../backend/api/lib/groupher_server/cms/comments/resource_solution.ex)沿用原 Activity、命令 Receipt 和逻辑绑定，使用独立的站内订阅理由。读取在收件人锁内核对原 Match 和社区版本及 Post 当前公开 Gate，直接渠道与站外投递不参与。退订后仅当前公开的已确认阅读历史仍可见，范围终结立即拒绝访问。

[顶层评论订阅](../../../backend/api/lib/groupher_server/cms/comments/resource_comment_proof.ex)按原 Match、原评论开放事件和连续逻辑绑定复核。通知流中的订阅单条在收件人锁内复验当前 Gate 和社区版本。直接提及仍按原提及证明读取，撤下提及后可按独立有效的订阅理由回落；退订后，原评论仍公开时保留同一已读历史。

平台审核限制生效时拒绝复用仍含该评论的列表快照及旧阅读引用。审核补查完成后，列表隐藏该订阅；解除限制后，仍有资格的收件人恢复原展示。缺少 Post 首发凭据时，删除已采纳评论仍可提交原删除与解答撤销事实，解答通知扫描不产生。

[Post 联合归因](../../../backend/api/lib/groupher_server/messaging/post_inbox.ex)只在测试构建、隔离发布开关及来源事务中使用。调用方先核验当前权限、原 P1、完整提及实例和 Match，传入同一收件人的全部依据。未知返回 `:direct_evidence_pending`，由原工作保留并有界退避。已证直接提及和订阅共用一行，终止提及后按有效订阅回落。[夹具回归](../../../backend/api/test/groupher_server/messaging/post_inbox_test.exs)使用实际消息写入和阅读确认，渠道、来源与授权由夹具提供。正式读取权限仍待验收。

[Post 直接提及任务](../../../backend/api/lib/groupher_server/cms/articles/post_direct_events.ex)在隔离发布与直接偏好开关同时启用时登记原提及、编辑撤销和绑定关闭。任务消费复核原发布与收件人，撤销单条提及时保留有效订阅，原范围终止时撤回整个发生。[联合测试](../../../backend/api/test/groupher_server/cms/articles/post_publication_joint_test.exs)覆盖真实工作认领、停流恢复和迟到重放。偏好变更主动重查与正式调度仍待接入。

[滞后续查](../../../backend/api/lib/groupher_server/messaging/notification_scan.ex)由服务端分批验证当前权限。调用 NotificationScan.page 传入本人、分类、授权修订、页大小和单批预算，首次游标为 nil。扫描未完成时仅给续查游标。完成后按最后可见活动与展示 ID 排序，游标只含固定数量的定位字段。扫描冻结首次成员上界，新增留待刷新。授权回调在锁内返回当前修订及可见事实集合，缺证拒绝推进。

新扫描若使同一收件人和分类的失效工作超过两项，服务端先回滚本次开扫，再单独提交一批回收。每次只处理一项失效或过期工作，最多删除本次扫描预算内的归约子项。预算耗尽时保留进度并返回背压，下一次首次请求继续回收。释放工作后最多重试一次，重新核对权限和成员水位。有效工作仍可续查，失效标读保留已提交计数及重放凭据。

[阅读确认](../../../backend/api/lib/groupher_server/messaging/notification_read.ex)先核对本人和原成员，再按所见上界推进。大组复用完整覆盖证明，受限小样本按实际事实核对。checked_summary 要求两类使用同一授权修订，返回前再次核对。等价重放保留进行中的标读，实际依据或展示变化使旧工作失效。全分类确认以操作编号防重，每批最多 500 个展示。收到 `pending` 时以相同操作编号续作，完整完成时返回累计确认数。已提交的操作遇到过期、确认撤权或原扫描失效时，返回 `%{state: :partial, affected_count: count}`，只报告原操作已经提交的展示数。相同收件人、分类与操作号的重放返回原终态，不查询消息，也不启动新工作。暂时无法确定授权时返回不可用，仍可在原扫描有效期内重试。正式接管仍需联验真实授权修订、缓存、GraphQL、生成客户端和在途任务。

[扫描回归](../../../backend/api/test/groupher_server/messaging/notification_scan_test.exs)和[独立连接回归](../../../backend/api/test/groupher_server/messaging/notification_race_test.exs)覆盖失效、迟到和标读。[MSG3 实测记录](../../migrations/evidence/messaging-msg3.md)说明复验方式、规模和限制。早期对照见[MSG1.3～1.5](../../migrations/evidence/messaging-msg1-3-5.md)。

统一收件箱候选通过 GraphQL 的 `markRead` 和 `markReadAll` 返回 `state` 与 `affectedCount`。仅 `PENDING` 以原操作编号续作；`PARTIAL` 为不可续作的终态，计数只包含已提交的展示；`COMPLETE` 表示原操作完整完成。前端收到 `PARTIAL` 后清除当前账号的收件箱缓存并由活跃查询重新取数，避免在请求失败时沿用已撤权的展示或续查引用。[GraphQL 回归](../../../backend/api/test/groupher_server_web/query/accounts/inbox_cutover_test.exs)覆盖同编号重放及跨账号隔离。

## 历史表与退出条件

[前序 Notices 迁移](../../migrations/messaging-notices-refactor.md)记录历史表、旧 DTO 和防重凭据。本候选的统一入口使用事实、成员、展示和阅读收据。仓库保留的旧 Schema、helper 或待对账任务不能证明仍有有效业务读写者。上线前应逐一验证实际任务与调用方，尤其是历史回放和其他模块尚未覆盖的来源。旧表回收由独立的停流、对账和回退签核决定。

[旧通知合同](../../../packages/contracts/notice.contract.json)只用于核对仍需解释的历史类型。当前站内读合同以 [GraphQL Mailbox schema](../../../backend/api/lib/groupher_server_web/schema/account/spec.ex)及生成客户端为准。
