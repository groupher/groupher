# Subs 主动订阅

> 状态：planned

[产品与领域设计](roadmap/design.md) · [匹配、通知与可靠性](roadmap/matching.md) · [分阶段实施计划](../../migrations/subs.md) · [EventHub 设计](../../architecture/roadmap/event-hub.md)

用户在一个社区内选择关心的动态、资源或话题。`GroupherServer.Subs` 负责用户主动建立的关系、选项、匹配和渠道选择，Messaging 负责实际提醒安排。首次 Match 通过 EventHub 登记交接；候选扫描和站内交付由受控启动快照装配。默认关闭，生产验收和[恢复暂停项](roadmap/matching.md#新候选与旧资格恢复)仍需按来源核验。

## 受控入口与独立邮件选择

社区和 Post 本人命令由 EventHub 的 post_subscriptions 写权控制。社区原关系仍需单独处置。帖子详情按当前社区绑定提供新评论、解答变化和新引用，GraphQL 先经 FrontDesk 解析路径，再由 CMS 核验读权限和连续绑定。变更携带原 scopeRef、关系 ID 与修订，重放核对当前权限。

邮件默认关闭。本人在现有关系上执行 ENABLE_EMAIL 或 DISABLE_EMAIL，独立维护渠道起点和代次。撤回后重新开启只覆盖新发生。原 Match 需通过 [邮件资格复核](../../../backend/api/lib/groupher_server/subs/email_authorization.ex)，投递还需账户验证、原账户代次和当前资源授权。部署默认关闭，邮件投递须另行核验各来源。

## 私有成员实例

社区所有者在受控写权启用时，通过 updatePrivateMembership 对空社区启用私有范围。首次边界为 1。授予或撤销都要提交当前边界，撤销须指定原成员实例。重放返回原回执和当前边界。再次加入会建立新实例，旧发生不能复用新授权。成员关系由 [CMS 成员权威](../../../backend/api/lib/groupher_server/cms/communities/private_members.ex) 管理。社区、文章、评论的公开读取路径核对当前成员和社区所有者。私有 Post 首发按发生时的成员边界冻结候选，并在消费、读回和撤销时核对原实例。见[真实发布与退出重入回归](../../../backend/api/test/groupher_server/cms/communities/subscribe/private_publication_joint_test.exs)。私有 Post 顶层评论和解答按各自发生事务冻结成员边界。私有 Doc 使用封存发布的成员边界。撤权关闭本人选择，重新加入后须重新选择。私有 Post 同社区引用须核验两端绑定，顶层评论提及和直接角色按原成员实例合并。私有 Ticket 订阅按原活动冻结成员边界，投递和读回核对原成员实例及当前绑定。角色通知只取公开来源。

## 当前可用路径

```text
GraphQL --> CMS.Communities.Subscriptions.Commands
             +-- Gate / Receipt
             +-- Persist --> CommunitySubscriber
             +-- Communities.Count
             '-- Accounts profile
```

- [订阅命令](../../../backend/api/lib/groupher_server/cms/communities/subscriptions/commands/subscribe.ex)和[取消命令](../../../backend/api/lib/groupher_server/cms/communities/subscriptions/commands/unsubscribe.ex)通过事务管线处理社区关系。[Persist](../../../backend/api/lib/groupher_server/cms/communities/subscriptions/persist.ex)只负责关系读写。当前计数和资料更新与命令耦合。
- [订阅测试](../../../backend/api/test/groupher_server/cms/communities/subscribe/subscribe_test.exs)覆盖 Setup、订阅状态、人数、成员 ID 和订阅者分页。迁移还须覆盖真实 GraphQL 命令、Receipt 重放及现有[社区列表查询](../../../frontend/core/schemas/pages/community.ts)。
- 会话、评论和互动均不创建订阅。Home 的默认推荐独立查询公开社区，主动订阅可撤销。现有关系不能证明用户选择过某类提醒或邮件。见 [S1.1 切换记录](../../migrations/subs-s1-1.md)。

## S2.1 隔离命令

[Subs 门面](../../../backend/api/lib/groupher_server/subs.ex)和[本人命令](../../../backend/api/lib/groupher_server/subs/commands/update_community.ex)通过受控启动快照或独立测试环境显式开启 `subs_community_commands`。既有关系须按原授权处置。详见[迁移排演](../../migrations/evidence/subs-rule-domains.md)及[原生用例](../../../backend/api/test/groupher_server/cms/communities/subscribe/subs_community_commands_test.exs)。

提交本人社区选择时，受信用户从调用方传入。请求只含 `action`、`subscription_id`、`revision`。首次选择用 `select` 和两个零值，暂停、恢复或取消使用本人原关系及当前修订。命令凭据保留原身份、修订和边界，重放重新核验当前读权限。暂停保留条件和人数，恢复切换区间，取消再订使用新关系与新条件。

社区创建命令在隔离模式下建立规则域。模块更新在相同事务中变更域状态。模块关闭停止资格，重开增加域代次与起点，保留本人暂停和条件。来源事务按稳定社区 ref 共享锁定完整域集合，选择变化排他锁定。生效边界仅证明规则区间，原授权、绑定和发生仍由来源核验。

## S2.2 隔离持久化

[Match 入口](../../../backend/api/lib/groupher_server/subs/persist/matches.ex)在调用方已有的事务中接收可信公开 Post 原发生。调用方须先由 CMS 核验原 P1、连续绑定实例、原选版以及匿名和收件人的当前读权限，并传播错误使事务回滚。Subs 共享锁定原规则域，复核本人条件、独立代次和生效边界后，按 `(condition_id, scope_ref, occurrence_ref)` 插入。重试返回首次 Match；原目标、选版、操作等身份冲突时拒绝。事件只带 Match 与最小事实引用，继承原操作及业务时间，与 Match 同事务提交。

[11500 排演和验收](../../migrations/evidence/subs-matches.md)使用夹具表示 P1；[CMS 联合验收](../../migrations/evidence/cms-post-publication-joint.md)从真实发布命令取得 P1 和原来源，每页重新核验原范围，原子提交 Match、续页和 WorkItem 完成。事件监听由受控启动快照或显式测试装配。[站内交付验收](../../migrations/evidence/subs-matches.md#08-联验与后续接口)从真实 Match 复核原资格，再以同一 P1 投影单独订阅，并按原范围授权读回。直接提及与订阅按原发生合并，分别核定授权、渠道和撤销依据。

## 接入顺序

先完成主动关系与社区选项，再接具体资源、话题匹配和渠道。资源订阅不依赖全文检索。话题以重构后的 Search 为设计前提，调用前需落实匹配和版本就绪合同。EventHub 的执行框架、数据库恢复与切换规则见[执行合同](../../architecture/roadmap/event-hub-execution.md)，不在 Subs 内另建队列。

## S2.3 隔离社区选择与本人管理

[社区选择框](../../../frontend/core/unit/CommunitySubscription/index.tsx)接入社区默认、侧栏和封面布局。公开社区详情只提供环境能力位 `subscriptionChoicesEnabled`。默认关闭，未登录或能力关闭时不请求个人选择。通过 [GraphQL 操作](../../../frontend/core/schemas/pages/community.ts) 和 [私有查询键](../../../frontend/core/query/communitySubscription.ts)。按账号与社区隔离选择、重试身份和列表。切换账号时卸载原对话框，退出登录清除个人缓存。确认操作后重新读取当前选择和人数。

`communitySubscriptionChoice` 核验本人及可读社区，缺少可用域时返回空。只开放公开 Post 首发站内通知。模块关闭后保留已有选项，可暂停或取消，禁止首次选择和恢复。`updateCommunitySubscription` 只接受社区、命令 ID、动作、关系 ID 和预期修订。重放读回原回执和当前选择。`pagedOwnCommunitySubscriptions` 仅返回本人仍有权访问的关系，`pagedCommunitySubscribers` 仅返回社区成员。暂停保留关系和人数，取消解除关系。隔离环境的社区详情与列表按当前关系计算本人状态，批量查询每页一次。

现役 CMS 入口和账户资料仍由原关系提供。隔离验收禁止旧写入口，已有旧关系的社区不能转成新授权。资料统计、历史关系处置、正式生产启用和跨渠道消息联验仍须单独验收。

[原生命令及 GraphQL 回归](../../../backend/api/test/groupher_server/cms/communities/subscribe/subs_community_commands_test.exs)覆盖本人命令重放、跨账号拒绝、模块关闭与双向分页。隔离库种子 24，首发联合、订阅、绑定实例、消息归因及直接偏好共 94 项通过，21.2 秒。本人关系按一或两个社区查询均执行一次 SELECT。两条记录、页长 20 时，本人和订阅者 GraphQL 分页分别执行 3 和 12 条 SQL，耗时 5.233 和 11.587 ms。仅记录小样本调用，未执行压力测试。

[前端组件用例](../../../frontend/core/unit/CommunitySubscription/index.test.tsx)用受控 GraphQL 响应覆盖环境关闭、账号切换和退出、重试身份、暂停恢复、取消和分页。真实浏览器登录与退出仍待联验。

## S3.1 公开 Post 隔离选项

[本人命令](../../../backend/api/lib/groupher_server/subs/commands/update_post.ex)由 [Subs 配置](../../../backend/api/lib/groupher_server/subs/config.ex)核对资源写权，支持 Post 新评论、解答变化、Doc 发布和公开 Ticket 进展。每次写入校验原绑定、本人 Gate 和规则域。原操作重放只返回原回执与当前有权读取的选择。社区关系的资源范围为零，Post 选择使用原逻辑实例，按选项独立变更。暂停恢复更换生效区间，取消后再选使用新条件。社区人数、本人社区列表和成员查询只计社区关系。

[原生来源回归](../../../backend/api/test/groupher_server/cms/communities/subscribe/post_resource_source_test.exs)核对两条新评论各自的创建意图和删除后的可见性。审核中的创建意图不能证明首次可见。解答状态依据实际 Activity 识别采纳、替换与撤销，重复操作和空变化不生成新发生。[范围夹具](../../../backend/api/test/groupher_server/cms/communities/subscribe/resource_scan_test.exs)以完整游标验证跨页子项，多目标站内投递及私有成员授权仍待联验。

[资源联验](../../migrations/evidence/subs-post-resources.md#首次可见与站内依据)只在显式隔离模式下接顶层评论首次可见。扫描按原绑定和规则域固定范围，单目标按条件 ID 续页。直接角色及提及复用同一次评论发生。站内凭据在撤销、删除及原绑定关闭后重新核验。[解答状态联验](../../migrations/evidence/subs-post-resources.md#解答状态站内联验)使用真实命令和原 Activity 交接站内提醒。私有评论和解答读侧复核原成员实例及当前社区边界。站内历史在成员退出后停止披露。

## 公开资源与引用实例

[资源事件](../../../backend/api/lib/groupher_server/subs/resource_events.ex)在原业务事务登记发生与规则边界。扫描按条件 ID 续页，命中保留原绑定和选项区间。本人管理复用[资源选择组件](../../../frontend/core/unit/CommunitySubscription/PostSubscription.tsx)和[查询与变更](../../../frontend/core/schemas/pages/postSubscription.ts)，按账号隔离缓存。

- Doc 从已封存的发布成员取得原选版。使用 `postSubscriptionChoice` 和 `updatePostSubscription`，选项为 `DOC_RELEASE`。见[两次发布与原读证](../../../backend/api/test/groupher_server/cms/doc_tree/release_effects_test.exs)。
- Ticket 通过 `ticketSubscriptionChoice` 和 `updateTicketSubscription` 按社区及编号解析已发布的用户 Ticket。原发布、状态变化和公开进展按活动标识区分。私有社区从成员可读的 Post 创建 Ticket，预览与发布核对同一来源。订阅按原活动冻结成员边界，投递和读回核对原成员实例及当前绑定。退出后重新加入须重新选择。角色通知只取公开来源。见[原活动、角色与订阅撤销回归](../../../backend/api/test/groupher_server/cms/tickets/notice_delivery_test.exs)。
- [Post 引用](../../../backend/api/lib/groupher_server/subs/post_reference.ex)按被引用文章的原绑定选条件，站内读证使用发起文章的原绑定和发布操作。[真实引用回归](../../../backend/api/test/groupher_server/cms/mentions_real_test.exs)覆盖重复链接、原实例删除与重建。通过 `POST_REFERENCE` 管理。联合部署需同时包含站内合并、原实例读证和撤销重查。
- [标签观察](../../../backend/api/lib/groupher_server/cms/articles/tags/match_facts.ex)只覆盖隔离写入，跨选版缺连续证据。Roadmap 进展目前只有 Ticket 原活动可核对。独立标签和 Roadmap 选项仍待来源确认。
