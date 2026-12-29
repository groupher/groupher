# Dash 原地升级为 Workspace

> 状态：原地迁移及四 Tab 新方案已在本地实施，发布和外部切换按原验收边界执行。初始提案基线为 `27025a975`，实际切换基线为 `5996cf69de69fd2d0a3c3b75bf81c2c7ed933447`。新方案基线为 `27132a13b`。此前的验收和范围见[执行记录](dash-to-workspace/progress.md)。

本文标题中的 Dash 指迁移前的团队端应用。现行菜单中的 Dash（设置）仅指 Workspace 的第四个 Tab。

长期产品边界见 [Workspace 产品职责](../product/workspace.md)。本文保留迁移范围和切换依据。

**执行入口**：[P0 路由与数据清单](dash-to-workspace/inventory.md) · [导航和准入合同](dash-to-workspace/navigation-and-access.md) · [发布切换手册](dash-to-workspace/cutover.md)。

**范围**：全新环境切换，不处理历史数据、本地草稿、旧会话、偏好和旧导入预览，不建设兼容入口。本轮保护的是新环境内正在进行的编辑。已完成静态盘点，运行时权限、性能基线和外部部署待验证。

## 1. 产品边界和迁移原则

Community 供用户参与、反馈和了解进展。Workspace 是团队端应用名。侧栏顶部固定社区切换器、搜索和 Home、CMS、Insights、Dash 四个 Tab，中间只显示当前 Tab 的菜单并独立滚动，底部固定个人 Account（账号资料、个人偏好和退出）。社区管理权归 Dash → Team，个人偏好不改变社区外观。

首次进入社区默认打开 Home → Overview。当前 Tab 展示图标和文字，其余只显示图标，悬停或键盘聚焦显示名称。点击 Tab 同时切换菜单和右侧页面，各自恢复上次位置。直达、刷新和浏览器历史以 URL 为准。

**现有 Dash 就是升级起点。** 已原地迁入 `frontend/workspace`，始终只有一个团队端应用、一个社区上下文和一套页面框架。不新建应用包裹 Dash，不复制路由树、菜单组件或业务页面。Workspace 是产品入口，沿用 Community 作为当前权限和数据范围，不新增租户实体。

复用社区信息、左侧目录树、分组展开、菜单切换动效、右侧宽度和页面内部布局。已有页面继续使用自己的 Portal、面包屑、工具栏、表格和编辑器。后续 Inbox 需要会话列表和详情时，在右侧页面内部组织。迁移期间以同一页面前后对照验证视觉和操作一致性。

## 2. 现有实现与改动位置

```text
/$community/route.tsx
└─ CommunityBoundary                    账号、社区、语言
   └─ DsbShell                          共用布局与数据上下文
      ├─ CommunityDigest                顶部
      └─ 左右两栏
         ├─ SideMenu + PlatformInsightsLink
         └─ PendingSaveNotice + Outlet → 已有业务布局 → 页面
```

