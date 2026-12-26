# MSG0 入口盘点与 MSG1.1 身份候选

基线 d311019a4cc26537ec348b51d229ea8effe0367d（#668）。本页供 MG0 与 Subs S1.2 审查。当前实现见[模块入口](../README.md)，目标见[展示裁决](messages.md#首次展示和迟到依据)与[恢复等待项](inbox-and-delivery.md#恢复等待项)。身份待共同核准，MSG1.2 尚未开始。

## 现役写入与在途工作

下表路径相对 backend/api/lib/groupher_server。生产者负责选择业务对象和收件人。目标入口统一按发生提交 notify 或按实例提交 revoke。当前状态依据源码与隔离库核对，部署中的积压和外部调用待切换前核实。

| 来源与实际执行节点                                                                                                                                                  | 收件人、范围与触发                                                                                                                    | 在途、撤销及切换时核对                                                                                                                                                                                                                                                                                    |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Accounts.Fans.Commands.Follow / Unfollow → accounts/fans/effects.ex → jobs/account_event.ex → accounts/events/notify.ex                                             | 被关注者，账户范围。follow 与 undo_follow 分别调用 send_notice 和 revoke_notice                                                       | default 队列 3 次，参数为双方 ID 和动作。没有关系实例，旧任务可能误撤新关注。核对旧任务全部终结及当前关系，目标按关注实例撤销                                                                                                                                                                             |
| accounts/profiles/effects.ex → messaging/notify.ex                                                                                                                  | welcome_new_register、notify_admin_new_register 返回 pass                                                                             | 无落库分支。核查外部调用与独立欢迎渠道，禁止把确认当送达                                                                                                                                                                                                                                                  |
| [首发快照](../../../../backend/api/lib/groupher_server/cms/articles/effects/outbox.ex) → CMSOutboxArticle → articles/effects/publish.ex → FirstPublication          | article.first_published_notification 按文章与社区捕获管理员名单、作者、标题、摘要。名单可含作者                                       | cms_outbox 8 次。事件与收件人防重，删行后重放仍保留凭据。切换核对快照完整、同一发布仅一次，禁止按当前管理员补发                                                                                                                                                                                           |
| communities/admins/requests/commands、commands/remove、requests/expiration → CMSOutboxAdminRequest → RequestDelivery                                                | community.admin_request。邀请给对象，申请给 lord。申请决定给申请人，邀请结果给 lord 及符合条件的系统创建者，排除操作者                | cms_outbox 8 次。取消、成员移除和系统过期各按命令名单，ExpireCommunityAdminRequests 在 community_application 最多 3 次。保留决策授权和系统无真人 actor 的例外                                                                                                                                             |
| articles/co_authors/commands → CMSOutboxArticleCoAuthor → RequestDelivery                                                                                           | article.co_author_request。邀请给对象，申请给 owner，决定反向通知，过期给对象和 owner                                                 | cms_outbox 8 次。取消、移除、过期独立核对。两类请求按类型、请求 ID、修订、事件、收件人防重，详情须重新授权                                                                                                                                                                                                |
| comments/commands/create.ex、comments/mentions.ex 与文章正文捕获 → artiment_mentions/capture.ex → CMSMentionNotifier → artiment_mentions/effects/notifications.ex   | mention.notify 按来源、选版和社区交集核验目标用户，排除作者。Ticket 来源排除。Post 顶层评论经 comment.post_created 的投影检查点再派生 | cms_outbox 8 次。核对父事件、子事件及 consumed_user_ids。过期选版可跳过，删除边未见对应个人行撤销。目标按 R 撤销，保留连续实例和原公开证据                                                                                                                                                                |
| tickets/persist.ex → tickets/effects/notifications.ex → CMSOutboxTicket                                                                                             | ticket.notification 处理工作状态、公开、更新。按社区查参与者，合并作者与评论者，排除发送者                                            | cms_outbox 8 次。逐人以来源和收件人去重，允许部分成功后续传。核对每个来源的完成名单和失权情况                                                                                                                                                                                                             |
| [Interaction Dispatcher](../../../../backend/api/lib/groupher_server/cms/outbox/interaction_dispatcher.ex) → InteractionConsume → interactions/consumers/effects.ex | notification 角色处理文章和评论点赞新增，按目标、作者、Binding、社区归并。收藏按当前事实核验原作者                                    | interaction_dispatch 派发，Jobs.Workflow 将 notification 投到 interaction_effects。两个 Oban worker 各最多 8 次，InteractionQueue 待办另计 8 次失败后置 failed。点赞撤销无 notification 角色，收藏移除可走 revoke_notice_in_transaction。核对未派发事件、待办、领取代次及逐事件凭据，禁止用当前点赞数补发 |
| accounts/interaction_identity.ex → detach_interaction_actor                                                                                                         | 账号退出互动身份，按 notice_actors 清理对应参与者并重算收件人摘要                                                                     | 事务内锁定，提交后失效缓存。核对残余成员和摘要，清理不完整时回滚                                                                                                                                                                                                                                          |
| cms/events/notify.ex 与 cms/events.ex                                                                                                                               | 注册 comment、reply、upvote、collect 和撤销处理，分别面向文章作者、被回复者或目标作者                                                 | 当前检索只见注册和处理分支。评论现役 Jobs.Comments 仅接受 subscribe_community。查清外部 emit 及旧载荷前保留待核项，禁止据 handler 推断已送达                                                                                                                                                              |

