# Tickets

> 状态：current

GraphQL 将操作交给 CMS。ArticleLifecycle 管发布状态，Ticket Lifecycle 管工作状态；关联 Post 通过 TicketSource 查找。变更时一起核对命令、列表读取和来源可见性。 [GraphQL 入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/tickets.ex) · [写入测试](../../../backend/api/test/groupher_server/cms/tickets/commands/mutate_test.exs) · [查询测试](../../../backend/api/test/groupher_server_web/query/cms/tickets_test.exs)

[Ticket 领域合同](ticket-contract.md)涵盖发布、审核、可见性与通知。[来源关联](ticket-contract.md#4-ticketsource-与首批-post-规则)使用 TicketSource，当前支持 Post。关联 Post 的进度从 Ticket 事实读取，变更触发[缓存刷新和通知](ticket-contract.md#53-首批异步联动相关-post-的处理进度)。

本地迁移演练与当时的回归结果见[实施记录](roadmap/inventory.md#v2-实施追踪)。Goal 的[交互原型](goal-ui-prototype.html)用于讨论后续产品方向。

社区 Cards、Timeline 与 Ticket 依赖的实施范围见[看板与时间线设计](roadmap/board-timeline.md)。

[演进记录索引](roadmap/README.md)
