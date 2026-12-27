# Subs 主动订阅

> 状态：planned

[产品与领域设计](roadmap/design.md) · [匹配、通知与可靠性](roadmap/matching.md) · [分阶段实施计划](../../migrations/subs.md) · [EventHub 设计](../../architecture/roadmap/event-hub.md)

用户在一个社区内选择关心的动态、资源或话题。`GroupherServer.Subs` 负责用户主动建立的关系、选项、匹配和渠道选择，Messaging 负责实际提醒安排。首次 Match 通过 EventHub 登记交接；公开 Post 的原资格复核和候选扫描目前仅在隔离环境装配。公开 Post 的单独站内订阅已有隔离消费验证；产品入口及[恢复暂停项](roadmap/matching.md#新候选与旧资格恢复)仍待接入。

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

[Subs 门面](../../../backend/api/lib/groupher_server/subs.ex)和[本人命令](../../../backend/api/lib/groupher_server/subs/commands/update_community.ex)仅在独立测试环境显式开启 `subs_community_commands` 时可用。首批只支持公开 Post 新讨论与站内渠道。真实入口继续使用 CMS。隔离模式阻止旧关系写入，新命令拒绝已有旧关系的社区。详见[迁移排演](../../migrations/evidence/subs-rule-domains.md)及[原生用例](../../../backend/api/test/groupher_server/cms/communities/subscribe/subs_community_commands_test.exs)。

提交本人社区选择时，受信用户从调用方传入。请求只含 `action`、`subscription_id`、`revision`。首次选择用 `select` 和两个零值，暂停、恢复或取消使用本人原关系及当前修订。命令凭据保留原身份、修订和边界，重放重新核验当前读权限。暂停保留条件和人数，恢复切换区间，取消再订使用新关系与新条件。

社区创建命令在隔离模式下建立规则域。模块更新在相同事务中变更域状态。模块关闭停止资格，重开增加域代次与起点，保留本人暂停和条件。来源事务按稳定社区 ref 共享锁定完整域集合，选择变化排他锁定。生效边界仅证明规则区间，原授权、绑定和发生仍由来源核验。

## S2.2 隔离持久化

[Match 入口](../../../backend/api/lib/groupher_server/subs/persist/matches.ex)在调用方已有的事务中接收可信公开 Post 原发生。调用方须先由 CMS 核验原 P1、连续绑定实例、原选版以及匿名和收件人的当前读权限，并传播错误使事务回滚。Subs 共享锁定原规则域，复核本人条件、独立代次和生效边界后，按 `(condition_id, scope_ref, occurrence_ref)` 插入。重试返回首次 Match；原目标、选版、操作等身份冲突时拒绝。事件只带 Match 与最小事实引用，继承原操作及业务时间，与 Match 同事务提交。

[11500 排演和验收](../../migrations/evidence/subs-matches.md)使用夹具表示 P1；[CMS 联合验收](../../migrations/evidence/cms-post-publication-joint.md)从真实发布命令取得 P1 和原来源，每页重新核验原范围，原子提交 Match、续页和 WorkItem 完成。事件声明和监听器只装配到显式测试 registry，生产 registry 保持为空。[站内交付验收](../../migrations/evidence/subs-matches.md#08-联验与后续接口)从真实 Match 复核原资格，再以同一 P1 投影单独订阅，并按原范围授权读回。存在同人直接提及凭据时暂缓，等待独立授权、渠道和撤销依据。

## 接入顺序

先完成主动关系与社区选项，再接具体资源、话题匹配和渠道。资源订阅不依赖全文检索。话题以重构后的 Search 为设计前提，调用前需落实匹配和版本就绪合同。EventHub 的执行框架、数据库恢复与切换规则见[执行合同](../../architecture/roadmap/event-hub-execution.md)，不在 Subs 内另建队列。
