# Article 演进记录

> 状态：current

当前用法见[模块入口](../README.md)。

- [ArticleCommunity `inner_id` Fix](article-community-inner-id-fix.md)：公共 `inner_id` 从 stable Article 收敛到关系记录的迁移合同，以及后续 `ArticleBinding` 命名重构边界。
- [Article Lifecycle 与 Comment 社区解耦重构合同](article-lifecycle-comment-decoupling.md)：ArticleLifecycle 解耦、Comment 全局审核与跨 Community 真实数据库验收的下一轮可执行重构合同（未实施）。
- [MentionsGraph B0：实施清单与失败基线](mentions-graph-b0-inventory.md)：B0 盘点及旧 B1–B4 阶段证据；顶部说明其 text URL 与异步投影验收不覆盖当前同步输入合同。
- [MentionsGraph B2 性能验收方案与执行记录](mentions-graph-b2-performance-acceptance.md)：旧 B2 性能证据；首次成功率与正式 PG17 容量出口须按新当前关系实现重新验证。
- [MentionsGraph B2 / B3 独立验收记录](mentions-graph-b23-independent-acceptance.md)：B2 一跳/SQL、完整计划和 B3 六类真实宿主、取消、缓存与 Activity/Ticket 的独立验收；后续 Doc Comment 联合已补齐；目标性能仍保留。
- [MentionsGraph 全链路设计与实现评审](mentions-graph-design-review.md)：旧实现问题、阶段性方案与全链路复核；第 1–12 节为阶段记录，第 13 节描述当前工作区边界。
- [MentionsGraph Doc Comment 联合验收](mentions-graph-doc-comment-joint-acceptance.md)：Replies 完成后的独立联合验收；稳定 Doc/Comment 身份、通知/恢复、六类预算、真实 Community/Phoenix 浏览器及构建证据。
- [MentionsGraph 全链路重构执行合同](mentions-graph-refactor.md)：首次 MentionsGraph B0–B4 的历史执行合同；当时的新 API/Community Worker 已切换，后续同步版本以当前合同为准。
- [MentionsGraph 简化重构清单](mentions-graph-simplification-plan.md)：当前关系、模块收口、Comment 定点访问和单资源一跳图已在工作区实现；跨链路与发布验收仍待完成。目标为全新空库，Doc 仅公开 main 参与 Mention。
- [Reference Map M0 inventory 与切换记录](reference-map-inventory.md)
- [Article / Ticket / Comment 引用 Map 实施合同](reference-map.md)：旧 ReferenceMap 历史合同；2026-11-06 已由 MentionsGraph 运行时取代。
- [Article Revision / Draft 目标架构](revision-draft-target.md)：旧 Revision / Draft 实现与迁移范围盘点；只用于核对现状，不是新基座目标合同。
- [Article Trash 与 CMS Audit 重构方案](trash-audit-refactor.md)：Article Trash 与 CMS Audit 重构。
- [文章版本控制架构](versioning-history.md)：已被 Gate V3 取代的版本控制历史方案。
