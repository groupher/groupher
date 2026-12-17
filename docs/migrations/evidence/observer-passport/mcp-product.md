# MCP Findings 产品关联验收

2026-12-14 在 `46a15b47c` 的 Observer 与 Passport 集成工作区验证。领域入口使用真实 Passport、CMS Gate、Command Receipt、Post 发布和 PostgreSQL。运行环境使用独立的本地测试库。 [产品关联设计](../../../mcp/roadmap/insights.md#phase-3--验证改进与产品关联) · [领域实现](../../../../backend/api/lib/groupher_server/observer/mcp/product.ex)

## 用户路径

- 持有 MCP Insights 全局读取与管理权限的用户可选择社区并取得签名预览。确认时重新检查当前平台权限、目标社区写权限与预览内容。预览有效期为 24 小时。目标、Finding 工具或原因、确认者发生变化，或预览过期时须重新预览。
- 反馈帖通过现有 CMS 发布命令创建。Observer 通过 CMS 公开门面使用 Gate、回执与正文 Schema。标题和正文使用受支持工具名及固定原因措辞，正文只有预览中的内容。原始 Finding 标题、版本、账号、引用、样例和计数均省略。
- Roadmap 关联到现有社区 Ticket，以工单 UUID 跳转 Dash，草稿也可关联。Changelog 关联到有写入权限的现有更新日志。两条路径只保存 Observer 内部关系。
- 相同命令 ID 重试返回同一关联。同一 Finding 在同一社区用新命令 ID 再确认 Feedback Post 得到已有反馈帖。外层事务失败时发布的文章、关联与回执同时回滚，之后复用命令 ID 可以重新确认。

## 本地验证

`MIX_ENV=test mix test test/groupher_server/observer/mcp_product_test.exs` 通过 4 项测试，耗时 2.1 秒。覆盖反馈帖公开文本、当下授权、旧预览、同命令重试、新命令去重、外层回滚和现有 Ticket、Changelog。启用 `MCP_OBSERVER_SQL_EVIDENCE=1` 可打印测试内单次请求的实际 SQL 计数与耗时。 [聚焦测试](../../../../backend/api/test/groupher_server/observer/mcp_product_test.exs)

| 领域入口                    | SQL 次数 | PostgreSQL 累计耗时 | 请求耗时 |
| --------------------------- | -------: | ------------------: | -------: |
| 发布反馈帖及保存关联        |      165 |            55.67 ms | 67.85 ms |
| 恢复同一命令                |       14 |             2.03 ms |  3.70 ms |
| 关联 Roadmap Ticket         |       27 |             7.32 ms | 10.53 ms |
| 关联 Changelog              |       65 |            10.55 ms | 13.42 ms |
| 批量读取两个 Finding 的关联 |        1 |             0.25 ms |  0.30 ms |

Roadmap 改用同一 Gate Scope 查询目标是否存在，实测由 77 条减至 27 条，无需组装工单详情。Changelog 与反馈帖复用已加载的社区和文章绑定坐标。回执恢复没有插入 Post 或产品关联。以上为测试夹具的单次样本。

独立库重放至 `20261214001000`，共 868 条迁移。迁移 `20261214000900` 建立关联表、跨前缀外键和唯一索引。后续迁移允许内部 Route 的 Roadmap 草稿省略公开编号，Post 和 Changelog 仍由条件约束保证有公开路由编号。 [建表迁移](../../../../backend/api/priv/repo/migrations/20261214000900_create_observer_mcp_product_links.exs) · [结构调整](../../../../backend/api/priv/repo/migrations/20261214001000_allow_unpublished_roadmap_product_links.exs)