[Outbox 注册表](../../../../backend/api/lib/groupher_server/cms/outbox/worker_registry.ex)按事件和 worker 配对。切换前按生产者冻结写入并记录最高水位，对账未投递、运行、重试、失败隔离、手动恢复与子任务。核验旧 worker 停用、旧入口调用为零、目标任务可重放和摘要一致后才退出。重试次数只描述执行策略。各来源最大恢复期限、防重保留期和超期处置待主责确认，缺证的旧任务隔离核对。

## 读写和存储证据

- GraphQL account_queries 的 pagedMentions、pagedNotifications 经 Accounts.Mailbox resolver → Messaging.page_messages → Inbox → Mentions.Query / Notices.Query。默认未读。User.mailbox 取当前登录者，读嵌入摘要。markRead、markReadAll 经 Inbox.Persist 按本人和分类更新。Accounts.Mailbox.Workflow.sync_one / sync_many 是显式重建入口。独立写命令和批量事务各自负责同步、提交后失效。
- 隔离库当前有 messaging.mentions、notices、notice_actors、notice_dedup 四表。mentions_delivery_identity_index 按现行投递身份防重。notices_unread_group_uniq_idx、notices_request_dedup_index、notice_actors_notice_id_user_id_index、notice_dedup_key_index 分别约束聚合、请求、参与者、投递键。旧 notifications 索引名仍在，旧 page_notifications 读路径需退出。评论 schema_generation 也引用表名，切换时复核指纹。
- [合同源](../../../../packages/contracts/notice.contract.json)由 generate-notice-contract.mjs 生成 packages/contracts/src/notice.generated.ts 和 messaging/notice_contract.generated.ex。核对 Notice schema、数据库约束、GraphQL、生成物和前端消费。前端源码按现有操作名检索未见邮箱调用，外部客户端待核。support/factory 提供测试写入。旧接口、直接写入、维护任务须在切换时逐项重新核查。

## MSG0.3 合成基线

本地独立 secondary，Dev Hub 分配 groupher_groupher_c2d2922e_c2d2922e27f30a33_test，空库 909 条迁移，PostgreSQL 127.0.0.1:5432，OTP 29、Elixir 1.20.5，测试池默认 20，Oban 测试模式。无预热，单轮各一次，最小样本 1。以下只记录功能基线，样本不足以比较尾延迟或设预算。

使用 MIX_ENV=test mix run，Sandbox.checkout 中由 Support.Factory 创建 Post 和两名用户。按 Repo query telemetry 统计调用进程 SQL，排除 begin、commit、rollback，含保存点。计时为单次调用墙钟与 query_time 合计，单位微秒。通知为一条带投递键的点赞，列表第 1 页 20 条，返回 1 条。

| 入口                  | SQL 次数 |  墙钟 |  查询 |
| --------------------- | -------: | ----: | ----: |
| send_notice           |        9 | 33166 | 16194 |
| page_messages         |        2 | 38380 |  2934 |
| Mailbox.update_status |        4 |  8101 |  2962 |
| mark_messages_read    |        1 |  2801 |   693 |
| 同键重放              |        1 |   591 |   177 |
| 显式重建              |        4 |  2644 |  1842 |

标读后事实未读 0、User.mailbox 仍为 1。重放未新增未读，显式重建归零。两条独立连接同时提交同一 follow 投递键，分别 2、16 次 SQL，墙钟 45384、47105 微秒，最终一行、摘要与事实均为 1。并发采样按进程挂载两个监听器，查询时间可能重复累计，故只记录墙钟和原始次数。该样本验证同键冲突，现役关注任务未带此键。MSG3 需复验标读与摘要同事务、缓存和并发恢复。

