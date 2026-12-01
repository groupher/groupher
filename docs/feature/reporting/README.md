# Reporting

> 状态：current

用户提交或撤回举报时，GraphQL 调用 AlertWall。修改撤回规则，要同时核对举报人的记录和所有关联审核项的计数。[提交、撤回与查询](../../../backend/api/lib/groupher_server_web/resolvers/alert_wall.ex) · [幂等与关联投影测试](../../../backend/api/test/groupher_server/alert_wall/persist_test.exs)

举报事实由 AlertWall 管理；资源处置仍由 CMS 或 Accounts 的领域入口执行。

- [ReviewBot / AlertWall V2](../alert-wall/review-contract.md)：当前审核策略、举报事实、风险 item、关联、权限与无兼容切换合同。
- [V1 举报设计基线](roadmap/design.md)：历史设计，已被 V2 替代。
