# Workspace

> 状态：current

团队与公开社区的分工见 [Workspace 产品职责](../product/workspace.md)。

Workspace 编辑 Docs 或 Article WorkingCopy 时，服务端 publisher 将内容、预期 revision 和身份交给可信发布入口。修改共享编辑流程要核对传入的 revision 和 Phoenix 返回的结果。[Workspace POST 路由](../../frontend/workspace/src/routes/api/content/publish.ts) · [Core 共享处理函数](../../frontend/core/lib/server/content-publisher.ts) · [发布请求测试](../../frontend/workspace/src/server/content-publisher.test.ts) · [跨服务合同](../architecture/content-publisher.md)

本目录记录 Workspace 当前的路由和状态管理。历史框架迁移统一归入 `migrations/`。

## 当前应用入口

Workspace 使用单一社区 Shell、文件路由与 SideMenu，由 Home、CMS、Insights、Dash（设置）四个一级 Tab 组织。登录后通过 WorkspaceAdmission 校验身份、全局及社区 Passport，再选择有权的默认入口或明确拒绝直接访问。Workspace 账号的受限数据缓存按不可变 login 隔离。

Home 承接概览与 Alert Wall；CMS 包含 Content、Library、Tools；Insights 包含 Analytics、Monitoring、History（Activity）；Dash 包含 General、Customize、Team、Moderation、Integrations。社区切换入口和个人 Account 独立于 Tab。Favorites 和 Import & Export 提供空状态及已有 Docs 导入入口，未交付工作页按实际能力开放。Activity 使用当前社区的 audit.read 授权和现有活动流查询，展示最近七天的分页日志。

导航状态由社区 Shell 按账号、社区及 demo/live 模式保存，四个 Tab 各自记住最后一次有效路由、分组展开及菜单滚动位置。栏目返回记录独立保存。菜单行沿用 32px 高度，顶部社区切换、搜索和 Tab 固定，个人 Account 位于底部。栏目侧栏收起后，使用原有窄栏及图标入口，切换 Tab 再返回时恢复收起状态。原 Dashboard 的壁纸及响应式容器宽度继续沿用。

Dash 用于管理社区设置，封面地址仍为 `/$community/settings`，导航状态键沿用 `settings`。个人账户设置仍从 Account 进入。

设置编辑沿用配置领域的 Dashboard 模型。通用配置写入仅允许社区 Lord、平台 root 或有效 community.update 授权；主题、RSS、审核等已有独立动作继续按其实际准入。Wallpaper 的编辑数据和历史在 GraphQL 字段及服务器入口核对权限，公开展示所需的 renditions 保留现有读取合同。

[应用操作](../../frontend/workspace/README.md) · [导航与准入](../migrations/dash-to-workspace/navigation-and-access.md) · [执行记录](../migrations/dash-to-workspace/progress.md)

- [`store-boundary-refactor.md`](./store-boundary-refactor.md)：Community / Dsb / DsbShell 状态边界合同与 R0–R7 实施批次；R0–R6 已完成，R7 正在做跨应用验收和 PR 检查。
- [`query-store-workflow.md`](./query-store-workflow.md)：Query / Store 重组流程。
- [`migrations/tanstack/dash/`](../migrations/tanstack/dash)：Dashboard 到 Dash 的 TanStack Start 版本迁移合同。

其他应用的 TanStack rewrite 记录见 [`docs/migrations/tanstack/`](../migrations/tanstack)。

[演进记录索引](roadmap/README.md)
