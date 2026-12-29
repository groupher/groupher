# Workspace 迁移执行记录

当前第四个 Tab 名为 Dash（设置）。迁移标题中的 Dash 指原团队端应用，现名为 Workspace。下方历史验收中的 Settings 指同一社区入口，路由和场景 ID 保持不变。

## 启动阶段（历史记录）

- 实施分支 `dude/dash-to-workspace`，初始 dev 为 `5996cf69de69fd2d0a3c3b75bf81c2c7ed933447`，包含 Monitor V3 PR #659。
- 原始 repo 为 dev 的 `7a67c7ab1`，存在独立文档改动；目标 worktree 基于 origin/dev 创建，由当前会话关联。
- P0 重新计算文件路由（107 条 createFileRoute 声明），V3 新增四个 Monitoring 页面并移除旧 Logs。已同步原始迁移文档及索引。
- P1/P2 菜单、设置、权限及页面归位并行实施。
- P3 权限与性能尚待集成实测。
- P4 应用身份、基础设施、服务身份、Auth 与 Import 并行实施。
- 依赖准备：使用独立的 Node 26.15.1、pnpm 12.25.1 工具链与 Bun；pnpm 离线 frozen install 成功。Monitor worktree 的 Mix lock 与目标一致，克隆 deps 和 _build 至本 worktree，后续须正常执行编译。
- 共享运行环境尚未切换。浏览器、SQL、生产构建及 Worker 验收待实施，暂未登记为通过。

## 集成进展

- P1/P2：已把 MAIN、SETTINGS 和栏目菜单收敛在原有 SideMenu 中，按已确认的叶子路由解析选中与返回来源。移除 14 个标题占位页，当前 93 条文件路由声明；旧 workplace 封面退出，Settings 为唯一入口。原 Monitor V3 路由与来源查询保持。
- P3：路由准入由服务端会话和 Passport 决定；WorkspaceAdmission 合并原 SessionState 读取，非 root 追加社区 Gate Facts 后才进入业务 Loader。公开 Community 配置投影继续复用，编辑专用 Wallpaper/Doc 读取核对独立准入。已将初始化 SQL 场景切换到实际三项请求 `workspace.initialize/signed-in-shell`。
- P4：完成应用目录、包名、路由生成、域名、Dev Hub/Gateway、Worker 和服务身份迁移。首次 frozen 离线重装缺少 pnpm 元数据，使用已授权联网安装并通过 supply-chain policy 检查。锁文件仅更名 importer。
- 原主工作区仍运行 Dev Gateway、Auth、Landing、Phoenix、Assets Hub、MCP；未交接。目标 checkout 独立注册环境，独立 dev/test 数据库均执行 890 migrations。目标初次 Phoenix 启动超出健康等待，待自然完成编译后同一链路重试通过，未启动替代监听。
- 首轮生产构建 Workspace、Community、Landing 均成功。Workspace Worker prebuilt dry-run 通过并显示生产双域及 workspace-import-production 客户端 ID。生产未发布。新增长域名 Worker-first assets 设置后须按最终代码复验。
- 自动化首轮 Core/Workspace Vitest 356 文件、1613 测试全部通过（124.31 秒），后续权限与缓存修复仍需对应复验。Core、Workspace、Community、Landing 类型检查已通过各阶段验证；最终一致性检查待收敛。
- Icons 严格扫描 1536 引用、0 违规；相关工具测试 29/29。初轮全套 docs:check 通过；后续新增规则关联文档需复验。
- 真实隔离域名：`ws.groupher-groupher-de6345bb.localhost` 与 `workspace.groupher-groupher-de6345bb.localhost`。初轮实测长域名导航 GET/HEAD 308，GraphQL、API、服务器函数、健康、静态资源和 POST 均按预期拒绝。发现开发 Vite 内部路径直接命中 middleware，已添加共享规范化检查，待复测。
- P3 对照资料：Monitor V3 PR #659 最终 head `8fed853c` 在 GitHub Actions run 50641164855 的 SQL、Bundle、summary 原始产物保存在本地 `.playwright/workspace/baseline-ci/`。该 head 与初始 merge 基线是同一次合入的功能版本。CI Linux x64 与本地 macOS arm64 不作耗时严格预算比较；保留 SQL 次数和产物字节供定性对照。

