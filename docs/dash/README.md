# Dash

> 状态：current

Dash 编辑 Docs 或 Article WorkingCopy 时，服务端 publisher 将内容、预期 revision 和身份交给可信发布入口。修改共享编辑流程要核对传入的 revision 和 Phoenix 返回的结果。[Dash POST 路由](../../frontend/dash/src/routes/api/content/publish.ts) · [Core 共享处理函数](../../frontend/core/lib/server/content-publisher.ts) · [发布请求测试](../../frontend/dash/src/server/content-publisher.test.ts) · [跨服务合同](../architecture/content-publisher.md)

本目录记录 Dash 当前的路由和状态管理。历史框架迁移统一归入 `migrations/`。

- [`store-boundary-refactor.md`](./store-boundary-refactor.md)：Community / Dsb / DsbShell 状态边界合同与 R0–R7 实施批次；R0–R6 已完成，R7 正在做跨应用验收和 PR 检查。
- [`query-store-workflow.md`](./query-store-workflow.md)：Query / Store 重组流程。
- [`migrations/tanstack/dash/`](../migrations/tanstack/dash)：Dashboard 到 Dash 的 TanStack Start 版本迁移合同。

其他应用的 TanStack rewrite 记录见 [`docs/migrations/tanstack/`](../migrations/tanstack)。

[演进记录索引](roadmap/README.md)