| 现有入口                                                                                                                                                                                                                           | 保留与扩展                                                                                                                   |
| ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| [社区父路由](../../frontend/workspace/src/routes/$community/route.tsx) · [DsbShell](../../frontend/workspace/src/components/WorkspaceShell.tsx)                                                                                    | 保留 SSR、社区切换、Provider、左右布局和全局保存提示。四个 Tab 切换不重建社区 Shell                                          |
| [MENU 与 MENU_VIEW](../../frontend/core/unit/DsbThread/constant.ts) · [菜单类型](../../frontend/core/unit/DsbThread/spec.d.ts)                                                                                                     | 当前 BASIC、CMS、ANALYSIS、INTEGRATE 四组由前端配置驱动。扩展同一份配置，描述四个 Tab 的分组、顺序、目标、默认折叠和可见条件 |
| [SideMenu](../../frontend/core/unit/DsbThread/SideMenu/index.tsx) · [Group](../../frontend/core/unit/DsbThread/SideMenu/Group.tsx)                                                                                                 | 复用 Sticky、切换动画、折叠、乐观选中和返回记录。当前遍历全部 MENU 键，改为先选视图和有权访问的分组，再调用现有 Group 渲染   |
| [ThreadMenu 注册表](../../frontend/core/unit/DsbThread/SideMenu/ThreadMenu/registry.ts)                                                                                                                                            | 保留 DOC、POST、KANBAN、CHANGELOG 四个独立视图及其入口配置。栏目视图隶属 CMS。Dash 各组平铺，复用分组渲染                    |
| [配置封面](../../frontend/workspace/src/routes/$community/settings.tsx) · [栏目封面](../../frontend/workspace/src/routes/$community/cms.tsx) · [布局示例](../../frontend/workspace/src/components/layouts/admins.ClientLayout.tsx) | 封面卡片和面包屑也包含独立链接。与侧栏一并调整标题、所属分组、权限与跳转目标，避免只改菜单文字                               |

## 3. 菜单归属

下表为目标结构。每列表示同一侧栏的一种状态。分组内按表中顺序展示，只有实际可用且有权访问的页面参与默认选择。

| Home · 首页                          | CMS · 内容管理                               | Insights · 数据洞察                       | Dash · 设置                                               |
| ------------------------------------ | -------------------------------------------- | ----------------------------------------- | --------------------------------------------------------- |
| Overview、Inbox、My work、Alert wall | **Content** · Posts、Kanban、Changelog、Docs | **Analytics** · Overview、Trends          | **General** · Info、Access、SEO、Threads                  |
| **Favorites** · 收藏占位             | **Library** · Assets、Tags                   | **Monitoring** · Overview、Logs、MCP、API | **Customize** · Appearance、Layout、Header、Footer、Alias |
|                                      | **Tools** · Broadcast、Import & Export       | **History** · Activity                    | **Team** · Admins                                         |
|                                      |                                              |                                           | **Moderation** · Review bot、Blocklist                    |
|                                      |                                              |                                           | **Integrations** · Domain、Third-party、Widgets、RSS      |

### 3.1 本轮归属

- **Home** 沿用 BASIC 的 Overview。社区级 [AlertWall](../feature/alert-wall/README.md) 独立承接 Review 和 Review Queue，保留风险处置与历史。平台审核独立授权。Inbox 的已读或归档不改变审核状态。Home 不设 Recent。
- **CMS** 将[英文 Contents](../../frontend/core/lib/i18n/en/dashboard.ts)改为 CMS，[中文](../../frontend/core/lib/i18n/zh/dashboard.ts)沿用内容管理。栏目分组对外叫 Content，内部沿用 Thread。保留各栏目工作菜单和 Docs 目录树。Ticket 详情仍在 Kanban。Communities 移到左上角社区切换器的 All communities，所有 Tab 可达，Home 不重复列出。
- **Insights** 承接 ANALYSIS 和现有 Logs。[Activity](../feature/activity/README.md) 记录业务操作，归 History。Monitoring 负责运行问题。平台 PlatformInsightsLink 继续独立授权。
- **Dash** 将 BASIC 中的配置、审核规则和 INTEGRATE 归入上表五组。Customize、Integrations 直接平铺，不下钻替换侧栏。Threads 管理栏目启用，Layout 管理展示。管理员及其权限统一由 Admins 承接。

| Customize 入口 | 右侧页面                                                                                    |
| -------------- | ------------------------------------------------------------------------------------------- |
| Appearance     | Theme、Wallpaper                                                                            |
| Layout         | General、Posts、Kanban、Changelog、Docs，按授权显示页面 Tab，保留 Docs 内的 Cover、FAQ 配置 |
| Header、Footer | 各自提供 Layout、Links，链接与对应区域一起编辑                                              |
| Alias          | 沿用现有配置                                                                                |

### 3.2 占位与后续能力

