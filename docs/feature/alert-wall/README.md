# ReviewBot / AlertWall

> 状态：current

产品场景见[社区治理与团队职责](../../product/workspace.md)。

ReviewBot 管理审核配置和意见，AlertWall 承载风险事项与处理历史。资源限制经 CMS 领域写入，查询可见性随资源状态变化。 [ReviewBot](../../../backend/api/lib/groupher_server/review_bot.ex) · [AlertWall](../../../backend/api/lib/groupher_server/alert_wall.ex) · [审核查询与操作](../../../backend/api/lib/groupher_server_web/resolvers/cms/review.ex) · [GraphQL 操作测试](../../../backend/api/test/groupher_server_web/schema/review_bot_alert_wall_mutation_test.exs)

当前实现为 ReviewBot / AlertWall V2。目录与当前模块统一使用 `alert-wall`；历史 V1 文档中的 `AlertBoard` 仅指旧命名。

- **[V2 边界、配置与重构实施合同](review-contract.md)**：已实施的 ReviewBot / AlertWall、`review_mode`、`ban_words`、`sus_notes`、`review_bot_configs`、CMS review requests、事务与无兼容替换合同。生产切换前，目标环境仍须通过限制、待审及隐藏投影预检。
- [Review restrictions、举报阈值与 Ticket 来源可见性](./review-visibility-fix.md)：当前实现合同与验收记录，覆盖 hold 命名、人工决定、举报阈值和 Ticket 来源可见性；切换前仍须对目标数据库运行 preflight 并确认零活动限制/待审目标。

## 举报读取、重放与锁

评论举报通过 FrontDesk 的 `view: :identity`，在读取请求社区后一次组合父文章与评论查询。
两者各自的 Gate 范围、父发布投影完整性和错误行为保持不变。文章举报使用文章身份视图，
复用返回的请求社区；不加载正文、作者和标签，也不重复解析社区。

首次返回复用刚插入的 `UserReport`，仅以临时 Confirmation 字段传至提交后的 present；
持久回执仍只保存 `report_id`。重放按 ID 读取当前举报，包括撤回等后续状态。
入口可见性检查保留在识别回执之前：同一用户、目标、请求社区、内容和观察版本必须匹配；
目标后来不可见时，GraphQL 仍拒绝，不绕过准入返回旧结果。

提交举报复用入口的目标身份和观察版本。处理项、动作、举报、回执及 CMS 审核任务同事务提交。
提交阶段不锁社区、文章、评论或 Lifecycle，也不写内容限制。达到阈值的举报成功返回后，
资源可能仍可见，直到审核任务执行。

审核任务读取当前处理项及有效举报；达到阈值才锁定审核目标，检查观察版本，
在锁内确认处理项仍开放并重新计数。限制写入及其可见性副作用同审核事务提交。
审核失败由任务重试，举报事实已独立提交。旧内容版本的举报留存，审核跳过旧版本。
对应 [四场景 SQL 与回归](../../../backend/api/test/groupher_server/alert_wall/report_sql_test.exs)
分别记录首次、重放、已有处理项和跨阈值；SQL 次数不代表端到端 p95。

以下 V1 文档和退役记录仅作历史参考；当前运行合同以 V2 文档和代码为准。目标环境维护切换需单独取得真实数据库、worker 和浏览器证据。

- [旧 Audit 全链路退役](../../migrations/legacy-content-audit-removal.md)：实际代码扫描、删除与替代、切换条件。
- [逐文件扫描清单](../../migrations/legacy-content-audit-inventory.md)：扫描命中位置、分类及处理方向。

[演进记录索引](roadmap/README.md)

受控 EventHub 范围 `:review` 适用于普通 Post 发布、更新和重新审核。[审核来源](../../../backend/api/lib/groupher_server/cms/review/source.ex)在原事务登记请求、文章、范围及发生时间。领取时复核原请求并交接原 Outbox 与 Oban 工作，确认后由原审核任务负责恢复。过期或被替代的请求不再派发。默认关闭，延迟评论审核和 Doc 审批继续各自的现役路径。
