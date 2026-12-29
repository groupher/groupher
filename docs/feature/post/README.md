# Post

> 状态：current

成员互助与工作跟踪的分工见[公开社区体验](../../product/community.md)和[内容体系](../../product/content.md)。

采纳或撤销答案时，Comment resolver 调用 `CMS.accept_comment_solution` 或 `CMS.revoke_comment_solution`。Post 与答案的关系存入 PostSolution，重复采纳须保持幂等，关联 Ticket 的工作状态独立维护。[操作入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/comments.ex) · [关系模型](../../../backend/api/lib/groupher_server/cms/model/post_solution.ex) · [答案命令测试](../../../backend/api/test/groupher_server/cms/comments/commands/solution_commands_test.exs)

- [`current-contract.md`](./current-contract.md)：当前 Post 事实源、命令、读取与测试合同。
- [内容引用关系](../article/mentions-graph-sync-contract.md)说明 Post 与其他资源之间的引用如何写入和查询。[原始 Map 设计](../article/roadmap/reference-map.md)记录早期方案。

[演进记录索引](roadmap/README.md)
