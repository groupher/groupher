# 社区 Ticket 看板与时间线

> 本地实现，2026-12-02。公开浏览与内部依赖管理均以社区为范围。现行能力以 [Tickets 模块说明](../README.md)和 [Ticket 领域合同](../ticket-contract.md)为准。

用户在社区 Kanban 的 Cards 里看事项进展，切到 Timeline 看同一范围内的公开 User Tickets 何时安排、彼此在等什么。两种视图共享社区和筛选条件，各自按布局需要取数。Goal 留到后续组织这些事项，本轮无需 Goal 表、默认分组或模拟数据。Ticket 来源明细 Drawer、看板 More 及参与人数按[来源统计与参与者实施方案](source-feedback.md)单独交付。

## Cards

沿用现有 board 布局、列顺序、每列背景色及分页。列仍按 TODO、WIP、DONE 表达工作状态。改动集中在 Ticket 卡片，一张卡有独立的 Ticket 标题，底部显示公开来源数，以及这些来源的赞数、评论数和浏览数之和。多个 Post 描述同一问题时可以汇集到一张卡。沿用公开查询返回的来源集合，隐藏来源不计入公开卡片。

已有 [TicketCard](../../../../frontend/core/unit/KanbanThread/KanbanItem/TicketCard.tsx) 和 [useKanbanTickets](../../../../frontend/core/hooks/useKanbanTickets/index.ts) 提供这些字段与汇总。重构时复用这条路径。[统计测试](../../../../frontend/core/hooks/useKanbanTickets/index.test.tsx)

## Timeline

左侧每行一个 Ticket，右侧同一行画计划区间，今天线用于定位。使用 plannedStartAt 与 plannedEndAt，两端齐全才画条，缺任一端进入「未排期」。时间窗读取应包含与窗口相交的全部区间，包括从窗口前开始、跨越整个窗口的事项。已加载的 Cards 各列第一页不能代表该时间窗的全集。未排期事项独立读取或分页。

Ticket 已有计划日期、实际开始和完成时间，Dash 已有排期操作；社区时间线首先提供只读浏览。现有 Dash 测试可参考已排期与未排期的划分。时间条使用 Ticket 日期，箭头使用下文的显式依赖。[TicketState](../../../../backend/api/lib/groupher_server/cms/model/ticket_state.ex) · [Dash Timeline 测试](../../../../frontend/core/unit/DsbThread/Kanban/tests/TicketTimeline.test.tsx)

## Ticket 依赖

一条依赖连接同一社区内两张 Ticket 的端点，方向从前置指向后继。Source 表达反馈来源，Worker 归属和 Case 成员表达组织关系。排期依赖由管理员显式建立。后台支持下列四种组合，界面用自然语言说明条件。

| 前置 A | 后继 B | 团队读法              |
| ------ | ------ | --------------------- |
| START  | START  | 等 A 开始，B 才能开始 |
| FINISH | START  | 等 A 完成，B 才能开始 |
| START  | FINISH | 等 A 开始，B 才能完成 |
| FINISH | FINISH | 等 A 完成，B 才能完成 |

一张 Ticket 可以有多个前置，也可以被多张 Ticket 依赖。同一动作上的前置条件全部满足（AND）才就绪。例如 B 开始要等 A 完成和 C 开始，B 完成另需 D 完成。A、C 就绪后 B 即可开工，D 只影响收尾。依据实际工作进展判断条件；经过计划结束日期并不能证明已经完成。

### 后端实施