## 性能与浏览器阶段证据

- Monitor V3 合入前 CI 样本：Community、SessionState 为 7、4 条 SQL。当前 Workspace 用相同公开配置选集并增加路由准入，专用 SQL 场景通过（1/1）：WorkspaceAdmission 9 条、CurrentCommunityGateFacts 5 条、Community 6 条（共 20 条）。独立身份的安全查询不可省略；已复用同一会话字段避免额外 SessionState。Linux CI 与本机 macOS 的排队和耗时不可直接作严格预算结论。
- 隔离长域名开发静态内部路径（/@vite/client、/@react-refresh）最终实测 404，规范域名 200。
- Workspace 管理员真实登录和 Home 已打开；真实 CMS → Posts → 栏目设置 → SEO → 返回原 Post URL → 返回 CMS → 历史前进后退的原生 E2E 已通过。其他浏览器与功能检查继续执行。

## 独立 Review 修复

- Import-only 成员原栏目聚合可能落在 Doc Cover；改为独立配置权限判断，只有 Import 权限时直接选择 `/doc/import`。
- 用户切换时，Passport 查询使用请求级 expected-account header 与 AbortSignal；Review、Tickets、Docs、Trash、Assets 等受限资源使用账号作用域缓存，受保护 SSR loader 更新为当前身份对应的请求。
- 长名称生产 Worker-first 资产合同、开发 Vite 内部路由的规范化，以及首次正式切换的生产发布门禁已进入代码。启用自动发布的仓库变量仅由生产切换操作设置；本次没有写入外部变量。
- 页头公开 Community 与 Apply 快捷链接已改为相应的独立宿主地址。实际隔离 Workspace 的 Docs 截图中已验证 Feedback、Docs 指向同一隔离环境的公共站点。
- 真实 Monitor 原生场景 10/10 通过（包含九个继承场景及新增 Settings 返回恢复筛选）。测试覆盖 Overview、独立来源、请求与证据、权限拒绝、平台边界、中文暗色窄屏和状态恢复。
- 真实资产上传：浏览器发起 GraphQL intent、Assets Hub HTTPS presign、实际本地存储 PUT、finalize 均为 200。修正隔离环境的上传签名返回 HTTPS 规范源。
- 独立 Review 残留审计：旧活动身份命中只剩下历史证据、图标素材来源，以及验证旧入口失效的负向测试。配置领域 Dashboard、Dsb、GraphQL 字段、数据库及现有 Gate Action 保留其实际业务含义。第三方 Cloudflare Dashboard URL 和 SVG 描边术语也保留。

## 真实集成结果

- Workspace 真实浏览器原生场景通过：CMS → Post → Channel Settings → SEO → 返回原 Post URL → 返回 CMS → 浏览器历史；主题发布、权限拒绝、未保存取消；Docs Marker、Info 管理员读回、Kanban 公开读回、SEO 客户端和访问者 OG 读回、Widget 安装与轮换。个别首次执行在本机资源竞争中未完成 fixture 或抢在 hydration 前点击，重新核对运行状态、使用同一原生 seed CLI 与真实菜单交互后通过。
- 真实 Import：owner / 独立有 doc.import 权限的 other 均正常登录；根级 VitePress 预览 6 页并 READY，other 的 GET、Apply 和 Cancel 均为 404；owner Apply 返回 202 后任务 COMPLETED、失败项为零，DocsWorkspaceTree 读回精确首个导入文档 ID。独立 Preview Cancel 200，之后读取 404。实际 DOCX 上传转换返回 200，Asset readback 为 ACTIVE。
- 实际问题修复：VitePress 仓库根使用规范 `.` 并校验相对路径；Phoenix BodyBag thumbnail 在传输边界按 Json scalar 字符串编码，批大小检查复用同一编码，避免真实导入失败。Import 单元测试 169 通过、1 个既有 skip，app/worker 类型检查通过。
- 标签页面真实浏览器复现 Chrome renderer 无界增长及崩溃。原因是查询 pending 时每次渲染创建空 tag groups，拖动草稿同步 effect 持续 setState。改用稳定空数组，新增回归；11/11 标签相关测试通过。真实 Tags 页面返回 200、显示 Tag management，账号菜单登出后刷新明确进入 Sign in required，无 JS pageerror。
- 长名称实际浏览器直达带 day 与 #evidence 的 Monitor API 页，最终规范主机保持合法查询及片段。独立上下文下 Assets、Review、Review Queue、Analytics、Trend、API tokens、Integrations 和 Home 均返回 200 并渲染实际页面。
- 浏览器证据保存在本地 `.playwright/workspace/browser/`，Monitor 专项截图在其 `monitor/` 子目录。运行日志及测试原生结果均保存在本地验收目录。不提交截图、会话数据或其他私有证据。