本轮只新增两处明确占位。Home 的 Favorites 显示收藏空状态，不伪造收藏记录。CMS → Tools 的 Import & Export 显示聚合页，Docs 导入复用有权访问的 `/doc/import`，Docs 内仍可直接进入同一流程。未实现的栏目导入和导出标为暂不可用，不生成无效链接。占位本身不授予访问权，也不作为默认落点。

[清单](dash-to-workspace/inventory.md)中的 14 个历史标题占位页仍在 P1 排除、P2 清理，直达按现有 Not Found 处理。Activity 已通过现有社区活动流和 audit.read 准入接入 Insights → History。Inbox、My work、Blocklist 和独立 Access 尚无真实可用页面，按有效目标规则暂不展示。现有 Browsing 仍归 General。后续 Overview 可展示访问量、文章数和用户增长摘要，点击进入对应 Insights 页面。摘要重构、收藏功能和 Customize 实时预览不作为本轮前置条件。

**Inbox 是独立工作入口。** 后续将 Email、IM 等社区外会话和内部讨论汇入同一个收件箱，回复回到原会话。内部讨论始终按原目标授权，发布与撤回不改变讨论状态。需要跟踪交付时关联 CMS 中的 Ticket。详见[团队协作提案](../ideas/team-collaboration.md)。

**Monitoring 保持独立检测语义。** 当前 Group 对 Logs 使用三项读权限的任一匹配。V3 目标为 Overview 和 Logs、MCP、API 三个独立授权的来源。仅在对应来源已交付且有权限时展示入口，概览不得请求无权数据。按 `docs/migrations/monitor-v3.md` 及其实施合同交付，迁移不另建监控页。后续可从 Finding 发起讨论或关联 Ticket，讨论解决、Ticket 完成均不改变检测恢复结论。

## 4. 路由和菜单切换

### 4.1 先调整导航归属，保留有效业务路径

下面均相对 `/$community`。四个 Tab 和 CMS 栏目菜单是同一个 SideMenu 的视图。除设置封面外沿用有效业务 URL，避免为每个页面增加 workspace 或 settings 前缀。每个页面只有一个规范地址。

| 路径                                                                                                       | 目标视图与选中位置                                                                                                                                                     |
| ---------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `/`（社区根路径）                                                                                          | 替换[固定跳转](../../frontend/workspace/src/routes/$community/index.tsx)，按权限依次选择 Home → Overview、首个可访问业务页、Dash，否则拒绝                             |
| `/workplace`                                                                                               | 原封面直接改为 `/settings`，移除原路径。更新标题、说明、卡片与返回动作                                                                                                 |
| `/overview`、`/review`、`/review-queue`                                                                    | Home → Overview 或 Alert wall 下的对应页面                                                                                                                             |
| `/communities`                                                                                             | 社区切换器 → All communities，独立于 CMS                                                                                                                               |
| `/cms`、`/analysis`、`/trend`                                                                              | 分别选中 CMS 封面、Insights → Analytics → Overview 或 Trends                                                                                                           |
| `/integrations`、`/domain/*`、`/third-part/*`、`/widgets/*`                                                | Dash → Integrations，保留原封面和子页                                                                                                                                  |
| `/appearance`、`/appearance/theme`、`/appearance/wallpaper`、`/info/*`、`/admins`、`/header`、`/footer` 等 | SETTINGS，按具体页面选中对应组和子项                                                                                                                                   |
| `/appearance/post`、`/appearance/changelog`、`/appearance/kanban`、`/appearance/doc`                       | 现有跳转按最终页面归属。前两项进入栏目内容，后两项进入 Dash → Customize → Layout。更新调用方后移除多余跳转                                                             |
| `/post`、`/kanban`、`/changelog`                                                                           | 各栏目 index 按菜单顺序进入首个已实现且有权的工作子页，优先 content。Ticket 详情保留 Kanban 上下文                                                                     |
| `/doc`                                                                                                     | 工作菜单按 Editor → Cover → FAQ → Import 排序，默认进入首个有权的工作页。保留编辑器目录树。Doc Settings 单独列在工作项下方，不参与默认选择。仅有配置权限时从 Dash 进入 |
| `/post/layout`、`/changelog/layout`、`/kanban/layout`、`/doc/layout/*` 等                                  | 归 Dash → Customize → Layout 下的对应栏目。保留业务布局和具体 Tab，栏目菜单只提供一个栏目设置动作，标题占位项不开放                                                    |
| Monitoring                                                                                                 | 已接入 V3 的 Overview、Logs、MCP、API 独立路由与授权                                                                                                                   |

