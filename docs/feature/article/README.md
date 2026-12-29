# Article

> 规划中的[内容引用与 MentionsGraph](roadmap/mentions.md)及[实施计划](../../migrations/mentions.md)单独维护。

> 状态：current

内容的引用、贡献和发布职责见[内容体系](../../product/content.md)。

Article 读取以资源身份、请求社区和版本为边界。编辑改动进入 WorkingCopy，发布后从公开版本读取。变更读取形状时检查普通详情、指定快照和社区读者的可见性。 [保存 WorkingCopy](../../../backend/api/lib/groupher_server/cms/articles/commands/save_working_copy.ex) · [保存、冻结与发布测试](../../../backend/api/test/groupher_server/cms/articles/working_copy_snapshot_test.exs) · [读取入口](../../../backend/api/lib/groupher_server/cms/front_desk/article.ex) · [读取测试](../../../backend/api/test/groupher_server/cms/front_desk_test.exs)

Community 主帖作者可在「文章设置 → 编辑正文」保存正文和随帖标注、附件。具备发布权限的账号可在此点击「发布修改」。发布命令校验保存时的副本版本及编辑器读到的当前公开快照；协作期间任一版本发生变化，都需重新核对后发布。读者在发布成功后看到更新。[编辑器](../../../frontend/core/unit/ArticleSettingMenu/SubMenu/BodySetting.tsx) · [发布命令](../../../backend/api/lib/groupher_server/cms/articles/commands/publish_article.ex)

- [FrontDesk Article 读取统一与版本接口](../../migrations/frontdesk-article-unification.md)：工作区已实施普通 Article 读取、指定 Snapshot/WorkingCopy 入口、GraphQL 与下游迁移；含接口合同和本地验收记录，未发布。

- [Doc 共享评论与计数收口计划](../../migrations/comment-reaction-snapshot-counts.md)：本地实现及验收已完成，真实发布仍未执行；同一稳定 Doc 的评论、回复、参与者和统计不随正文 branch 分裂，正文准入仍按 Gate 验证。证据见 [实施记录](../../migrations/comment-reaction-snapshot-counts-implementation.md)。

- [`working-copy-snapshot-target.md`](./working-copy-snapshot-target.md)：Article 通用 WorkingCopy / Snapshot 目标合同与当前实施验收状态；当前 Docs 发布队列的调用路径与回归见 [Docs](../docs/README.md)。
- [ReviewBot / AlertWall V2](../alert-wall/review-contract.md)：Article/Comment 提交审核、scope 限制、人工处理和 AI 结果应用的当前合同。
- [`article-community.md`](./article-community.md)：Article 与 Community 的平级关系、Community-local 数据和当前实现偏差。
- [`mentions-graph-sync-contract.md`](./mentions-graph-sync-contract.md)：简化后当前关系的工作区实现合同；尚未发布生产。
- [连续绑定实例验收](../../migrations/evidence/cms-binding-instances.md)记录 MG1 与 S1.2 所需的逻辑范围、创建到清理的事务接线、回迁和重放验证。
- [Post 首发证据与批量复核](../../migrations/evidence/cms-post-publication.md)定义隔离调用的 P1 合同和 Match 消费边界。
- [Post 首发联合验收](../../migrations/evidence/cms-post-publication-joint.md)记录审核解除后如何从原选版和连续绑定生成隔离来源，以及回滚与恢复的验证入口。
- [CMS.Mentions 事务与查询](mentions-workflow.md)说明 MG1 独立接口、调用条件和验收。正文命令仍使用现役图，切换须与连续实例接线同步。
- [`../../migrations/article-binding-naming-and-storage.md`](../../migrations/article-binding-naming-and-storage.md)：Article Binding 运行时命名、FrontDesk 路径边界和物理表重命名计划。

编辑权限与署名见[合作者合同](co-authors.md)，修改如何进入历史和 Diff 见[编辑历史](edit-history-diff.md)。

[演进记录索引](roadmap/README.md)
