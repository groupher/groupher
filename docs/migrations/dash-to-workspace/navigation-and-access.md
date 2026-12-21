# Workspace 导航与准入合同

[迁移总览](../dash-to-workspace.md) · [逐页清单](inventory.md) · [发布切换](cutover.md)

以下为 P1、P2 的目标行为。路径省略社区前缀。复用现有 Shell 和菜单动画，只有一个 SideMenu。

## 授权数据获取与消费

当前[社区父路由](../../../frontend/workspace/src/routes/$community/route.tsx#L19)在 beforeLoad 固定跳转，loader 调用 loadCommunity 并缓存 Community、Dashboard 和 Wallpaper。[useGate](../../../frontend/core/hooks/useGate/index.ts#L98) 在客户端依赖账号和浏览器查询，无法直接供 SSR 或路由加载前使用。

P0 先核实从社区 slug 取得 ref 的最小查询、现有 [Passport 查询](../../../frontend/core/schemas/pages/passport.ts)能否在服务端按当前会话调用，以及各页真实的读取条件。未确认前不假设需要新增 GraphQL 字段或 Workspace 角色。P1-A 按以下顺序接入。

1. **确定身份和社区**。SSR 使用当前请求的会话，客户端导航使用当前账号上下文。只读取定位社区和判断准入所需的最少字段，不能为了取得 ref 先加载受限配置。
2. **取得授权事实**。在受限加载前的 beforeLoad 阶段，按需取得 currentGlobalPassport 和 currentCommunityGateFacts。复用 Gate 的作用域、依赖动作及栏目规则。路由、菜单与默认目标消费同一份结果，后端对具体资源和操作独立授权。
3. **复用与隔离**。SSR 的 Query 缓存按请求隔离，客户端只复用与账号、社区、demo/live 一致且仍有效的必要结果。直达后检查首屏无多余授权请求、无越权菜单闪烁。受限字段不得出现在无权用户的 HTML、脱水数据或缓存中。
4. **重新校验**。切换账号、社区或模式时丢弃旧上下文。授权失效后再次导航须重新获取，收到撤权信号或服务端拒绝时立即使相关结果失效，清理失权页面的数据和返回来源，忽略旧请求的迟到响应。查询失败允许重试，不能沿用旧授权放行。

### 身份切换与缓存隔离

切换账号、社区、demo/live 或发生撤权时，只允许复用当前上下文仍有权读取的数据。P0 记录[当前缓存与加载依赖](inventory.md#缓存与加载依赖)的实测结果，P1 按证据选择失效范围，不预设清空整个 QueryClient 或所有路由缓存。

**同一地址切换身份**。在同一标签页用有权的账号 A 访问 `/home/doc/editor?docId=<文档 ID>`，打开一篇 B 无权读取的文档。退出 A，登录 B，立即重访相同 URL。分别覆盖 A 的请求已完成和在 B 登录后才返回两种时序。记录切换过程、首帧及加载完成后的结果。

| 检查对象           | 通过条件                                                                  |
| ------------------ | ------------------------------------------------------------------------- |
| TanStack Router    | 直达、预加载和历史返回均按 B 的权限判断，不能复用 A 的受限 loader 结果    |
| TanStack Query     | Passport 与社区授权属于 B，业务查询不会向 B 提供 A 的受限内容、配置或摘要 |
| Shell 与业务 Store | 不短暂显示 A 的标题、正文、编辑状态或返回来源。B 看到对应的拒绝状态       |
| 未完成的请求       | A 的迟到响应不能恢复旧页面、写入 B 的数据或覆盖拒绝结果                   |

对社区切换、模式变化和同账号撤权复用以上检查，按新上下文的实际权限判断预期。同步比较 SSR 返回、脱水字段和客户端画面，避免仅检查最终页面。

## 默认入口与授权

[站点根](../../../frontend/workspace/src/routes/index.tsx) 先确定社区。[社区父路由](../../../frontend/workspace/src/routes/$community/route.tsx) 的 beforeLoad 与[社区 index](../../../frontend/workspace/src/routes/$community/index.tsx) 也写死了 overview。三处统一调用入口选择逻辑，避免先跳到无权页再纠正。区分根路径、聚合入口、显式深链和返回操作。

1. 等待身份和当前社区授权结果。未登录进入认证，加载中不渲染管理菜单。失败显示可重试错误，禁止当作空权限。
2. 社区根路径优先 Home → Overview，再按 Home、CMS、Insights 的菜单顺序取首个有权业务页，最后尝试有授权子项的 /settings。都不可用时显示无权状态。无有效子页的 Tab 隐藏。Favorites 空状态和未实现的导入导出动作不参与权限推导或默认选择。
3. CMS、栏目、栏目设置、Settings、集成分组及封面卡片均按菜单顺序筛选已实现且有读取权限的子页。独立封面（如 `/cms`、`/settings`）保留自身地址，只展示有效子项。需要默认跳转时取首个有效子页，不能写死 content 或 editor。没有有效子项时隐藏入口，直达空分组拒绝访问。例如仅有 Doc 导入权限时，若实际权限允许独立导入，`/doc` 进入 `/doc/import`，直达 `/doc/editor` 仍拒绝。
4. 显式深链无权直接显示拒绝，不静默改到其他页。社区外平台页单独判断。无效地址走原路由错误处理。
5. 在受限 loader、预取和服务端函数执行前完成必要检查。父子 loader 可能并发，不能依赖父组件渲染、菜单隐藏或子组件挂载后拦截。后端每次读写都按实际资源执行准入。撤权后清除不再可见的缓存、摘要与返回目标。

### 权限矩阵

复用 Gate、Passport 和业务入口，从可访问页面推导分组。无需新增 Workspace 角色或租户。[动作清单](../../../packages/contracts/src/gate.generated.ts) 中的动作是核验锚点，不代表已证实所有页面都执行了该检查。缺少明确读准入时，先查服务端调用及有效授权，未确认前不扩大开放范围。写权限不能代替读权限。

| 页面族                                                    | 读与展示                                                                                               | 操作与负向用例                                                                                                                                     |
| --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| Home → Overview、CMS 和 Settings 封面                     | Overview 的概览数据逐项核权。聚合页仅列授权子项                                                        | 只有设置权限时不请求概览，空组和无权快捷入口不可见                                                                                                 |
| Post、Changelog、Doc、Tags、Assets、Broadcast             | 分别核对管理列表、详情、草稿、历史和资源权限。公开可读不自动获得后台权限                               | 回收站核对 COMMUNITY_ARTICLE_TRASH_READ，Docs 导入核对 DOC_IMPORT，标签和公告写入按实际操作独立判定                                                |
| Kanban / Ticket                                           | 内部详情核对 TICKET_READ_INTERNAL                                                                      | 分配、变更状态、关联来源分别核对 TICKET_ASSIGN、TICKET_TRANSITION、TICKET_LINK_SOURCE。公开访问者不可见内部字段                                    |
| 社区切换器、Account                                       | Communities 按当前账号可访问范围读取，个人菜单仅展示本人信息                                           | 切换前检查未保存编辑，切换后重新核权，个人偏好不写入社区设置                                                                                       |
| Home → Alert wall（Review、Queue）、Settings → Review bot | REVIEW_READ 与配置权限分开                                                                             | REVIEW_DECIDE、REVIEW_CONFIGURE 分开。平台对应 REVIEW_PLATFORM_* 不下放                                                                            |
| Analytics、Monitoring                                     | 分析核对 ANALYSIS_WEB_READ。日志、MCP、API 分别核对 LOGGER_READ、MCP_COMMUNITY_READ、API_OBSERVER_READ | 单来源成员只发该来源请求。用户过滤另查 LOGGER_USER_READ                                                                                            |
| Settings                                                  | General、Customize、Team、Moderation、Integrations 五组分别过滤。管理员名单和凭据读取要查实际授权      | 分别复核 COMMUNITY_UPDATE、DASHBOARD_THEME_UPDATE、DASHBOARD_RSS_UPDATE、THREAD_SET、ADMIN_PERMISSIONS_UPDATE 等。仅编辑内容不能配置，凭据读写另验 |
| 平台与代理                                                | 平台 MCP、审核页独立于社区。代理按用户、目标社区和服务身份校验                                         | 直接请求 GraphQL、导入与发布也要通过各自服务端检查，不继承菜单可见性                                                                               |

### 部分授权验收

P0 核实下列组合的真实读取条件。若某项无法独立授权，记录依赖动作和最接近的有效组合，按真实权限注明预期。P1-E 在浏览器覆盖已接入的入口，P2 逐页归位时复测侧栏、[CMS 封面](../../../frontend/workspace/src/routes/$community/cms.tsx)、Settings 封面、快捷入口和直接访问。

| 验收身份           | CMS                | Settings         | 社区根路径与关键断言                                                                                                                  |
| ------------------ | ------------------ | ---------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| 完整管理员         | 全部已开放工作项   | 全部已开放配置项 | 进入 Home → Overview，Doc 默认进入 Editor                                                                                             |
| 仅社区审核读取     | 隐藏               | 隐藏             | Home → Alert wall，拒绝审核配置与平台审核页                                                                                           |
| 仅日志读取         | 隐藏               | 隐藏             | Insights → Monitoring，仅请求有权的日志来源                                                                                           |
| 仅 Post 内容       | 仅 Post 有效工作项 | 隐藏，直达拒绝   | 进入首个有权工作页。拒绝访问 `/post/layout`，不加载受限编辑数据，不允许修改布局。公开展示所需的 `postLayout` 等字段按现有读取合同处理 |
| 仅 Doc 导入        | 仅 Doc 导入        | 隐藏，直达拒绝   | Doc 入口到 Import，显式访问 Editor 拒绝                                                                                               |
| 仅 Post Layout     | 隐藏，直达拒绝     | 仅 Post 布局配置 | 进入 `/settings`，允许 `/post/layout`，拒绝 `/post/content` 和 `/cms`                                                                 |
| 已登录但无管理权限 | 隐藏，直达拒绝     | 隐藏，直达拒绝   | 显示无权状态，不请求受限数据                                                                                                          |

每种身份都检查空分组是否隐藏、封面与菜单目标是否一致、无权深链是否在受限加载前被拒绝。

## 导航解析

TanStack 文件路由负责 URL、参数、loader 和页面生命周期。现有 MENU 与 ThreadMenu 负责分组、顺序、归属、展示及快捷入口。[104 条静态清单](inventory.md)用于覆盖率核对和测试，不复制成运行时路由表，也不新增全局导航 Store。

共享纯函数接收最终匹配路径、菜单配置和授权结果，输出菜单视图、分组、选中项与子项、面包屑及默认返回目标。侧栏、封面和面包屑消费同一结果。先解析重定向终点，再匹配具体页面。例如 `/post/content` 选中 POST，`/post/layout` 选中 Settings → Customize → Layout 的 Posts 页面 Tab。

## 菜单状态与返回

[SideMenu](../../../frontend/core/unit/DsbThread/SideMenu/index.tsx) 当前按 mainTab 解析，syncRoute 只保留当前视图的返回记录。目标以最终确认的叶子路由决定 Tab、分组和高亮。临时预选只用于动画。社区切换器和个人 Account 独立于四个 Tab，不覆盖工作位置。

**位置记录**。在当前浏览器标签页的社区 Shell 内，按账号、社区、demo/live 隔离。每个 Tab 分别记录上次成功访问的地址、分组展开状态和侧栏滚动位置。只保存已确认的导航结果。切换 Tab 时同时切换侧栏和右侧内容，待菜单渲染后恢复滚动。顶部社区、搜索、Tab 与底部 Account 保持固定。

**目标选择**。点击 Tab 先校验记录的同源、社区、实际路由归属和当前权限。无记录或记录失效时，Home 优先 Overview，CMS 和 Settings 分别进入有权的 `/cms`、`/settings` 封面，Insights 优先 Analytics → Overview。首选不可用时取本 Tab 首个有效子页。显式链接、登录回跳、刷新和浏览器历史始终按实际 URL 解析。刷新不要求恢复其他 Tab 的内存记录。

**栏目返回**。只有 CMS 的四个 ThreadMenu 保留栏目来源，独立于 Tab 记录。栏目设置快捷动作直达 Settings → Customize → Layout 对应栏目，无权或未实现时隐藏。Settings 的 Customize 和 Integrations 平铺，切换区域直接使用顶部 Tab。栏目返回时校验来源，拒绝外站、跨社区、失权、无效及循环目标。无有效来源优先回 CMS 封面，再尝试本社区其他有权入口，无目标时隐藏返回动作。

| 动作                              | 提交后的状态                                                 | 失败或边界                         |
| --------------------------------- | ------------------------------------------------------------ | ---------------------------------- |
| CMS 封面 → Post 内容 → Post 布局  | CMS 记住列表，栏目保留封面来源，Settings 选中 Layout → Posts | 取消、加载或保存失败不写入新记录   |
| 布局 → 主题 → 点击 CMS → 栏目返回 | 恢复 Post 列表，再回 CMS 封面。再次点击 Settings 恢复主题    | 读取 Tab 位置不消费其他 Tab 的记录 |
| POST → DOC                        | 按本次进入 DOC 的有效来源记录，清理旧栏目来源                | 不恢复上次 DOC 遗留的返回目标      |
| 直达、前进后退、快速连点          | 最后确认的路由决定高亮和所属 Tab 的记录                      | 迟到请求不得覆盖新选择             |
| 切换社区、账号、demo/live 或撤权  | 身份或范围变更时清空位置与栏目来源，撤权时剔除失效记录       | 原上下文的请求不得恢复旧高亮或数据 |

[查询参数](../../../frontend/workspace/src/utils/route-search.ts) 中 lang、mode 按 Shell 规则保留。docId 只回 Doc 编辑页，Logs 使用自己的筛选校验器，Ticket 的 id 属于路径。进入设置只传目标允许的参数，不直接沿用 Group 的 preserveSearch。从记录、解析到实际跳转均保留来源的合法路径、查询和片段，分页、筛选、临时选中只保证现有 URL 或 Store 能恢复的部分，不新增通用状态存储。

## 当前编辑的离开保护

仅验证新环境内的操作。复用[返回钩子](../../../frontend/core/unit/DsbThread/SideMenu/beforeBack.ts)、[Wallpaper 路由](../../../frontend/workspace/src/routes/$community/appearance/wallpaper.tsx) 的 blocker 和各编辑器自己的确认机制。统一出口检查顺序，避免一次导航弹出两次确认。

- Tab 切换、账号及社区切换、栏目返回、普通链接、浏览器后退均验证允许、取消和保存失败。取消时原表单、URL、侧栏及返回记录不变。保存失败保留重试入口，不能仅凭 PendingSaveNotice 放行。
- 刷新或关闭按页面现有 beforeunload 能力验收。分别覆盖 Wallpaper、Doc 正文、发布队列抽屉和全局配置保存。无编辑状态不阻挡。
- 先补[菜单事件](../../../frontend/core/unit/DsbThread/SideMenu/navigation.test.ts)和[返回钩子](../../../frontend/core/unit/DsbThread/SideMenu/beforeBack.test.ts)测试，再验证真实路由、直接刷新、权限撤回和连续点击。失败记录预期与实际 URL、选中项、返回地址和请求列表。

## 导航验收路径

用有相应权限的账号在 home 社区执行以下路径，再用最小授权账号检查无权链接、空分组及默认目标。

1. `/home/cms` → `/home/post/content` → `/home/settings` → `/home/info` → 点击 CMS 恢复列表 → 栏目返回封面 → 点击 Settings 恢复 Info。
2. `/home/post/content` → `/home/post/layout` → 点击 CMS。检查同一 post 前缀下 CMS → Settings → CMS 的切换和右侧 Posts 布局选中状态。
3. Home → Alert wall、CMS → Docs、Insights → Trends、Settings → Header 依次访问，再倒序切换。核对页面、合法查询、展开和滚动位置。确认 Header 与 Footer 可分别编辑链接。
4. 检查 Favorites 空状态、Import & Export 的 Docs 入口与栏目内导入是否进入同一流程。未实现动作不可提交，不为无权成员提供导入入口。社区列表从左上角可达，Account 固定在底部。

分别补测带查询和片段的来源、刷新或新标签直达、浏览器前进后退、取消离开、保存失败、权限撤回及切换账号或模式。比较 SSR 与客户端导航的请求和可见数据。