## MSG1.1 候选与待核证据

交叉审查约定

- 收件人、范围、发生任一未知时暂缓，缺失或无效时拒绝。CMS 消费 FrontDesk 的有序 written_references，确认引用种类及稳定目标。基线 Parser 将普通站内用户路径 /u/bob 保留为链接，结构化用户节点带 inline_mention。Messaging 只核验 CMS 提供的 reference_type，禁止重解正文。Ticket 正文和 Ticket 引用排除。独立评论须有父级允许评论、原绑定及评论访问复核的 parent_access 证据，未知暂缓。
- role 独立表示发生时角色，authorized 表示资格。若 Reply 存在性未知，即使自身渠道关闭，可能受影响的 Comment 仍按渠道待查。inbox_pending 只阻塞受影响的展示，email_pending 记录待核资格。已证 Mention 或独立邮件资格可先裁决。email 仅表示候选资格，实际发送须重新授权，已受理后不再发送。

[纯裁决](../../../../backend/api/lib/groupher_server/messaging/attribution.ex) 与[独立集合对照](../../../../backend/api/test/groupher_server/messaging/attribution_test.exs)只处理同次发生的直接提醒和订阅。输入为单个 Notice 的权威完整快照，缺失角色用 unknown 显式占位。调用方先合并来源、保留终局撤销凭据，再提交裁决。失败不能作为空集合。输出 pending 时由后续事务登记可靠待查，禁止先写临时行。

- Notice 候选为 {recipient, scope, occurrence}。明确无范围用 none，明确共享用 shared，绑定用原 Binding，未证暂缓。Reason 为 Notice 加 {type, instance}。提及用连续 R，互动用角色实例，订阅用授权关系与条件及 Match 实例。P1 由首次合法公开提供，编辑新触发另取发生。父级扫描 ID、版本、位置和访问路径均不参与去重。
- 直接角色按发生时证据排除同人 Comment，优先 Reply。角色未知时暂缓，确认缺席后才能按 Comment 认领。双角色确认后保留 Reply 撤销证明，先排除 Comment 再核验撤销，避免已排除角色产生站内或邮件资格。每条依据独立核验站内及邮件的发生时和当前启用代次，关闭、重开不补。已确认站内历史保留，业务撤回移除贡献。权限隐藏禁止展示与外发。原 Single 回落保留阅读，首次直接互动可入组。纯函数只计算单行摘要差量，组内成员与摘要由 MSG2 协调。邮件资格按 Notice 合并，已受理禁止再发。
- MG0 需提供有序候选、选版与事务回滚证据。逐类确认文章、Doc、评论、Ticket、User 和规范 URL 的授权、删除与多位置规则。V1 两处、V2 移位、V3 审核首次公开给出 R1、P1、原范围和当前定位。重加 R2、迟到撤销、隐藏恢复、解绑、超期分别给出实例与终局证明。角色可证缺席和未知分开。实际解析与事务由 F1.3、MG1 联验。
- 仅有未知订阅且站内代次有效时暂缓。未确认的 Mention 已证明站内关闭或代次中断时，合法 Reply 可直接入组。若互动依据撤回只余订阅，候选裁决移除原组贡献并独立展示 Single，组内阅读及关闭状态由 MSG2/3 联验。整体撤回置 withdrawn，Messaging 负责在同一事务持久化终局凭据并在每次重算时加载，CMS 提供权威撤回证明。迟到创建不能清除该标记。
- Subs S1.2 先以 Post 同 Binding 首次公开复用 P1。逐来源给出父扫描和 PA、PB 的独立发生、旧新影响键、输入变化和原锚点复核。提供关系、条件、渠道、私有授权实例及连续生效边界。用同秒反序提交、暂停再订、恢复、回滚和中断证明不能借新资格补旧事实。资源逐变化、话题按目标首次有效命中。Match 与二次交接留给 S2 和 MSG4.4a 联验。
- 本批反例覆盖 120 种到达顺序和重放、双角色回落、仅邮件、关开、退订、失权、R1/R2、独立 PA/PB、空范围和共享 Doc 的 2/2/3 项。位置、授权和触发均为合成证据。真实事务、待查持久化、并发唯一约束、组内阅读、供应商受理和生产在途清点仍待后续验收。
