# Widget 首次真实接入 · Landing

**状态：工作区已实现。** 以远端 dev 的社区 API token 路由拆分为基线。管理员在 Dash 保存安装并复制代码，宿主绑定按钮，访客首次点击后读取社区公开内容。[模块入口](../README.md) · [原型记录](embedded-runtime.md)

## 路由与身份

Edge 与本地网关共用 route-contract。在重写 header 前按精确路径及查询参数分类，Phoenix 独立验证 Widget 请求。[共享路由](../../../packages/route-contract/src/index.ts) · [Edge](../../../infra/edge-router/src/index.ts) · [本地网关](../../../infra/dev-gateway/src/proxy.ts)

| 请求                       | 网关策略                                         | Phoenix                             | CSRF             | 读取身份                   |
| -------------------------- | ------------------------------------------------ | ----------------------------------- | ---------------- | -------------------------- |
| `/graphql`                 | graphql-browser-clean，保留 Groupher 登录 cookie | Router 的 :api 管线及浏览器 Context | 浏览器 POST 校验 | 登录用户或匿名访客         |
| `/api/graphql` 无 widgetId | graphql-token，保留 Bearer，清除 cookie          | :api_graphql → ApiTokenContext      | 豁免             | 已验证社区 API token actor |
| `/api/graphql?widgetId=…`  | widget-public，优先检查 ID 与原始凭据            | Endpoint 的 Widget.PublicEndpoint   | 豁免             | 安装绑定的匿名访客         |

安装 ID 是公开定位符，格式为 `^w_[A-Za-z0-9_-]{22}$`，总长 24 个 ASCII 字符。出现 widgetId 即使用 Widget 策略。空值、重复或格式错误返回 400；混带 Cookie、Authorization 或用户委托身份返回 400 和 WIDGET_MIXED_CREDENTIALS。客户端使用 credentials: omit。实际 POST 与预检都检查安装是否启用、社区是否公开、Origin 是否在登记列表内。[安装策略](../../../backend/api/lib/groupher_server/cms/widgets/policy.ex) · [公开查询条件](../../../backend/api/lib/groupher_server/cms/widgets/query.ex)

## 0 · 公共入口

**静态资源。** 平台将精确的 `/widget/v1.js` 和 `/widget/assets/*` 分给 Landing。Landing 的 prepare:widget 先构建 Widget，根据 manifest 把 runtime 依赖复制至 public/widget，最后复制 loader；其余社区路径仍按平台路由解析。classic loader 可重新验证，hash 资源允许长缓存，跨域脚本响应使用 ACAO: *。正式发布需保证已分发 loader 引用的旧 hash 资源仍可达。[产物复制](../../../frontend/landing/scripts/sync-widget-assets.mjs) · [部署响应头](../../../frontend/landing/public/_headers)

**CORS。** Widget plug 位于全局 Corsica 前。合法 OPTIONS 返回 204，允许 POST、Content-Type 和 Authorization；实际 POST 再验来源与凭据。允许的来源得到精确 ACAO 和 Vary: Origin，响应使用 no-store。混带凭据时，网关向同一上游 URL 发无用户凭据的 OPTIONS，保留 Origin 并声明预检方法及 header，仅在上游 204 且 ACAO 精确匹配时才把允许来源写入自己的 400。判定超时上限 1.5 秒；探测失败、超时及不匹配均返回原 400 和 Vary: Origin。生产 Edge 请求携带已配置的上游来源证明。客户 CSP 应允许脚本来源及 GraphQL 连接来源。[Phoenix 入口](../../../backend/api/lib/groupher_server_web/widget/public_endpoint.ex) · [网关判定](../../../packages/route-contract/src/widget.ts) · [失败与超时回归](../../../packages/route-contract/src/widget.test.ts)

**固定操作。** Widget 只发送单个 JSON 对象，例如 `{"operation":"WidgetBootstrap","variables":{}}`。五个已发布操作均只接受空 variables；社区、分页大小和输出字段由服务端确定。未知 ID、额外字段、批量及客户端指定的 query、社区或分页变量均在执行前拒绝。Phoenix 使用可信 widget_public 上下文在共享 schema 执行固定文档，返回标准 GraphQL data/errors。操作文档的摘要有回归测试，已发布 ID 对应的合同不可变。破坏性变更新增操作 ID，先发布服务端登记项，再发布引用它的 runtime。[登记表](../../../backend/api/lib/groupher_server_web/widget/operations.ex) · [输出类型](../../../backend/api/lib/groupher_server_web/schema/cms/widget_public.ex)