## 最终构建与性能对照

同一 Bundle 场景合同下的 Monitor V3 CI 候选产物（Linux x64）与当前 Workspace 生产构建（macOS arm64）如下。当前原生 Bundle 计划通过，三项样本完整，报告耗时 65.885 秒。

| 样本                  | 首屏 JS gzip（KB）基线 → 当前 | Server JS gzip（KB）基线 → 当前 | 初始 Dash/Workspace 模块数 |
| --------------------- | ----------------------------: | ------------------------------: | -------------------------: |
| Doc Editor            |           1244.194 → 1246.723 |             2264.317 → 2272.391 |                  360 → 352 |
| Community Post Detail |             381.134 → 381.860 |             1308.258 → 1308.935 |                      1 → 1 |
| Landing Home          |             289.412 → 289.682 |                               — |                      1 → 1 |

Landing 预渲染 HTML gzip 为 80.911 → 80.870 KB，Doc Editor 初始编辑器模块仍为 6，Community Post Detail 与 Landing Home 仍为 0。配置编辑模块仍由对应页面载入，Doc Editor 初始模块范围减少。原有 Bundle 样本键 `dash.doc.editor` 保持用于历史对照，实际构建目标为 workspace。报告位于 `.playwright/scenarios/runs/ba7c0c57de1b-1797788230085/bundle/report.json`。

Workspace 初始化 SQL 原生报告位于 `.playwright/scenarios/runs/791f8b18e133-1797781153155/sql/report.json`。基线 2 个 GraphQL 操作，查询耗时合计 7.675 ms；当前 3 个 GraphQL 操作（准入、社区策略事实、公共社区投影），查询耗时合计 31.244 ms。跨环境耗时、排队和缓存状态存在差异，本次不启用严格延迟预算。现有原生场景只对 Workspace 初始化提供 SQL 样本，对 Doc Editor 提供 Workspace Bundle 样本。其他业务页通过真实 SSR 直达、导航和原生 E2E 核对，缺少同版本同环境逐页面 SSR payload、SQL 和客户端依赖传输基线，不能据此声称逐页性能均无回归。

最终 Workspace、Community、Landing 生产构建通过。最终 prebuilt Worker dry-run 通过，实际配置绑定 `WORKSPACE_ASSETS`、`workspace-import-production`，规范短域和长域由 Worker-first 合同处理；无生产变更。Dry-run 日志位于 `.playwright/workspace/worker-dry-run-verified.log`。

### 当前页面 Bundle 静态闭包补测

在同一生产构建图上复用原生 `measureBundle` 算法补测以下 Workspace 路由。数字为静态入口及路由依赖闭包，异步候选数表示初始闭包之外的直接动态入口。它与真实浏览器网络传输量口径不同。

| 页面                | 首屏 JS gzip（KB） | Server JS gzip（KB） | 初始编辑器模块 | 异步候选数 |
| ------------------- | -----------------: | -------------------: | -------------: | ---------: |
| Home                |            338.659 |             1246.244 |              0 |         88 |
| Post Content        |            484.923 |             1501.923 |              0 |         87 |
| Doc Editor          |           1246.723 |             2272.391 |              6 |         93 |
| Settings            |            341.117 |             1248.118 |              0 |         88 |
| Appearance          |            417.893 |             1370.783 |              0 |         88 |
| Appearance Theme    |            418.963 |             1376.104 |              0 |         88 |
| Analytics           |            339.333 |             1247.005 |              0 |         88 |
| Monitoring Overview |            358.844 |             1276.812 |              0 |         88 |
| Monitoring Logs     |            410.772 |             1354.096 |              0 |         89 |
| Monitoring MCP      |            410.778 |             1354.102 |              0 |         89 |
| Monitoring API      |            412.896 |             1358.175 |              0 |         89 |

