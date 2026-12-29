# Community App

> 状态：current

成员为什么来访、如何发现彼此，见 [Community 产品体验](../product/community.md)。

Community 的文章列表通过 `loadArticleSurface` 加载。分页 revision 冲突时重新获取 bootstrap，恢复当前列表并保留其他列表的缓存。[加载与恢复](../../frontend/community/src/query/articleSurface.ts) · [重复冲突测试](../../frontend/community/src/query/articleSurface.test.ts) · [宿主入口](../../frontend/community/README.md)

本目录用于 Community 独立应用的路由、渲染、运行边界和应用级设计。

当前 Community 的 TanStack rewrite 记录位于
[`migrations/tanstack/`](../migrations/tanstack)；业务能力按逻辑链路归档：

- [`feature/gate/`](../feature/gate)：读取范围和操作准入。
- [`feature/lifecycle/`](../feature/lifecycle)：状态、转换与 blocker。
- [`feature/reporting/`](../feature/reporting)：举报事实和审核聚合。
- [`feature/community/`](../feature/community)：成员、计费和 Community 产品能力。
