# Workspace

> 状态：current

Workspace 编辑 Docs 或 Article WorkingCopy 时，服务端 publisher 将内容、预期 revision 和身份交给可信发布入口。修改共享编辑流程要核对传入的 revision 和 Phoenix 返回的结果。[Workspace POST 路由](../../frontend/workspace/src/routes/api/content/publish.ts) · [Core 共享处理函数](../../frontend/core/lib/server/content-publisher.ts) · [发布请求测试](../../frontend/workspace/src/server/content-publisher.test.ts) · [跨服务合同](../architecture/content-publisher.md)

本目录记录 Workspace 当前的路由和状态管理。历史框架迁移统一归入 `migrations/`。

## 当前应用入口

Workspace 使用单一社区 Shell、文件路由与 SideMenu，包含 Home、CMS、Analytics、Monitoring 和独立 Settings 菜单。登录后通过 WorkspaceAdmission 校验身份、全局及社区 Passport，再选择有权的默认入口或明确拒绝直接访问。Workspace 账号的受限数据缓存按不可变 login 隔离。

规划中的 Inbox、Mentions、My Work、Internal Discussions、Customers、Feedback Insights、AI Agent、Automation 在主菜单保留独立路由和占位页，沿用现有 Workspace 准入，默认工作入口不变。

主菜单一级入口、分组标题及分组子项统一使用 32px 行高和左对齐文本。侧栏内容可独立纵向滚动，Settings 位于独立底部区域，保持距视口底部 16px，并随准入显示。

设置编辑沿用配置领域的 Dashboard 模型。通用配置写入仅允许社区 Lord、平台 root 或有效 community.update 授权；主题、RSS、审核等已有独立动作继续按其实际准入。Wallpaper 的编辑数据和历史在 GraphQL 字段及服务器入口核对权限，公开展示所需的 renditions 保留现有读取合同。

[应用操作](../../frontend/workspace/README.md) · [导航与准入](../migrations/dash-to-workspace/navigation-and-access.md) · [执行记录](../migrations/dash-to-workspace/progress.md)

- [`store-boundary-refactor.md`](./store-boundary-refactor.md)：Community / Dsb / DsbShell 状态边界合同与 R0–R7 实施批次；R0–R6 已完成，R7 正在做跨应用验收和 PR 检查。
- [`query-store-workflow.md`](./query-store-workflow.md)：Query / Store 重组流程。
- [`migrations/tanstack/dash/`](../migrations/tanstack/dash)：Dashboard 到 Dash 的 TanStack Start 版本迁移合同。

其他应用的 TanStack rewrite 记录见 [`docs/migrations/tanstack/`](../migrations/tanstack)。

[演进记录索引](roadmap/README.md)
