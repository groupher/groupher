# ReviewBot / AlertWall

> 状态：current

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

锁计划保留锁前读取绑定、按社区 ID 排序取得生命周期共享锁、取得父文章锁后复查绑定，
随后锁评论和生命周期，再写处理项、动作与举报。跨阈值限制与这些事实及回执仍原子提交，
失败全部回滚。本轮未合并两次绑定确认，也未合并三张事实表的写入。
对应 [四场景 SQL 与回归](../../../backend/api/test/groupher_server/alert_wall/report_sql_test.exs)
分别记录首次、重放、已有处理项和跨阈值；SQL 次数不代表端到端 p95。

以下 V1 文档和退役记录仅作历史参考；当前运行合同以 V2 文档和代码为准。目标环境维护切换需单独取得真实数据库、worker 和浏览器证据。

- [旧 Audit 全链路退役](../../migrations/legacy-content-audit-removal.md)：实际代码扫描、删除与替代、切换条件。
- [逐文件扫描清单](../../migrations/legacy-content-audit-inventory.md)：扫描命中位置、分类及处理方向。

[演进记录索引](roadmap/README.md)