所有页面均包含 Wallpaper schema 和轻量 `WallpaperEditorBoundary`，其余 Wallpaper 编辑器模块未进入所测初始闭包。Doc Editor 是上述页面中唯一包含富文本编辑器模块的入口。补测使用真实生产构建图，完整结果保存在 `.playwright/workspace/page-bundle-candidate.json`；除已登记的 Doc Editor 样本之外，Monitor V3 CI 原始报告没有其他 Workspace 路由的重构前闭包，故仅记录当前值。

## 后端完整复验

- 首轮全量 3645/3646 通过（558.6 秒），Monitor retained Command 测试在高负载下使用固定 `now + 1` 截止点，后写入事件落在截止窗口之外。改为依据各 fixture 的实际 `inserted_at` 构造单调截止点，原业务断言保持。新鲜测试库定向复验通过。
- 第二轮全量 3643/3646 通过（689.4 秒），三个 ViewTracker 真实数据库锁用例同时受到共享 PostgreSQL `53300 too_many_connections` 影响。全新隔离库标准池复验再次出现同样连接错误。保持原库归属校验和测试行为，第三次定向复验仅在测试进程内设 Repo pool size 为 6，4/4 通过（1.9 秒）。
- 最终使用重新创建并迁移的本 worktree test 库、同样的进程级连接池以及 ExUnit `--max-cases 4`，实际执行全部原有测试。**3646 通过、0 失败、45 跳过、56 排除**，耗时 492.4 秒（命令墙钟 8m21.8s）。没有修改生产池、数据库服务器配置或其他 worktree；原有断言和排除配置保持。完整日志 `.playwright/workspace/backend-full-clean-final.log`。
- Router 单版本校验发现 baseline 脚本仍固定 `1.170.44`，仓库所有应用及锁文件已统一 `1.170.46`。同步校验与解析用例后通过，实际依赖版本未改变。
- 最终 GraphQL complexity 合同通过、场景 registry 检查通过、图标严格扫描 1538 引用且 0 违规，原生 docs:check 与更新后的文档覆盖检查通过。Workspace lint 和格式检查通过；完整暂存前端质量检查仅报告非阻塞 lint warnings，未修改其他文件。

## 前端最终检查

- Core/Workspace 最终 Vitest 全绿：360 个文件、1632 个测试，75.88 秒。
- 全仓 `pnpm type-check` 初次在 Apply ReviewerShell 的 typed mock 检出 Gate 新字段缺失；补齐 mock 后原有三个测试全部通过，最终全仓 23 项 TypeScript 检查全部通过。
- 最终生产构建后重新采集三个原生 Bundle 样本以及十一项辅助页面闭包；最终 Worker prebuilt dry-run 通过。

### 当前真实 SSR 页面补测

在目标 worktree 隔离 Dev Hub 的规范 HTTPS 域名下，以新授权的 home Lord 账号分别创建独立浏览器 context 直达各页面。11 项均返回 HTTP 200、达到 network idle，且未报告 JavaScript pageerror 或浏览器 Server Function 请求。下表记录实际 SSR HTML 响应体字节数（解压后，开发环境）及浏览器首屏 GraphQL POST 数量；SSR 内部 GraphQL/SQL 不出现在该浏览器请求计数中。

| 页面                | SSR HTML（bytes） | 浏览器 GraphQL POST |
| ------------------- | ----------------: | ------------------: |
| Home                |            328699 |                   1 |
| Post Content        |            367943 |                   2 |
| Doc Editor          |            325018 |                   2 |
| Settings            |            372387 |                   0 |
| Appearance          |            391160 |                   0 |
| Appearance Theme    |            356421 |                   0 |
| Analytics           |            326666 |                   0 |
| Monitoring Overview |            328733 |                   3 |
| Monitoring Logs     |            343218 |                   2 |
| Monitoring MCP      |            343212 |                   2 |
| Monitoring API      |            343212 |                   2 |

