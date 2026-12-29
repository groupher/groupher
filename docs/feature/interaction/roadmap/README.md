# Artiment Interaction 演进记录

> 状态：current

当前用法见[模块入口](../README.md)。

- [Interaction 异步统计与批量消费施工方案](async-reaction-stats.md)（planned）A1～A8 正式施工合同。 · [实施进度](interaction-implementation-progress.md)
- [A0 最终决策](async-reaction-stats-a0/final-decision.md) · [实验归档与历史报告](async-reaction-stats-a0/README.md)（架构选型收官，A8 实测及预算差距详见[验收证据](interaction-a8-evidence/README.md)）。
- [收尾审计与交付边界](interaction-closeout-audit.md) · [重构收尾报告](interaction-closeout-report.md) · [上游 Monitor V3 迁移集成](../../../migrations/evidence/interaction-upstream-integration/README.md)

- [Post 点赞与撤赞的热点锁审计](post-upvote-minimal-locking.md)保留锁等待证据和归因方法。后续实现采用异步统计方案。
- [S3 前台 SQL 优化与 B1 验收](interaction-s3-sql-optimization.md)
- [S2 后台消费效率](interaction-s2-consumption.md) · [B0 原始负载复测](interaction-b0-retest.md)
- [S1 前台 SQL 优化实施与实测](interaction-s1-sql-optimization.md) · [收尾复核](interaction-s1-closeout.md)（实施和验收完成）。
- [FrontDesk 与 Interaction 全链路 SQL 优化](interaction-sql.md)（拟议）从 Post 点赞和撤赞开始，按实测决定是否调整返回合同。
- [Article、Comment 与 Reaction 的并发写入和头像预览](../../../migrations/reaction-locks-and-member-previews.md) — 已完成本地实施与验收，生产切换前提与操作顺序见迁移记录。
- [Artiment Interaction V3：mutation admission 与可扩展性收口](mutation-admission.md)：早期 bitmap、ShadowSync、Gate context 与 correctness 演进记录。
- [Artiment Interaction V2：projection count 与 list 路径](projection-counts.md)
- [Artiment Interaction V4：统一 facade、reaction 事务与 Projection](reaction-facade.md)：统一 Facade、reaction 事务与 Projection 的已实施历史记录。
- [Artiment Interaction V1：互动存储模型](reaction-storage.md)
- [Artiment Interaction V5：同步投影与 Audit 退役](synchronous-projection.md)：当前阶段实施记录；ReportFact/Moderation 仍按独立设计推进。
