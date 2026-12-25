# Subs 主动订阅

> 状态：planned

[产品与领域设计](roadmap/design.md) · [匹配、通知与可靠性](roadmap/matching.md) · [分阶段实施计划](../../migrations/subs.md) · [EventHub 设计](../../architecture/roadmap/event-hub.md)

用户在一个社区内选择关心的动态、资源或话题。目标顶层 Context 为 `GroupherServer.Subs`，负责用户主动建立的关系、选项、匹配和渠道选择，Messaging 负责实际提醒安排。业务直接通知与订阅提醒共享 Messaging。首次 Match 通过 EventHub 交接，原资格由 Subs 批量核验，[恢复暂停项](roadmap/matching.md#新候选与旧资格恢复)由 Messaging 按范围定位。新模块尚未实现。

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
- 现有[评论后续工作](../../../backend/api/lib/groupher_server/cms/comments/post_created.ex)及[互动消费者](../../../backend/api/lib/groupher_server/cms/interactions/consumers/effects.ex)含自动订阅路径。目标删除这些隐式写入。历史关系不能证明用户选择过某类提醒或邮件。

## 接入顺序

先完成主动关系与社区选项，再接具体资源、话题匹配和渠道。资源订阅不依赖全文检索。话题以重构后的 Search 为设计前提，调用前需落实匹配和版本就绪合同。EventHub 的执行框架、数据库恢复与切换规则见[执行合同](../../architecture/roadmap/event-hub-execution.md)，不在 Subs 内另建队列。