**限流。** Phoenix 使用 PostgreSQL 原子 UPSERT，共享一分钟固定窗口。单 IP 240 次，先于安装查找；每个已验证安装 1,200 次，先于内容执行。超额返回 429 与 Retry-After: 60。只有来源证明有效时才信任代理转发的 IP。Oban 每小时清除失效桶。社区 API token 的配额由既有 Edge API_TOKEN_RATE_LIMITER 按 token 摘要计数，每分钟 60 次。[Widget 配额](../../../backend/api/lib/groupher_server/cms/widgets/quota.ex) · [token 配额](../../../infra/edge-router/cloudflare.config.ts) · [token 迁移记录](../../migrations/community-api-tokens.md)

## 1 · 安装管理

每个社区一条安装记录，管理权限限该社区 Lord。Dash 通过浏览器 GraphQL 保存配置，支持刷新后复制原 ID、轮换、启用和停用。CMS 用 16 个密码学随机字节生成 public_id，无填充 base64url 编码后加 w_ 前缀。轮换会立即使旧代码失效；修改域名保留原 ID。允许来源接受 1–10 个规范化后的精确 HTTPS origin，包括显式登记的开发 origin。保存、轮换和审计在同一事务内完成，审计记录操作者及变更内容。[Dash 路由](../../../frontend/workspace/src/routes/$community/widgets/index.tsx) · [管理表单](../../../frontend/core/unit/DsbThread/Widgets/index.tsx) · [安装与审计](../../../backend/api/lib/groupher_server/cms/widgets/workflow.ex)

## 2 · 宿主接入

```html
<script
  defer
  src="https://groupher.com/widget/v1.js"
  data-widget-id="w_AAECAwQFBgcICQoLDA0ODw"
></script>
```

ID 为格式示例，实际使用 Dash 复制的值。单页一套安装。Loader 以无凭据的 Widget GET 请求读取当前外观，再在自己的 Shadow DOM 中显示悬浮球。ETag 重新验证前仍检查安装和来源。相同安装重复注入保持幂等；不同安装产生配置错误。首次点击下载 hash runtime 并将 Lit 元素挂载到 Widget 的 Shadow DOM。加载失败可重新点击，关闭归还焦点。首次网络查询返回社区标识、可用视图和第一个可见视图的内容。[生产与开发 loader](../../../frontend/widget/src/loader/install.ts) · [构建入口](../../../frontend/widget/vite.config.ts)

Landing 从构建环境读取 VITE_GROUPHER_WIDGET_ID，输出相同的安装属性并在右下角显示悬浮按钮。宿主页面的自家业务走 /graphql；Widget 从安装脚本的 origin 解析 /api/graphql，并添加 widgetId。[Landing 根页面](../../../frontend/landing/src/routes/__root.tsx)

## 外观保存与配置读取

Dash 在安装保存后显示外观表单。选择系统、浅色或深色，以及静态壁纸时，示例面板即时预览；保存与域名和启用状态一起进入安装事务并记录审计。社区主题 preset（含自定义覆盖）提供明暗两套强调色，Widget 配置不另存颜色。

本地实测一次允许来源的配置 GET 返回 200。按该请求 ID 观察到 3 条数据库语句，分别为 IP 配额更新（1.1 ms）、安装及社区准入（2.4 ms）、社区主题读取（0.4 ms）。Phoenix 耗时 144 ms，经本地网关合计约 219 ms。这是单次样本。

## 3 · 浏览体验

服务端按社区启用设置返回 Post、Kanban、Changelog、Doc。关闭的能力隐藏，已启用但无条目显示空态。首次切换按需读取，实例内复用结果。四类公开读取的条目 URL 与 viewAllUrl 由服务端生成，详情打开社区页面。[公开内容投影](../../../backend/api/lib/groupher_server/cms/widgets/content.ex) · [轻量 fetch client](../../../frontend/widget/src/api/client.ts)