SSR HTML 包含应用标记、样式及序列化数据，未单独归因脱水脚本大小。浏览器 GraphQL 请求统计为导航至 network idle 的实测次数，不等同于后台 SSR 内部操作。原始脱敏结果见 `.playwright/workspace/page-ssr-candidate.json`。该补测没有同环境旧版本 HTML 基线，报告现值与既有初始化 SQL、生产 Bundle 对照并用。

## 测试资源与交付状态

- 两轮主浏览器 fixture `workspace-local-verify`、`workspace-ssr-metrics` 均已关闭会话。最终在隔离 Phoenix 恢复健康后，按各 run 的 cleanup preview 核对仅包含本轮的管理员授权，并实际执行 cleanup，均返回 `cleaned`、`errors: []`、`admins: 0`。账号、内容、审计记录依照 fixture 工具合同保留。早期 `workspace-local-verify` 的预览 HTTP 500 与最终复验结果分开记录，已恢复并成功处理。
- 目标 Hub 已关闭，登记的独立 dev/test 数据库保留用于后续开发。复验原主 Hub 的六项服务 Dev Gateway、Auth、Landing、Phoenix、Assets Hub、MCP 均运行，六个 PID 与此前快照完全一致。没有发生主运行环境交接。
- 现有固定端口 Auth V1 mock 浏览器 runner 会明确拒绝 linked checkout；其准入与配置单元测试通过。真实隔离 Workspace 完成登录、受限访问、刷新、域名规范化与登出验收。默认本地域名合同由配置及测试核对，实际浏览器使用本 worktree 的隔离派生域名。
- 产品环境外部发布尚待单独授权操作。需协调两个 Workspace DNS/TLS 和 Worker 自定义域、Auth 服务客户端凭据与受众、Phoenix/CORS、Import、Assets Hub、Community/Landing 及 Status；手动切换验证后设置 `WORKSPACE_PRODUCTION_ENABLED=true` 恢复自动发布，见[切换手册](cutover.md)。本次没有 push、创建 PR、合并或执行生产操作。

本地实施提交 `b8b238be4`（`feat(fe/be): migrate Dash to Workspace`）已完成。提交前的 query invalidation、后端 context、resolver、业务返回形状、格式、lint、Core/Landing/Dev Hub/Auth/Gateway/Import type-check 及 commitlint hooks 全部通过。实施提交路径集合与预先暂存审计一致。

## 规划入口补充

根据后续产品要求，在 Workspace 主菜单补齐 Inbox、Mentions、My Work、Internal Discussions、Customers、Feedback Insights、AI Agent、Automation 八个规划入口和对应占位页。每个入口可直达并使用现有 Portal、侧栏选中、语言、准入和 Settings 返回合同。未授权账号仍受 Workspace 准入保护，规划页面不改变默认入口、不发起业务查询。原来移除的栏目配置占位页不属于这次补充。

### 壁纸容器回归修复

Workspace 的 `METRIC.WORKSPACE` 会生成 `container-workspace` 与 `container-workspace-wrapper`，原先迁移遗漏了对应 Tailwind utility 和 safelist，导致内容背景覆盖全屏。同步更名容器 utility、宽度 token 与静态引用后，在真实 1920×1080 浏览器验证 Inbox、CMS、Monitoring API、Wallpaper Editor 的内容容器均为 1400px 居中，已发布的本地壁纸图片均成功加载。

## 四 Tab 导航方案复核（基线 `27132a13b`）

