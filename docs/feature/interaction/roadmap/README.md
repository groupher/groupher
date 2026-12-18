# Artiment Interaction 演进记录

> 状态：current

当前用法见[模块入口](../README.md)。

- [FrontDesk 与 Interaction 全链路 SQL 优化](interaction-sql.md)（拟议）从 Post 点赞和撤赞开始，按实测决定是否调整返回合同。
- [Article、Comment 与 Reaction 的并发写入和头像预览](../../../migrations/reaction-locks-and-member-previews.md) — 已完成本地实施与验收，生产切换前提与操作顺序见迁移记录。
- [Artiment Interaction V3：mutation admission 与可扩展性收口](mutation-admission.md)：早期 bitmap、ShadowSync、Gate context 与 correctness 演进记录。
- [Artiment Interaction V2：projection count 与 list 路径](projection-counts.md)
- [Artiment Interaction V4：统一 facade、reaction 事务与 Projection](reaction-facade.md)：统一 Facade、reaction 事务与 Projection 的已实施历史记录。
- [Artiment Interaction V1：互动存储模型](reaction-storage.md)
- [Artiment Interaction V5：同步投影与 Audit 退役](synchronous-projection.md)：当前阶段实施记录；ReportFact/Moderation 仍按独立设计推进。
