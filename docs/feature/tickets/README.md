# Tickets

> 状态：current

从成员讨论到团队交付的产品场景见[反馈与交付](../../product/feedback.md)。

GraphQL 将操作交给 CMS。ArticleLifecycle 管发布状态，Ticket Lifecycle 管工作状态；TicketSource 保存工单和来源的多对多关联。变更时一起核对命令、列表读取和来源可见性。 [GraphQL 入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/tickets.ex) · [写入测试](../../../backend/api/test/groupher_server/cms/tickets/commands/mutate_test.exs) · [查询测试](../../../backend/api/test/groupher_server_web/query/cms/tickets_test.exs)

[Ticket 领域合同](ticket-contract.md)涵盖发布、审核、可见性与通知。[来源关联](ticket-contract.md#4-ticketsource-与首批-post-规则)支持同社区的 Post、Blog、Changelog、Doc、公开 User Ticket 和一条具体评论。在 Workspace 工单详情粘贴来源链接即可关联；评论链接保留其父文章的路径和评论锚点。关联 Post 的进度从 Ticket 事实读取，变更触发[缓存刷新和通知](ticket-contract.md#53-首批异步联动相关-post-的处理进度)。

隔离联验通过 `:ticket_notice_joint` 装配 `CMS.Tickets.NoticeFact.registry!/0`。发布、状态变更和公开进展在原事务按 Ticket 逻辑绑定冻结 Post 作者与公开评论参与者。每位收件人只认领一次原活动或公开进展，同人多角色合并。每页最多 96 条角色，首事件保存总量和摘要，后续页同事务关联原事件。缺页待查，身份冲突拒绝，恢复时核对全量原角色。消费核对原命令、原来源、角色和公开 Gate。解除来源、回到草稿、更新被替代及参与资格变化触发原通知复核。后来加入者不补收。隔离入口使用站内 Single，默认路由仍沿用旧 Outbox。

本地迁移演练与当时的回归结果见[实施记录](roadmap/inventory.md#v2-实施追踪)。Goal 的[交互原型](goal-ui-prototype.html)用于讨论后续产品方向。

社区看板的 Cards 展示公开来源汇总，Timeline 按窗口读取排期，用连线和端点斜纹展示可见依赖。管理员在 Workspace 工单详情维护前置条件，依赖以提示模式运行。工作状态、查询入口与验收范围见[看板与时间线](roadmap/board-timeline.md)。

### 看板上的互动人数和来源详情

在社区 `/home/kanban` 打开 Cards。卡片的互动摘要展示当前去重人数与最多六个预览头像。小林给帖子 A 点赞，又回复文档 D 下的评论 E；同一张卡关联 A 和 E 时只计小林一次。撤赞后还剩公开回复，仍计一人。两项互动都失效后，后台刷新会将小林从当前人数中移除。署名和共同编辑身份本身不产生互动。[当前实现与验收记录](roadmap/source-feedback.md#当前卡片来源和压测验收2026-12-04)

点开卡片的互动摘要，抽屉按当前可见来源列出统计，评论链接直接定位到父文章中的评论。只有文章作者或获该篇名单权的共同编辑者能展开对应来源的用户，再按点赞、表情或评论筛选。每次翻页重查这一来源的名单权限。仅持社区统计权的管理员同样只能看到公开摘要。[抽屉组件](../../../frontend/core/unit/KanbanThread/Feedback/Directory.tsx) · [名单权限回归](../../../backend/api/test/groupher_server/cms/tickets/source_feedback_test.exs)

CMS 保存基础互动与来源的当前可见性。Analysis 根据互动事实提供来源用户；Ticket 在关联或互动发生变化后更新账号 ID 位图、去重人数、预览和版本。卡片读取已保存的摘要，待更新时显示 `PENDING`。回填既有社区时，在核实归属的数据库先运行 `mix cms.ticket_feedback.rebuild --community SLUG --dry-run`，确认差异后去掉 `--dry-run` 分批修复，最后再用 dry-run 核对。[投影更新](../../../backend/api/lib/groupher_server/cms/tickets/feedback_projection.ex) · [目录读取](../../../backend/api/lib/groupher_server/cms/tickets/feedback_directory.ex)

[演进记录索引](roadmap/README.md)

Post、Blog、Changelog、Doc 与评论的有效互动由 CMS 可靠事件派发；非 Post 的文章按已注册来源加入 Ticket 消费，绑定关系变化另由来源变更触发重计。统计修复与来源公开缓存失效覆盖同一范围。互动变化的待处理意图由 `InteractionIntents` 写入 `cms.ticket_interaction_intents`。`InteractionIntent` 保存输入身份，Oban worker 按来源合批重新计算统计；它与 Ecto Changeset 无关。[意图与确认事务](../../../backend/api/lib/groupher_server/cms/tickets/interaction_intents.ex) · [日志关联](../../infra/diagnostics/README.md)

隔离收件箱使用原发生、收件人、原角色、消息理由代次和活动回执复核。单页名单按社区批量核对，同一组复用活动、命令与公开权限查询。多页名单逐项按完整来源复核，缺页拒绝读取。已登记的原角色发生变化时，在原事务中按账号 ID 排序加锁并推进收件人修订，旧标读引用立即失效。消费端在独立事务重查并撤销通知。

联合回归覆盖真实 Ticket 发布、进展修正、重放、撤权及原名单，97 角色缺页测试使用隔离序列化夹具。3 条公开进展的分页采样为 42 条 SQL、50.6 毫秒。多页授权仍需独立测量和缺页处置。