### 4.2 同一 URL 始终得到同一个菜单

当前 SideMenu 依赖 mainTab 和 THREAD_MENU_ROUTE_VIEW。只看第一段会把 `post/content` 与 `post/layout` 都判成 POST。建议把以下规则集中在现有路由与菜单配置中，由侧栏、封面和面包屑共同消费。

1. 先识别当前社区、实际匹配的子路由和权限。优先匹配具体配置子页，再匹配栏目默认视图，最后匹配普通 Tab 页面。未登记的路径沿用路由错误处理。
2. 由[共享解析函数](dash-to-workspace/navigation-and-access.md#导航解析)结合文件路由、现有菜单配置和授权结果，得到视图、分组、选中项、面包屑及默认返回目标。沿用 dsbRoutes 和 Link 构造地址。Tab 菜单和栏目快捷入口指向同一地址。
3. 点击时允许立即播放方向动画并预选。路由确认、加载失败、导航被取消或浏览器前进后退后，均以实际路由纠正显示。进入设置时不继承栏目折叠状态。
4. CMS、栏目、Dash、集成和快捷入口共用[默认目标规则](dash-to-workspace/navigation-and-access.md#默认入口与授权)。封面只显示有效子项，默认跳转取首个有权且已实现的子页。隐藏空分组。显式访问无权页面直接拒绝。工作入口不能因为没有配置编辑权而整体不可用。

### 4.3 位置恢复与保存

- 点击 Tab 恢复该 Tab 上次确认的合法地址、展开状态与菜单滚动位置。首次进入或记录失效时使用该 Tab 的授权默认目标。具体链接优先于位置记录。
- CMS 栏目返回与 Tab 记忆分开。CMS → Post 列表 → 布局设置 → 点击 CMS 恢复列表 → 栏目返回到 CMS 封面。再次点击 Dash 仍可恢复布局页。详见[状态与返回](dash-to-workspace/navigation-and-access.md#菜单状态与返回)。
- 离开前执行现有保存保护。取消或保存失败保留原表单、高亮、位置和可重试提示。

## 5. 数据、命名与部署边界

DsbShell 当前读取 `Q.dsb.slug` 与 `Q.wallpaper.slug`，并承载 DsbShellProvider、DsbProjectionProvider 和 WallpaperEditorBoundary。先保留，记录工作页和设置页首屏请求与依赖。核实主题展示、社区摘要、编辑预览和未保存状态分别消费哪些字段后，再按测量结果拆出仅配置编辑需要的加载。不得因切换侧栏丢失未保存内容，或让只读成员被迫加载受限配置。

产品文案先切到 Workspace。技术命名按职责划分，应用与公共布局使用 Workspace，配置编辑沿用 Settings，面向用户的一级 Tab 使用 Dash，业务模块保留 CMS、Analytics、Monitoring 等名称。禁止整库替换 Dash、Dsb、Dashboard。目录更名计划在同一应用上执行 `frontend/dash` → `frontend/workspace`，前置清点包名、脚本、生成路由、Dev Hub、构建与部署、Gateway、认证回跳、Community 链接、E2E 和文档。子应用、路由、两个新域名、Dev Hub 和部署链路必须一起切换。业务 GraphQL 字段和数据库按领域语义判断，不因应用更名批量替换。

完整的[发布切换手册](dash-to-workspace/cutover.md)覆盖双域、Worker、Dev Hub、认证、服务身份、CI 和回退。默认规范地址为 `ws.groupher.com`，`workspace.groupher.com` 提供长名称访问，移除 dash 域名。应用身份统一更名，Shell 组件随职责调整，现有业务 Dsb、GraphQL 和权限动作按含义保留。

## 6. 实施批次与退出条件

| 批次              | 实施范围                                                                                                                                             | 完成后可验证的结果                                                                                                                                |
| ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| P0 现状清单       | 对照 MENU、ThreadMenu、文件路由、封面、面包屑和跨应用链接。每项登记实际 URL、权限、目标视图、返回目标、测试及未决项。记录 Monitor V3 所处阶段        | 每个现有入口有归属，菜单有声明但无落点、页面无菜单和重复入口分别列出。保存布局和性能基线，验证受限字段不进入未授权 SSR 和缓存，未验证前不扩大准入 |
| P1 导航机制       | 在现有 SideMenu 接入四个 Tab、固定顶部与 Account、子路径解析和独立位置记录，落实默认入口、读取准入和离开拦截                                         | 从工作页进入设置、刷新、取消导航、回退均正确。四种 ThreadMenu 的选中、折叠和动画无回归                                                            |
| P2 菜单与页面归位 | 完成 BASIC、CMS、ANALYSIS、INTEGRATE 重组，更新文案、封面、面包屑与权限，落实两个占位、Layout 页面 Tab 和社区切换入口，按 V3 实际进度接入 Monitoring | 清单逐项通过。英文 CMS、中文内容管理。配置页与内容页直达一致，原右侧布局保持可用                                                                  |
| P3 数据与性能     | 对比工作页与配置页实际请求、SSR、首屏 Bundle，按证据调整配置加载边界                                                                                 | 只读和管理员分别通过，配置保存、预览和恢复正常。报告列出变化与理由，无收益时保留现状                                                              |
| P4 全链路切换     | 按发布手册 A～F 切换子应用、双域、路由、Dev Hub、鉴权、CI 与发布，验证部署目标及访问地址                                                             | 仅一个团队端应用，两域真实访问、本地服务与生产验证均通过。发布失败按完整版本回退                                                                  |
| 后续独立交付      | Inbox、内部讨论、My Work、Finding 联动各自立项                                                                                                       | 不以未来模块完成作为 Dash 升级的验收条件，不展示空入口                                                                                            |

### P0 剩余验证与 P1 分批验收

P0 已完成静态盘点。进入 P1 前，按[清单中的验证项](dash-to-workspace/inventory.md#p0-剩余验证)明确 SSR 与客户端授权来源，复现返回和取消行为，留存权限、布局与性能基线。未验证读取边界前不扩大成员准入。P3 只处理性能优化。外部发布依赖从 P0 登记，在 P4 切换前核实。

| 批次 | 实施内容                | 退出条件                                                                                                                                                                                                                                                                                             |
| ---- | ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| P1-A | 授权数据与默认目标      | 用服务端查询、准入和纯函数测试验证未登录、无权、单业务、仅配置及管理员的判断结果。仅配置成员的目标应为 SETTINGS，此批不要求页面可达。授权查询失败可重试，无权直达不触发受限加载                                                                                                                      |
| P1-B | 共享导航解析与栏目返回  | 把 P1-A 的判断接入四个现有栏目，验证 Doc 优先进入 Editor、无权时选择下一有效项。用纯函数与 reducer 测试覆盖来源校验、无来源返回、查询和片段恢复                                                                                                                                                      |
| P1-C | 四个 Tab 与 `/settings` | 复用 SideMenu。同批移除 `/workplace` 路由，更新常量、面包屑、封面和导航调用方，验证无旧路径活动引用和失效链接，不保留兼容跳转。仅配置成员从社区根路径实际到达 `/settings`，可进入获准配置页。具备工作和配置权限的成员可进入 Info 或 Post 布局，再切回 CMS 恢复原列表并返回栏目封面，期间不重建 Shell |
| P1-D | 导航确认与编辑保护      | 取消、加载失败、快速连点、保存失败均保持正确的表单、高亮与返回来源                                                                                                                                                                                                                                   |
| P1-E | 集成回归                | 按[验收身份](dash-to-workspace/navigation-and-access.md#部分授权验收)在浏览器验证默认目标、封面与深链。按[导航验收路径](dash-to-workspace/navigation-and-access.md#导航验收路径)验证 SSR、刷新、历史、撤权、身份隔离和布局。P2 页面归位后复测对应入口                                                |

## 7. 验收清单

按[业务场景验收指南](../infra/tooling/acceptance/scenarios.md)选择原生用例。实施时先用 `pnpm scenario:list` 核对覆盖，缺少的用户目标登记后运行 `pnpm check:scenarios`。浏览器通过 [Dev Hub](../architecture/dev-hub-local-environment.md) 使用 /home/xx 社区。每批记录提交、身份、入口、预期与实际结果。

- **导航**：依次切换四个 Tab，验证各自页面、滚动和展开状态。分别从侧栏、封面、外部深链进入同一页，对比选中项和面包屑。覆盖四个栏目、折叠状态、连续切换设置页、刷新、浏览器后退和跨社区切换。
- **布局**：对照迁移前后的社区摘要、侧栏宽度和吸顶、右侧内容宽度、面包屑、长页滚动、Doc 编辑器目录及窄屏。检查中英文选中标签、图标提示与键盘焦点。顶部控件、底部 Account 和平台入口不遮挡菜单，长菜单可滚到最后一项。
- **授权与保存**：覆盖仅内容权限、仅单一监控来源权限、配置管理员、权限被撤回。验证无权直达、未保存离开、保存失败恢复和切换社区时的状态隔离。
- **性能**：相同账号、路由、数据、构建配置下比较首屏请求、SQL、客户端初始依赖和 SSR 产物。先报告并核对可比性，再启用稳定预算。按[统一验收规范](../infra/tooling/validation.md)记录证据。

### 可复用场景与待补覆盖

[Dashboard 场景](../../scenarios/registry/dashboard.json) 已有 dashboard.initialize 的 signed-in-shell SQL 样本，以及 appearance、info、seo、docs-marker、kanban、widget-installation 的 E2E。按实际目标选择。用 `pnpm scenario:run dashboard.initialize --check sql` 核对初始化，用 `pnpm scenario:run doc.edit --check bundle` 复用编辑器构建测量。它们不能替代下列新增场景。

| 入口                              | 行为验证                                    | 性能证据                                     |
| --------------------------------- | ------------------------------------------- | -------------------------------------------- |
| 根路径、Overview                  | 无权、仅配置、单业务、管理员四种入口        | SSR 字段、初始化 SQL 和请求次数              |
| CMS → Post 内容 → 栏目设置 → 返回 | 同主路径切换、切回 CMS 再返回封面、取消导航 | 列表重复查询、跨视图重复加载、首屏 JS        |
| Doc 编辑、Wallpaper               | 带 docId 直达、保存失败、放弃离开           | 编辑器异步依赖、主题编辑请求是否进入无关页面 |
| Logs 与 V3 实际入口               | 单来源可见、无权深链、来源失败隔离          | 按来源分列请求、SQL、耗时及返回规模          |
| Dash 与新域名                     | 配置保存、双域登录、导入和注销              | 静态资源主机、跳转次数与服务端产物           |

新增用例随对应实施批次登记到场景清单，先生成可比报告，不为文档提案注册空用例。每项记录基准与候选提交、账号权限、夹具、冷暖缓存、原生命令、结果和证据路径。