- CMS Tickets 的 ticket_dependencies 有向关系表记录前置 Ticket ID、前置端点、后继 Ticket ID、后继端点。四元组唯一，同一对 Ticket 可同时约束开始和完成。校验端点枚举、两端存在、同社区，拒绝自依赖。
- 端点图包含每张 Ticket 自身的 START → FINISH。新增关系前按端点判环。例如两张 Ticket 互等对方完成才能开始，应拒绝；A 开始后 B 才开始、B 完成后 A 才完成，构成合法的嵌套。并发写入也必须保证无环，命令 Gate 在事务内锁定 Community 行，持锁完成图校验和写入。
- 提供新增、移除、按前置或后继查询，以及 Timeline 按集合批量读取关系和端点就绪情况。写入复用 Ticket 的权限、命令回执与事务机制。关系或前置状态变更后刷新受影响的读结果。
- 公开查询沿用 Ticket 可见性，只返回两端均公开的关系。公开阻塞提示、计数和文案使用同一可见范围，避免暴露内部事项。管理端可按授权范围查看原因。
- **提示模式**。工作状态由原有 Ticket 生命周期维护。前置条件未满足且后继尚未到达对应端点时显示等待；管理员仍可按原有流程提前开工或完成。后继到达该端点后消除该处斜纹，保留箭头。重开时按当前状态重新计算，排期由管理员独立编辑。
- User / Worker 的 WIP 和 DONE 均表示已开始，DONE 表示已完成。Case 的 OPEN 和 RESOLVED 均表示已开始，RESOLVED 表示已完成。公开 API 使用社区编号，Dash 使用内部 ID。

### 前端表达

箭头从前置条的相应端点连到后继条的相应端点。左端表示开始，右端表示完成。建议选中事项时突出其直接依赖，便于辨认多条入线。

用斜纹表示当前受阻的动作。建议在相应端点绘制固定宽度斜纹，并配「等待开始」或「等待完成」文案。斜纹宽度不表示已阻塞时长。该动作的可见前置条件全部满足后移除斜纹，保留关系线。Cards 沿用 board 的状态色。

视觉参考分别用于时间网格、依赖线和阻塞纹理。原型中的里程碑、百分比、拖动改期等有各自的数据与交互要求，本轮验收聚焦 Ticket。[时间轴布局](https://gr8r-taskmanagement.vercel.app/) · [依赖连线参考](https://x.com/eliakuratli/status/2125267739241759075) · [斜纹参考](https://x.com/Suryansh777777/status/2122683377103052883) · [早期 Goal 原型](../goal-ui-prototype.html)

## 交付与验收顺序

1. **Cards**。在既有看板主题和列配置下，多个公开来源显示为一张 Ticket 卡，来源数和三个汇总值与来源数据相符。
2. **基础 Timeline**。切换视图保留相同筛选。验证跨窗、Cards 后续页上的 Ticket、缺失起止日期，以及未排期事项。改变计划日期只改变条的位置。
3. **依赖与阻塞展示**。先交付关系模型、管理读写与公开投影，再接入箭头和斜纹。覆盖四种端点、多前置 AND、一对多、合法嵌套、并发成环、重复命令和隐藏端点。用上面的 A/C/D 示例验证开始与完成各自解除阻塞。
4. **后续**。Ticket Drawer 和 [Goals](goal-design.md) 分别规划。社区视图可以先于两者交付。

## 实现入口

- 社区路由复用现有 Classic / Waterfall 布局。进入 Timeline 后，已排期和未排期各自按 100 条分页。窗口以 UTC 日期为单位，每次查看四周、可按周移动。选择一条工单会突出与它相连的箭头，并列出前置条件。[视图切换](../../../../frontend/core/unit/KanbanThread/index.tsx) · [Timeline](../../../../frontend/core/unit/KanbanThread/Timeline/index.tsx)
- Dash 工单详情可查看两个方向的依赖。在后继 Ticket 上搜索前置事项、选择两端动作并添加或移除。写入携带后继的 workflowVersion 与 commandId。设置依赖使用 ticket.update 权限，查看内部关系使用 ticket.read_internal。[管理组件](../../../../frontend/core/unit/DsbThread/Kanban/TicketDependencies.tsx) · [命令](../../../../backend/api/lib/groupher_server/cms/tickets/commands/set_dependency.ex)
- ticketTimeline 接受左闭右开的窗口，已排期记录满足 plannedEndAt ≥ windowStart 且 plannedStartAt < windowEnd。公开端点先经过同社区 Ticket Gate，依赖再与两端可见结果相交。数据层支持独立分页；前端只在两端均已显示时画线，选中后仍可读到窗口外的可见前置条件。[查询实现](../../../../backend/api/lib/groupher_server/cms/tickets/query.ex) · [GraphQL 验收](../../../../backend/api/test/groupher_server_web/query/cms/tickets_test.exs)