- Home、CMS、Insights、Settings 使用同一 Workspace Shell。社区切换由 All communities 进入目标社区根路径，按授权选择目标。Account 位于侧栏底部。搜索支持已获准的菜单入口。
- Home 的 Alert Wall 与 CMS 工作范围分开。Insights 的 History 提供真实 Activity 列表，复用已有 `audit.read` 和社区活动流。Settings 中 Customize、Integrations 平铺，General、Posts、Kanban、Changelog、Docs 的 Layout 页面直接切换。Favorites 提供空状态，Import & Export 复用 Docs 导入。原先未实现的标题路由和 appearance 转发已清理。
- 导航会话属于当前账号、社区和模式；保存最后确认的 Tab URL、栏目来源、分组和滚动位置。切换 Wallpaper 编辑边界仍保留记录，栏目折叠的紧凑图标栏仍可切换 Tab。
- 原 Dashboard 主容器与壁纸渲染样式保持不动。真实浏览器 1920×1080 验证容器最大宽度 1400px、侧栏 160px、两侧壁纸正常。520px 高视口下，Settings 菜单离开和返回的 scrollTop 都为 225，Account 固定于底部。页面滚动 900px 时顶部社区切换仍在视口。
- 真实 Chrome 通过四 Tab 的页面恢复、Post 栏目返回、Wallpaper 页面切换和折叠/展开恢复。主题草稿取消离开保留原 URL 和选中态，确认放弃后恢复原主题。Activity 通过现有 GraphQL 读取 20 条事件，无浏览器脚本错误。
- 完整前端 Vitest 最后一轮通过 400 文件、1912 用例，导航与准入的最后定向复验通过 57 用例。业务场景 `workspace.cms.settings-return`、`workspace.navigation.permissions`、`monitor.settings-return`、`monitor.permissions`、`workspace.activity.read`、`monitor.narrow-locale` 均通过真实浏览器场景。仅主题权限身份从 All communities 进入授权默认 Settings，无权 Post 深链被拒绝。初次启动中的 Portless 1.5 秒 DNS/TLS 探针超时，经 `pnpm portless:sync` 恢复，之后对应场景分别通过。
- 独立 Access、Blocklist、Inbox、My Work 等尚无真实页面，按新导航合同不展示。Overview 摘要和实时预览继续后置。

### 四 Tab 数据与 Bundle 对照

复用原生 Bundle 静态闭包测量。Workspace 生产构建通过。最初两次原生场景运行器的全工作区摘要校验受并行产品文档编辑影响退出；正式实现提交 `eb39f5f6e` 的原生 `doc.edit` Bundle 场景随后通过（`.playwright/scenarios/runs/4f115dc6bc82-1797829535116/bundle/report.json`），以下补测使用该提交生成的实际生产构建图。旧列来自此前在同一 worktree 的实际迁移构建记录，而非本轮重新编译 27132a13b。

| 页面                | 旧 JS gzip（KB） | 四 Tab JS gzip（KB） |
| ------------------- | ---------------: | -------------------: |
| Home                |          338.659 |              346.068 |
| Post Content        |          484.923 |              496.430 |
| Doc Editor          |         1246.723 |             1254.891 |
| Settings            |          341.117 |              348.717 |
| Appearance          |          417.893 |              425.862 |
| Analytics           |          339.333 |              346.764 |
| Monitoring Overview |          358.844 |              366.225 |
| Activity            |                — |              345.642 |

新增导航、搜索及编辑保护的共享依赖对应每个既有路由约 7–11 KB 的首屏 JS gzip 增量。实测非 Doc Editor 页面初始编辑器模块均为 0，Doc Editor 保持 6；Wallpaper 编辑器仍只通过现有边界按页面加载。

复用原先的 SSR 测量流程，以 home Lord 身份直达 16 个有效页面，全部 HTTP 200、达到 network idle，无 JavaScript pageerror 或浏览器 Server Function 请求。原有 11 个路由的浏览器首屏 GraphQL POST 数与上次逐项一致：Overview 1、Post Content 2、Doc Editor 2、Settings/Appearance/Theme/Analytics 0、Monitor Overview 3、Logs/MCP/API 2。新入口中 CMS、Favorites、Import & Export 为 0，Activity 为 1，All communities 为 3。后者按实际账户读取成员社区与 Passport 事实。账号和实时数据有变化，SSR HTML 字节不作严格预算比较。原始结果见 `.playwright/workspace/four-tabs-page-bundle.json` 和 `.playwright/workspace/four-tabs-page-ssr.json`。
