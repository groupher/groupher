# ReviewBot / AlertWall

> 状态：current

ReviewBot 管理审核配置和意见，AlertWall 承载风险事项与处理历史。资源限制经 CMS 领域写入，查询可见性随资源状态变化。 [ReviewBot](../../../backend/api/lib/groupher_server/review_bot.ex) · [AlertWall](../../../backend/api/lib/groupher_server/alert_wall.ex) · [审核查询与操作](../../../backend/api/lib/groupher_server_web/resolvers/cms/review.ex) · [GraphQL 操作测试](../../../backend/api/test/groupher_server_web/schema/review_bot_alert_wall_mutation_test.exs)

当前实现为 ReviewBot / AlertWall V2。目录与当前模块统一使用 `alert-wall`；历史 V1 文档中的 `AlertBoard` 仅指旧命名。

- **[V2 边界、配置与重构实施合同](review-contract.md)**：已实施的 ReviewBot / AlertWall、`review_mode`、`ban_words`、`sus_notes`、`review_bot_configs`、CMS review requests、事务与无兼容替换合同。生产切换前，目标环境仍须通过限制、待审及隐藏投影预检。
- [Review restrictions、举报阈值与 Ticket 来源可见性](./review-visibility-fix.md)：当前实现合同与验收记录，覆盖 hold 命名、人工决定、举报阈值和 Ticket 来源可见性；切换前仍须对目标数据库运行 preflight 并确认零活动限制/待审目标。

以下 V1 文档和退役记录仅作历史参考；当前运行合同以 V2 文档和代码为准。目标环境维护切换需单独取得真实数据库、worker 和浏览器证据。

- [旧 Audit 全链路退役](../../migrations/legacy-content-audit-removal.md)：实际代码扫描、删除与替代、切换条件。
- [逐文件扫描清单](../../migrations/legacy-content-audit-inventory.md)：扫描命中位置、分类及处理方向。

[演进记录索引](roadmap/README.md)
