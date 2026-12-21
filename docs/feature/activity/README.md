# Activity

> 状态：current

以恢复 Docs 树节点为例，DocTree 的 Activity 合同将 `restored` 暴露给社区活动流。Workspace 查询经 `community_activity` 调用 `Activity.list_community_logs` 并传入已授权的 Passport scope。修改事件展示时，同时核对事件声明、读取权限和投影字段。[事件声明](../../../backend/api/lib/groupher_server/activity/doc_tree.ex) · [查询入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/activity.ex) · [社区活动查询测试](../../../backend/api/test/groupher_server_web/query/cms/community_activity_test.exs)

Workspace 在 Insights → History → Activity 提供社区日志的分页读取。路由准入使用现有 `audit.read`，前端复用 `CommunityActivity` 查询并将缓存限定于账号、社区和查询时间范围。服务端继续校验实际事件的读取范围。入口：[Workspace Activity](../../../frontend/workspace/src/routes/$community/activity.tsx) · [活动列表](../../../frontend/core/unit/DsbThread/Activity/index.tsx)。

## 版本状态

另见尚未实施的 [`roadmap/audit-log-proposal.md`](roadmap/audit-log-proposal.md)。

[演进记录索引](roadmap/README.md)
