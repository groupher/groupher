# P0 · Dash 入口与数据盘点

[迁移总览](../dash-to-workspace.md) · [导航与权限](navigation-and-access.md) · [发布切换](cutover.md)

当前实施基线 `5996cf69de69fd2d0a3c3b75bf81c2c7ed933447`（Monitor V3 #659 已合入 dev）。前一轮静态基线为 `27025a975`。按 [TanStack 文件路由](../../../frontend/dash/src/routes) 的 createFileRoute 声明整理，排除测试和公共 __root。当前共 107 条；旧清单为 104 条，含 14 个父布局、11 个重定向、14 个仅渲染标题的占位页、8 个服务端入口和 57 个其他页面。文件存在只证明已声明，不能证明在线可达或已授权。

第一列链接到现有文件，保留 index 与父布局的声明差异。第二列记录当前跳转，第三列为迁移目标。标为“按终点”的行递归解析到最终页。分组决定面包屑上级，叶子决定选中项，权限、参数和返回规则见导航合同。实施时以原生路由声明做集合比对，不另建运行时注册表。

| 当前路径                                                                                                                         | 组件、跳转或说明                       | 目标视图                          |
| -------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------- | --------------------------------- |
| [`/$community/admins`](../../../frontend/dash/src/routes/$community/admins.tsx)                                                  | AdminsPage                             | SETTINGS / 团队                   |
| [`/$community/alias/`](../../../frontend/dash/src/routes/$community/alias/index.tsx)                                             | AliasPage                              | SETTINGS / 外观                   |
| [`/$community/alias/kanban`](../../../frontend/dash/src/routes/$community/alias/kanban.tsx)                                      | AliasKanbanPage                        | SETTINGS / 外观                   |
| [`/$community/alias/others`](../../../frontend/dash/src/routes/$community/alias/others.tsx)                                      | AliasOthersPage                        | SETTINGS / 外观                   |
| [`/$community/alias`](../../../frontend/dash/src/routes/$community/alias/route.tsx)                                              | Outlet                                 | 父布局                            |
| [`/$community/analysis`](../../../frontend/dash/src/routes/$community/analysis.tsx)                                              | AnalysisCoversPage                     | MAIN / Analytics                  |
| [`/$community/appearance/changelog`](../../../frontend/dash/src/routes/$community/appearance/changelog.tsx)                      | → /$community/changelog                | 按终点                            |
| [`/$community/appearance/doc`](../../../frontend/dash/src/routes/$community/appearance/doc.tsx)                                  | → /$community/doc/layout/cover         | 按终点                            |
| [`/$community/appearance/`](../../../frontend/dash/src/routes/$community/appearance/index.tsx)                                   | AppearancePage                         | SETTINGS / 外观                   |
| [`/$community/appearance/kanban`](../../../frontend/dash/src/routes/$community/appearance/kanban.tsx)                            | → /$community/kanban/layout            | 按终点                            |
| [`/$community/appearance/post`](../../../frontend/dash/src/routes/$community/appearance/post.tsx)                                | → /$community/post/content             | 按终点                            |
| [`/$community/appearance`](../../../frontend/dash/src/routes/$community/appearance/route.tsx)                                    | Outlet                                 | 父布局                            |
| [`/$community/appearance/theme`](../../../frontend/dash/src/routes/$community/appearance/theme.tsx)                              | ThemePage                              | SETTINGS / 外观                   |
| [`/$community/appearance/wallpaper`](../../../frontend/dash/src/routes/$community/appearance/wallpaper.tsx)                      | AppearanceWallpaperPage                | SETTINGS / 外观                   |
| [`/$community/assets`](../../../frontend/dash/src/routes/$community/assets.tsx)                                                  | AssetsPage                             | MAIN / CMS                        |
| [`/$community/broadcast/article`](../../../frontend/dash/src/routes/$community/broadcast/article.tsx)                            | BroadcastArticlePage                   | MAIN / CMS                        |
| [`/$community/broadcast/`](../../../frontend/dash/src/routes/$community/broadcast/index.tsx)                                     | BroadcastIndexPage                     | MAIN / CMS                        |
| [`/$community/broadcast`](../../../frontend/dash/src/routes/$community/broadcast/route.tsx)                                      | Outlet                                 | 父布局                            |
| [`/$community/browsing`](../../../frontend/dash/src/routes/$community/browsing.tsx)                                              | Browsing                               | SETTINGS / 社区                   |
| [`/$community/changelog/analysis`](../../../frontend/dash/src/routes/$community/changelog/analysis.tsx)                          | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/changelog/behavior`](../../../frontend/dash/src/routes/$community/changelog/behavior.tsx)                          | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/changelog/content`](../../../frontend/dash/src/routes/$community/changelog/content.tsx)                            | ChangelogContentPage                   | CHANGELOG                         |
| [`/$community/changelog/`](../../../frontend/dash/src/routes/$community/changelog/index.tsx)                                     | → /$community/changelog/content        | 栏目工作区首个可访问子页          |
| [`/$community/changelog/layout`](../../../frontend/dash/src/routes/$community/changelog/layout.tsx)                              | ChangelogLayoutPage                    | SETTINGS / 栏目                   |
| [`/$community/changelog`](../../../frontend/dash/src/routes/$community/changelog/route.tsx)                                      | Outlet                                 | 父布局                            |
| [`/$community/changelog/trash`](../../../frontend/dash/src/routes/$community/changelog/trash.tsx)                                | TrashPage                              | CHANGELOG                         |
| [`/$community/cms`](../../../frontend/dash/src/routes/$community/cms.tsx)                                                        | CMSCoversPage                          | MAIN / CMS                        |
| [`/$community/communities`](../../../frontend/dash/src/routes/$community/communities.tsx)                                        | CommunitiesPage                        | MAIN / CMS                        |
| [`/$community/doc/analysis`](../../../frontend/dash/src/routes/$community/doc/analysis.tsx)                                      | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/doc/backup`](../../../frontend/dash/src/routes/$community/doc/backup.tsx)                                          | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/doc/cover`](../../../frontend/dash/src/routes/$community/doc/cover.tsx)                                            | DocCoverPage                           | DOC                               |
| [`/$community/doc/domain`](../../../frontend/dash/src/routes/$community/doc/domain.tsx)                                          | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/doc/editor`](../../../frontend/dash/src/routes/$community/doc/editor.tsx)                                          | validateDocEditorSearch、DocEditorPage | DOC                               |
| [`/$community/doc/faq`](../../../frontend/dash/src/routes/$community/doc/faq.tsx)                                                | DocFaqPage                             | DOC                               |
| [`/$community/doc/import`](../../../frontend/dash/src/routes/$community/doc/import.tsx)                                          | DocImportPage                          | DOC                               |
| [`/$community/doc/`](../../../frontend/dash/src/routes/$community/doc/index.tsx)                                                 | → /$community/doc/editor               | 栏目工作区首个可访问子页          |
| [`/$community/doc/layout/cover`](../../../frontend/dash/src/routes/$community/doc/layout/cover.tsx)                              | DocLayoutCoverPage                     | SETTINGS / 栏目                   |
| [`/$community/doc/layout/faq`](../../../frontend/dash/src/routes/$community/doc/layout/faq.tsx)                                  | DocLayoutFaqPage                       | SETTINGS / 栏目                   |
| [`/$community/doc/layout/`](../../../frontend/dash/src/routes/$community/doc/layout/index.tsx)                                   | → /$community/doc/layout/cover         | SETTINGS / 栏目配置首个可访问子页 |
| [`/$community/doc/layout`](../../../frontend/dash/src/routes/$community/doc/layout/route.tsx)                                    | Outlet                                 | 父布局                            |
| [`/$community/doc`](../../../frontend/dash/src/routes/$community/doc/route.tsx)                                                  | Outlet                                 | 父布局                            |
| [`/$community/doc/tree`](../../../frontend/dash/src/routes/$community/doc/tree.tsx)                                              | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/domain/custom`](../../../frontend/dash/src/routes/$community/domain/custom.tsx)                                    | DomainCustomPage                       | SETTINGS / 集成                   |
| [`/$community/domain/`](../../../frontend/dash/src/routes/$community/domain/index.tsx)                                           | DomainIndexPage                        | SETTINGS / 集成                   |
| [`/$community/domain`](../../../frontend/dash/src/routes/$community/domain/route.tsx)                                            | Outlet                                 | 父布局                            |
| [`/$community/footer`](../../../frontend/dash/src/routes/$community/footer.tsx)                                                  | FooterPage                             | SETTINGS / 外观                   |
| [`/$community/header`](../../../frontend/dash/src/routes/$community/header.tsx)                                                  | HeaderPage                             | SETTINGS / 外观                   |
| [`/$community/`](../../../frontend/dash/src/routes/$community/index.tsx)                                                         | → /$community/overview                 | 默认入口解析                      |
| [`/$community/info/`](../../../frontend/dash/src/routes/$community/info/index.tsx)                                               | BasicInfoPage                          | SETTINGS / 社区                   |
| [`/$community/info/logos`](../../../frontend/dash/src/routes/$community/info/logos.tsx)                                          | LogosPage                              | SETTINGS / 社区                   |
| [`/$community/info/other`](../../../frontend/dash/src/routes/$community/info/other.tsx)                                          | OtherInfoPage                          | SETTINGS / 社区                   |
| [`/$community/info`](../../../frontend/dash/src/routes/$community/info/route.tsx)                                                | Outlet                                 | 父布局                            |
| [`/$community/info/social`](../../../frontend/dash/src/routes/$community/info/social.tsx)                                        | SocialInfoPage                         | SETTINGS / 社区                   |
| [`/$community/integrations`](../../../frontend/dash/src/routes/$community/integrations.tsx)                                      | IntegrationsPage                       | SETTINGS / 集成                   |
| [`/$community/kanban/analysis`](../../../frontend/dash/src/routes/$community/kanban/analysis.tsx)                                | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/kanban/behavior`](../../../frontend/dash/src/routes/$community/kanban/behavior.tsx)                                | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/kanban/content`](../../../frontend/dash/src/routes/$community/kanban/content.tsx)                                  | KanbanContentPage                      | KANBAN                            |
| [`/$community/kanban/`](../../../frontend/dash/src/routes/$community/kanban/index.tsx)                                           | → /$community/kanban/content           | 栏目工作区首个可访问子页          |
| [`/$community/kanban/layout`](../../../frontend/dash/src/routes/$community/kanban/layout.tsx)                                    | KanbanLayoutPage                       | SETTINGS / 栏目                   |
| [`/$community/kanban`](../../../frontend/dash/src/routes/$community/kanban/route.tsx)                                            | Outlet                                 | 父布局                            |
| [`/$community/kanban/ticket/$id`](../../../frontend/dash/src/routes/$community/kanban/ticket/$id.tsx)                            | TicketDetailPage                       | KANBAN                            |
| [`/$community/monitoring/`](../../../frontend/dash/src/routes/$community/monitoring/index.tsx)                                   | Overview，day                          | MAIN / Monitoring                 |
| [`/$community/monitoring/logs`](../../../frontend/dash/src/routes/$community/monitoring/logs.tsx)                                | Logs，validateObservationSearch        | MAIN / Monitoring / Logs          |
| [`/$community/monitoring/mcp`](../../../frontend/dash/src/routes/$community/monitoring/mcp.tsx)                                  | MCP，validateObservationSearch         | MAIN / Monitoring / MCP           |
| [`/$community/monitoring/api`](../../../frontend/dash/src/routes/$community/monitoring/api.tsx)                                  | API，validateObservationSearch(api)    | MAIN / Monitoring / API           |
| [`/$community/overview`](../../../frontend/dash/src/routes/$community/overview.tsx)                                              | OverviewPage                           | MAIN / Home                       |
| [`/$community/post/analysis`](../../../frontend/dash/src/routes/$community/post/analysis.tsx)                                    | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/post/behavior`](../../../frontend/dash/src/routes/$community/post/behavior.tsx)                                    | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/post/content`](../../../frontend/dash/src/routes/$community/post/content.tsx)                                      | PostContentPage                        | POST                              |
| [`/$community/post/`](../../../frontend/dash/src/routes/$community/post/index.tsx)                                               | → /$community/post/content             | 栏目工作区首个可访问子页          |
| [`/$community/post/layout`](../../../frontend/dash/src/routes/$community/post/layout.tsx)                                        | PostLayoutPage                         | SETTINGS / 栏目                   |
| [`/$community/post`](../../../frontend/dash/src/routes/$community/post/route.tsx)                                                | Outlet                                 | 父布局                            |
| [`/$community/post/trash`](../../../frontend/dash/src/routes/$community/post/trash.tsx)                                          | TrashPage                              | POST                              |
| [`/$community/review-bot`](../../../frontend/dash/src/routes/$community/review-bot.tsx)                                          | ReviewBotSettingsPage                  | SETTINGS / 审核                   |
| [`/$community/review-queue`](../../../frontend/dash/src/routes/$community/review-queue.tsx)                                      | ReviewQueuePage                        | MAIN / CMS                        |
| [`/$community/review`](../../../frontend/dash/src/routes/$community/review.tsx)                                                  | ReviewBoardPage                        | MAIN / CMS                        |
| [`/$community`](../../../frontend/dash/src/routes/$community/route.tsx)                                                          | Outlet                                 | 父布局                            |
| [`/$community/rss`](../../../frontend/dash/src/routes/$community/rss.tsx)                                                        | RssPage                                | SETTINGS / 社区                   |
| [`/$community/seo/`](../../../frontend/dash/src/routes/$community/seo/index.tsx)                                                 | SeoIndexPage                           | SETTINGS / 社区                   |
| [`/$community/seo`](../../../frontend/dash/src/routes/$community/seo/route.tsx)                                                  | Outlet                                 | 父布局                            |
| [`/$community/seo/twitter`](../../../frontend/dash/src/routes/$community/seo/twitter.tsx)                                        | SeoTwitterPage                         | SETTINGS / 社区                   |
| [`/$community/tags`](../../../frontend/dash/src/routes/$community/tags.tsx)                                                      | TagsPage                               | MAIN / CMS                        |
| [`/$community/third-part/api-tokens`](../../../frontend/dash/src/routes/$community/third-part/api-tokens.tsx)                    | ApiTokensPage                          | SETTINGS / 集成                   |
| [`/$community/third-part/bots`](../../../frontend/dash/src/routes/$community/third-part/bots.tsx)                                | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/third-part/content-sync`](../../../frontend/dash/src/routes/$community/third-part/content-sync.tsx)                | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/third-part/email`](../../../frontend/dash/src/routes/$community/third-part/email.tsx)                              | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/third-part/`](../../../frontend/dash/src/routes/$community/third-part/index.tsx)                                   | ThirdPartIndexPage                     | SETTINGS / 集成                   |
| [`/$community/third-part/mcp-authorizations`](../../../frontend/dash/src/routes/$community/third-part/mcp-authorizations.tsx)    | McpPage                                | SETTINGS / 集成                   |
| [`/$community/third-part`](../../../frontend/dash/src/routes/$community/third-part/route.tsx)                                    | Outlet                                 | 父布局                            |
| [`/$community/third-part/webhooks`](../../../frontend/dash/src/routes/$community/third-part/webhooks.tsx)                        | 标题占位                               | P2 移除，直达 Not Found           |
| [`/$community/threads`](../../../frontend/dash/src/routes/$community/threads.tsx)                                                | ThreadsPage                            | SETTINGS / 栏目                   |
| [`/$community/trend`](../../../frontend/dash/src/routes/$community/trend.tsx)                                                    | TrendPage                              | MAIN / Analytics                  |
| [`/$community/widgets/`](../../../frontend/dash/src/routes/$community/widgets/index.tsx)                                         | WidgetsIndexPage                       | SETTINGS / 集成                   |
| [`/$community/widgets`](../../../frontend/dash/src/routes/$community/widgets/route.tsx)                                          | Outlet                                 | 父布局                            |
| [`/$community/workplace`](../../../frontend/dash/src/routes/$community/workplace.tsx)                                            | 改为 /$community/settings              | SETTINGS / 首页                   |
| [`/api/artiment/import`](../../../frontend/dash/src/routes/api/artiment/import.ts)                                               | POST                                   | 服务端                            |
| [`/api/content/publish`](../../../frontend/dash/src/routes/api/content/publish.ts)                                               | POST                                   | 服务端                            |
| [`/api/docs/import/previews/$previewRef/apply`](../../../frontend/dash/src/routes/api/docs/import/previews/$previewRef/apply.ts) | POST                                   | 服务端                            |
| [`/api/docs/import/previews/$previewRef`](../../../frontend/dash/src/routes/api/docs/import/previews/$previewRef.ts)             | DELETE, GET                            | 服务端                            |
| [`/api/docs/import/previews`](../../../frontend/dash/src/routes/api/docs/import/previews.ts)                                     | POST                                   | 服务端                            |
| [`/api/utils/slugify`](../../../frontend/dash/src/routes/api/utils/slugify.ts)                                                   | POST                                   | 服务端                            |
| [`/graphql`](../../../frontend/dash/src/routes/graphql.ts)                                                                       | GET, POST                              | 服务端                            |
| [`/health`](../../../frontend/dash/src/routes/health.ts)                                                                         | GET                                    | 服务端                            |
| [`/`](../../../frontend/dash/src/routes/index.tsx)                                                                               | → /$community/overview                 | 默认入口解析                      |
| [`/mcp-insights`](../../../frontend/dash/src/routes/mcp-insights.tsx)                                                            | 平台独立准入                           | 平台                              |
| [`/review-queue`](../../../frontend/dash/src/routes/review-queue.tsx)                                                            | 平台独立准入                           | 平台                              |
| [`/review-wall`](../../../frontend/dash/src/routes/review-wall.tsx)                                                              | 平台独立准入                           | 平台                              |

## 菜单和路由差异

- [主菜单](../../../frontend/core/unit/DsbThread/constant.ts) 中 BLACKHOUSE、INOUT、ACTIVITY 缺同名社区路由。Doc 菜单的 Git Sync 也缺独立同名路由。P2 不生成无目标链接，不把 Inout 等同于 Doc 导入。
- 14 个标题占位页包括 4 个栏目分析、3 个行为配置、3 个 Doc 子页和 4 个第三方集成页。部分已有[菜单声明](../../../frontend/core/unit/DsbThread/SideMenu/ThreadMenu/Post/constant.ts)。P1 排除默认候选，P2 移除菜单、封面、快捷入口中的引用和占位路由，验证直达走现有 Not Found，不补做业务页或兼容页。
- appearance/post 与 appearance/changelog 最终进入内容页，另两个 appearance 子路径进入设置。配置封面直接生成具体 layout 地址，不能按 appearance 前缀判定归属。盘点调用方后移除多余跳转，不引入兼容层。
- [原配置封面](../../../frontend/dash/src/routes/$community/workplace.tsx) 含指向 Info 的 Overview、描述 RSS 却指向 Logos 的条目。Home 归 MAIN，RSS 指向 rss，Logo 指向 info/logos。封面、标题、面包屑与快捷入口使用同一菜单定义。
- Doc 的 cover、faq 与 layout 下同名页分别管理内容和配置。保留编辑器内目录树。Review、Review Queue 归 CMS，Review Bot 归设置。平台 review-queue 不继承社区授权。
- Monitor V3 已按 Overview、Logs、MCP、API 四个路由发布；旧 Logs 源文件已退出。保留各来源独立权限、筛选、证据和失败状态。Inbox、My Work 无当前路由，本轮不展示。

### Doc 默认入口差异

[Doc 菜单配置](../../../frontend/core/unit/DsbThread/SideMenu/ThreadMenu/Doc/constant.ts)的 `defaultSlug` 指向 Layout，`entryPath` 和 `entrySlug` 指向 Editor，[Doc index](../../../frontend/dash/src/routes/$community/doc/index.tsx) 也跳转到 Editor。按当前菜单顺序过滤掉配置、占位和无路由项目后，Cover 却排在 Editor 前面。

P1-B 按[总方案的目标顺序](../dash-to-workspace.md#4-路由和菜单切换)调整 Doc，并核对四个 ThreadMenu 对上述字段的使用。栏目入口、封面卡片和 index 共享同一份授权选择结果，选中项跟随实际页面。直达有权的 Cover 时应保持 Cover 高亮。

## 返回机制的静态发现

以下按当前代码推导，P0 用浏览器记录实际行为，P1-B 补回归测试。示例使用 home 社区。

| 当前实现                                                                                                                                                                                                           | 可能的结果与回归用例                                                                            |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------- |
| [SubMenu](../../../frontend/core/unit/DsbThread/SideMenu/SubMenu.tsx#L46) 用 overview 构造 dashboardBase，[SubMenuBack](../../../frontend/core/unit/DsbThread/SideMenu/SubMenuBack.tsx#L35) 用 startsWith 判断来源 | `/home/cms` 不以 `/home/overview` 开头。验证同社区 CMS 来源可返回，跨社区、外站及失权来源被丢弃 |
| [默认返回](../../../frontend/core/unit/DsbThread/SideMenu/SubMenu.tsx#L57) 指向 sectionBase，[Post index](../../../frontend/dash/src/routes/$community/post/index.tsx) 再进入 content                              | 无有效来源时可能从 Post 内容返回自身。分别验证四个栏目直达后的返回目标                          |
| [Group](../../../frontend/core/unit/DsbThread/SideMenu/Group.tsx#L107) 记录 pathname 与 searchStr，[路径转换](../../../frontend/core/platform/route.ts#L95) 未保留 hash                                            | 从带合法查询和片段的页面进入栏目或设置，返回时检查完整 URL，检查设置页未继承业务筛选            |
| [SideMenu](../../../frontend/core/unit/DsbThread/SideMenu/index.tsx) 按 mainTab 同步，syncRoute 仅保留当前视图来源                                                                                                 | P0 记录跨视图清理时机。P1 加入 SETTINGS 后验证同一 post 前缀能切换菜单，返回工作页后仍能回 CMS  |

## 数据检查点

| 代码                                                                                                                                                  | 已核对的静态事实                                                                                                                                                      | 开放成员访问前的证据                                                                                                                               |
| ----------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| [父路由](../../../frontend/dash/src/routes/$community/route.tsx) → [loadCommunity](../../../frontend/dash/src/server/community.ts)                    | 使用社区参数、lang、mode。并行查询社区及带凭据的账号。home 的 demo 模式单独判断，服务端设置私有缓存头                                                                 | 匿名、无权、最小授权和管理员分别记录 loader、HTML 与脱水数据字段。demo 不能扩大授权                                                                |
| [useGate](../../../frontend/core/hooks/useGate/index.ts#L98) → [Passport 查询](../../../frontend/core/schemas/pages/passport.ts)                      | 客户端读取账号作用域、全局 Passport 与社区 Gate 事实。社区父路由未提供同等的路由准入结果                                                                              | 核实服务端如何从会话和社区 slug 获取 ref 与最小授权事实，记录查询、字段及失败状态。对照[授权获取顺序](navigation-and-access.md#授权数据获取与消费) |
| [Community 选集](../../../frontend/core/schemas/pages/community.ts)                                                                                   | dashboard 含 baseInfo、mediaReports、thirdPartyAnalytics、enabledThirdPartyAnalytics、umamiWebsiteId、分页配置、docFaq、wallpaper、链接、SEO、别名、layout、enable 等 | 区分公开展示、成员只读、编辑专用。核对后端准入和序列化，不能仅凭字段名判断敏感性                                                                   |
| [SessionState](../../../frontend/core/schemas/pages/user.ts) → [登录边界](../../../frontend/dash/src/components/DashAccountBoundary.tsx)              | 会话有效性与用户资料，包括社交、成就信息。组件处理加载与登录                                                                                                          | 登录不能直接授予管理能力。拒绝时不执行受限子页 loader                                                                                              |
| 父路由 → [DsbShell](../../../frontend/dash/src/components/DsbShell.tsx)                                                                               | 按社区写入 Community、Dashboard、Wallpaper 缓存。Shell 读取投影，Wallpaper 编辑数据另有服务端入口                                                                     | 核对同一社区切换账号、权限撤回和切换社区后的缓存隔离。保留公共主题字段，按权限读取编辑数据                                                         |
| [Doc 编辑](../../../frontend/dash/src/routes/$community/doc/editor.tsx) 与 [Post 列表](../../../frontend/dash/src/routes/$community/post/content.tsx) | Doc 用 docId 加载并处理 accessDenied。Post 从 Dashboard 缓存取得分页配置                                                                                              | 直达无权 Doc 无正文，列表参数不带入设置。移除依赖前对照分页默认值                                                                                  |

### 缓存与加载依赖

| 现有读取位置                                                                                    | 当前配置                                          | P0 核对项                                                                         |
| ----------------------------------------------------------------------------------------------- | ------------------------------------------------- | --------------------------------------------------------------------------------- |
| [useGate](../../../frontend/core/hooks/useGate/index.ts#L98) 的 TanStack Query                  | 授权查询 `staleTime` 为 30 秒                     | 切换身份后实际使用的账号作用域、社区与授权结果                                    |
| [社区父路由](../../../frontend/dash/src/routes/$community/route.tsx#L12) 的 TanStack Router     | `staleTime` 为 300 秒，`loaderDeps` 取 lang、mode | 对照 loader 返回值与按社区 slug 初始化的 Community、Dashboard、Wallpaper 查询数据 |
| [Doc Editor](../../../frontend/dash/src/routes/$community/doc/editor.tsx#L9) 的 TanStack Router | `staleTime` 为 60 秒，`loaderDeps` 取 docId       | 同一社区、同一 docId 下切换身份，检查加载结果、正文和拒绝状态                     |

这些时间描述缓存新鲜度。是否复用还取决于实际缓存键、失效和重建行为，须按[身份隔离用例](navigation-and-access.md#身份切换与缓存隔离)实测。

## P0 剩余验证

静态清单已覆盖最新基线 107 条声明。以下项目待实测，当前记录不证明存在数据泄漏，也不代表运行验收已通过。

1. **授权与 SSR**。按[权限矩阵](navigation-and-access.md#权限矩阵)逐页记录读取入口、权限条件及负例。对比匿名、无权、最小授权、仅配置和管理员的请求顺序、HTML、脱水数据及缓存。明确 P1-A 可复用的服务端查询和取得社区 ref 的路径，标出未确认的字段。
2. **身份隔离**。同社区切换账号、跨社区、切换 demo/live 或撤权后，分别记录 Router、Query、Shell Store 和迟到请求的行为。检查摘要、返回来源及受限数据预取，区分现有行为与 P1 需要修复的差异。
3. **导航与基线**。记录现有栏目返回、未保存取消及失败后的 URL、菜单和请求。按[总方案验收清单](../dash-to-workspace.md#7-验收清单)留存可对照的布局截图、首屏请求、SQL 和构建数据。新增 Settings 路径在 P1 才验收。
4. **发布依赖**。登记外部配置和责任人，按[切换手册](cutover.md)在 P4 前核实。外部配置核实不阻塞 P1。