| 操作            | 数据与显示                                                                                                                                                       |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| WidgetBootstrap | 社区 slug、名称、logo、启用的 tab 及首个视图。没有可用视图时 content 为 null。                                                                                   |
| WidgetPostList  | 公开帖子，优先展示置顶条目，最多 5 个。                                                                                                                          |
| WidgetKanban    | 公开 ticket 的 todo、wip、done 三列，每列最多 5 个。详情路径使用 ticket.innerId。[Ticket 路由](../../../frontend/community/src/routes/$community/ticket/$id.tsx) |
| WidgetChangelog | 公开更新的标题、摘要、发布时间及详情链接，最多 5 个。                                                                                                            |
| WidgetDocTree   | 已发布的分组、文档和链接节点，保留层级与排序；输出最多 30 个节点，深度上限 4。                                                                                   |

桌面紧凑面板上限为 384 × 600 CSS px。放大后使用 475px 宽的窄 Drawer，上下各留 25px。桌面 dialog 允许继续操作宿主页面；手机使用原生模态 dialog，限制背景滚动。面板支持键盘切 tab、Esc 关闭、加载和错误重试。[运行时](../../../frontend/widget/src/element/GroupherWidget.ts) · [面板样式](../../../frontend/widget/src/salon/panel.css)

## 4 · 验收记录

| 范围           | 当前证据                                                                                                                                                                                                                                                                                                                                                                                                                     |
| -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 公开入口       | 隔离测试数据库的 Phoenix 聚焦测试通过。包括真实公开 Post、Changelog、Ticket、Doc，停用、跨域预检、混合身份、禁用 tab、非法文档、限流到期恢复及 operation 摘要。[公开入口测试](../../../backend/api/test/groupher_server_web/widget_public_test.exs)                                                                                                                                                                          |
| 共享配额       | 双 BEAM 专项实测（临时脚本）：两个独立进程连接同一隔离 PostgreSQL，在同一分钟内对同一安装各发起 12 次请求。每安装限额为 10 次，24 次请求中放行 10 次、限流 14 次，数据库最终计数为 10。                                                                                                                                                                                                                                      |
| 管理           | 已验证 Lord 管理、重开复制、轮换、停用与启用审计、非法来源、跨社区及已归档社区的公开访问限制。[管理测试](../../../backend/api/test/groupher_server_web/widget_installations_test.exs)                                                                                                                                                                                                                                        |
| 前端与体积     | 构建按 gzip -9 对点击前与首次点击新增资源分别去重计数。原型基线为 1,312 B / 15,123 B，本次 Widget 构建测得 1,865 B / 11,119 B，预算为 3 KiB / 22 KiB。CSS 内联在 runtime；当前四个 tab 共用该 runtime，内容 JSON 和图片独立列账。[构建检查](../../../frontend/widget/scripts/verify-build.mjs) · [loader 测试](../../../frontend/widget/test/loader.test.ts) · [runtime 测试](../../../frontend/widget/test/runtime.test.ts) |
| Dash 浏览器    | 在 Dev Hub 隔离环境使用临时 Playwright 配置运行仓库的 Dash 场景，验证真实的来源保存、复制、刷新、轮换、停用和重新启用。该次运行复用了已准备的服务与账号。[Dash 浏览器用例](../../../frontend/e2e/scenarios/workspace/widget-installation.live.spec.ts)                                                                                                                                                                       |
| Landing 浏览器 | 此次使用临时 Chrome 验收脚本检查本地 Landing 根域页面。当时点击前仅下载 loader，点击后读取 home 的《如何优化接口响应时间》，四个 tab 从同一安装取数。此行记录本次实测；下行的仓库脚本覆盖独立客户网站。                                                                                                                                                                                                                      |
| 独立客户网站   | Chrome 从 `https://customer.localhost:44483` 加载实际 loader 与外观 GET，首次点击才加载跨域 module 和壁纸。OPTIONS 204，首次仅一次 WidgetBootstrap，HTTP 200，样例首屏 JSON 为 585 B gzip。其余三个 tab 各按需查询一次。已登记 origin 可读混合凭据 400，未登记 origin 无法读取。实测 384px 面板、475px 放大、390px 手机模态和 Esc 焦点归还。[可重跑的外站验收](../../../frontend/widget/scripts/accept-external.mjs)         |
| 发布物         | 使用真实安装 ID 运行 `pnpm build:prod:landing`，检查四个预渲染页面、首页安装标签、生产脚本地址、hash 模块以及 CORS 静态资源配置。线上发布另行执行。                                                                                                                                                                                                                                                                          |
