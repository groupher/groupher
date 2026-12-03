# Groupher Widget v1

> 本文记录该阶段的设计与验收范围。当前入口见[模块说明](../README.md)。本文中的 REST 端点是原型阶段设想，真实数据接入请评审 [Landing 与 GraphQL 实施稿](landing-integration.md)。

> 状态：前端 mock-first 原型在 2026-08-07 完成。
> 生产 API 集成、真实反馈持久化、Rich Editor 和部署路由延后到 v2。
>
> 范围：建立 Groupher Widget 的前端运行时、构建合约、脚本安装流程、Lit 和
> Shadow DOM UI shell、Tailwind 样式，以及 Dashboard 中一个真实的 mock 加载
> 体验。

## 目标

Groupher Widget 让 community owner 可以把一个 Groupher 托管的脚本加到一个
外部网站，并暴露一个小型启动入口和一个可展开的 panel。该 panel 在不要求宿主
应用采用 Groupher 前端栈的前提下，演示公开的 Posts、Changelogs、Docs 和
Feedback 视图。

v1 是前端原型里程碑。它证明 Groupher 可以：

- 从现有 monorepo 构建一个 framework-neutral 的 custom element；
- 从一个稳定的开发或公开脚本 URL 加载它；
- 用 Shadow DOM 隔离其 UI；
- 用一个专属的 Tailwind build 为 Shadow DOM 加上样式；
- 使用 mock 数据渲染真实的 loading、content、empty、error、retry 和 feedback
  状态；
- 提供一个与 queue 兼容的命令和生命周期 API。

v1 原型刻意不要求后端 API 或持久化的反馈提交。这些都是 v2 的内容。

公开产品名称是 **Groupher Widget**。这个名字在 Dashboard 菜单、外部脚本、
前端 workspace、公开 API 和后端领域中保持一致。`frontend/core/ui` 下现有的
可复用 UI 组件仍是通用 Core UI 组件；嵌入式产品运行时是 `frontend/widget`
下一个独立构建的应用。

## 实施状态

v1 实现对 mock-first 的前端范围是完整的：

```text
已实现
  frontend/widget workspace
  兼容 classic-script 的 /widget/v1.js loader
  带 hash 的 ES module 运行时和 Vite manifest
  已构建的 external-host demo
  Lit custom element 和 open ShadowRoot
  Widget 专属的 Tailwind CSS 注入到 ShadowRoot
  launcher、响应式 panel、tab 和显式的 pending 状态
  mock 的 Home、Posts、Changelog、Docs 和 Feedback 流程
  boot / open / close / toggle / update / shutdown
  命令队列接管、重复加载保护和幂等 boot
  Dashboard /dashboard/widgets 的脚本注入和 mock 启动
  单元覆盖和生产 build 验证

延后到 v2
  CommunityWidget 模型和 /api/widgets/v1 REST 端点
  生产 Posts、Changelog 和 Docs DTO 集成
  懒加载的 React Rich Editor island
  guest session 和持久化的 feedback Post 创建
  部署路由和 cache 头
```

Dashboard demo 使用显式的 mock 数据和延迟加载，让安装后的体验表现得像一个
有网络后端的 widget，而不依赖未完成的后端服务。

## v1 产品范围

安装后的体验包含：

```text
Groupher Widget
  launcher
    -> open / close

  panel
    Home
    Posts
    Changelog
    Docs
    Feedback
```

内容模块每页只展示一小段。默认页大小应保持在 5 到 10 条。`View all` 在
新浏览器 tab 中打开对应的 Groupher community 路由。

Feedback 视图支持：

- title 输入框；
- 纯文本 body 输入框；
- 模拟的提交延迟；
- validation、success 和 failure 状态；
- 一个 mock 链接代表未来创建的 Groupher Post。

v1 UI 不需要复刻完整 Main 应用。它应使用 Widget 专属的 DTO 和组件，而不要从
`frontend/core` 导入 PostThread、DocThread、Dashboard store、routing 或页面
layout。

## 范围外

以下内容被刻意延后：

- 客户平台 SSO；
- 自动识别已有 Groupher 登录；
- Groupher 登录弹窗或跳转；
- 生产身份验证和账号领取；
- 完整的匿名滥用防护；
- AI 生成的反馈 title；
- 页面元素选择和实时标注 marker；
- 全页和局部区域截图捕获；
- 宿主页面变化后的响应式标注重放；
- 多条标注渲染在同一张全局截图上；
- Widget 内的直接回复、投票、reaction 或消息；
- 管理员配置 UI；
- 实时更新；
- iframe 兜底；
- 超出“报告测量输出”的生产 bundle-size 门槛。

这些都是后续阶段，不是 v1 中隐藏的需求。

## 主要决策

### 产品和代码命名

在产品和集成边界处统一使用 `widget`：

```text
product:       Groupher Widget
workspace:     frontend/widget
package:       @groupher/widget
custom element:<groupher-widget>
global API:    window.GroupherWidget
Dash 源码路由: /$community/widgets/
REST prefix:   /api/widgets/v1
public key:    widgetKey
```

不要把应用放在 `frontend/core/ui` 下。Widget 是一个独立构建的应用，可以从
Core 复用合约和窄工具，但 Core 不拥有它的运行时。产品专属的符号应保持显式，
例如 `CommunityWidget`、`WidgetBootstrap` 和 `useCommunityWidget`，以免裸
`Widget` 名称产生歧义。

### Lit Shell

Lit 拥有 Widget 主要运行时：

- custom element 注册；
- Shadow DOM 根；
- launcher 和 panel 状态；
- content tab 和列表渲染；
- REST API 客户端；
- feedback title 和提交状态；
- 懒加载的 Rich Editor 宿主；
- 未来的 annotation overlay。

宿主页面不需要 React、Lit、Tailwind 或任何 Groupher 包。Widget 所需的一切
都由 Groupher 提供。

### Loader 和运行时格式边界

安装片段是一个 classic script，刻意不要求 `type="module"`。因此稳定的
`v1.js` loader 不能包含静态 ESM 语法或 `import.meta`。

Build 把 Widget 应用输出为一个带 hash 的 ES module。Classic loader 从
`document.currentScript.src` 解析自己的 public base，通过一个临时的
`<script type="module">` 注入带 hash 的运行时，然后把队列中的命令分派给已
注册的运行时工厂。这在保留小段复制粘贴安装合约的同时，让运行时和后续 Rich
Editor chunk 可以使用普通的 ESM code splitting。

如果稳定 loader 包含 `import.meta`、保留未解析的运行时文件名占位符，或
manifest 没有同时标识 loader 和运行时 entry，生产 build 必须失败。

### Shadow DOM 优先

v1 把完整 panel 渲染在 `<groupher-widget>` 的 ShadowRoot 中。初始实现不要
使用 iframe。

Shadow DOM 提供了必需的第一道边界：

- Widget 样式不会泄漏到宿主页面；
- 大多数宿主页面的 selector 不会影响 Widget 内部；
- Widget 运行时仍可在后续 annotation 阶段检查宿主 DOM；
- v1 中没有 `postMessage`、iframe 尺寸、focus bridge 或 second-document
  生命周期。

如果 Rich Editor portal 或恶意的宿主页面行为无法可靠被收容，iframe 仍是后
续的兜底方案。

### Shadow DOM 内的 Tailwind

Widget 拥有专属的 Tailwind entry 和 content scan。它不能加载 Main、
Dashboard 或 Landing 的 Tailwind 产物。

建议的源文件：

```text
frontend/widget/src/styles.css
```

生成的 CSS 被注入到 ShadowRoot。只挂到 `document.head` 的普通 stylesheet
不能为 ShadowRoot 内的节点加样式。

对 v1 来说，优先使用 custom element 拥有的 `<style>` 元素：

```text
Vite 把 Widget CSS 作为 text import
  -> <groupher-widget> 创建 ShadowRoot
  -> append <style>
  -> append Lit application root
```

Constructable stylesheets 和 `adoptedStyleSheets` 之后再评估。POC 应先
使用兼容性最好的浏览器路径。

Widget 的 Tailwind 规则沿用现有的前端约束：

- 优先使用现有的 spacing、size、typography 和 color token；
- 标准工具类足够时避免任意 Tailwind 值；
- 默认不要 import 整个 Core utility graph；
- 不需要 class conflict 解决时使用 `clsx` 风格的组合；
- Rich Editor 的 CSS 保持在懒加载 editor 边界内。

### React Rich Editor Island（v2）

`@groupher/rich-editor` 仍基于 React。不能用 `preact/compat` 跑它，也不能用
Lit 重写它。这个 island 不是已完成的 v1 mock-first 原型的一部分。

Lit 渲染一个专属的 editor 宿主：

```text
<groupher-widget>
  #shadow-root
    <div id="widget-app">
      ...
      <div id="rich-editor-root"></div>
    </div>
```

当用户进入 Feedback 视图并激活 body editor 时：

```text
Lit feedback view
  -> 动态 import editor island
  -> import React 和 ReactDOM createRoot
  -> import @groupher/rich-editor
  -> mount 到 rich-editor-root
  -> 把 value 变化 emit 回 Lit
```

POC 必须验证：

- editor 挂载和卸载不泄漏 React root；
- Plate value 变化能到达 Lit feedback model；
- editor CSS 被注入到同一个 ShadowRoot；
- 菜单、tooltip、combobox、popover 等 portal 保持可见；
- 键盘 focus 保持在 panel 内；
- 在 Feedback editor 激活之前不会请求 editor chunk。

如果 portal 默认挂到 `document.body`，POC 应先尝试提供 ShadowRoot 拥有的
portal 容器。如果当前 editor 包没有这个边界，先记录下这个包差距，再考虑
iframe。

即使 POC 之后需要 editor 包做小的修改，它仍是成功的。这是 v2 的需求，不
会阻塞 v1 原型完成。

## 仓库形态

建议的 workspace：

```text
frontend/widget/
  package.json
  tsconfig.json
  vite.config.ts
  src/
    loader/
      index.ts
      commandQueue.ts
    element/
      GroupherWidget.ts
    app/
      WidgetApp.ts
      state.ts
    api/
      client.ts
      contract.ts
    components/
      Launcher.ts
      Panel.ts
      HomeView.ts
      ContentList.ts
      FeedbackView.ts
    editor/
      mountRichEditor.tsx
      RichEditorIsland.tsx
      editor.css
    styles.css
    main.ts
  test/
  demo/
    index.html
```

一个文件不应定义多个组件。Lit 组件和 React island 组件遵守和前端其他部分
相同的归属规则。

Widget workspace 可以复用：

- 共享的 TypeScript API 合约；
- 纯 URL 和 formatting helper；
- Rich Editor value 类型；
- 不引入 app store 或 routing 的静态 icon 和 design token。

它不应 import：

- Next.js API；
- Main 或 Dashboard provider；
- Valtio 应用 store；
- `frontend/core/shell/GlobalLayout`；
- page-level GraphQL schema；
- server-only helper；
- 把 Main/Dashboard Tailwind 配置作为运行时样式源。

## 安装合约

公开的安装片段应保持小且稳定：

```html
<script
  async
  src="https://groupher.com/widget/v1.js"
  data-widget-key="widget_public_example"
></script>
```

Loader 读取自己的 `data-*` 属性，注册 `<groupher-widget>`，并在
`document.body` 下挂载一个实例。

命令式 API 与 queue 兼容，以便 loader 还没准备好时发出的命令能被重放：

```html
<script>
  window.GroupherWidget =
    window.GroupherWidget ||
    function () {
      ;(window.GroupherWidget.q = window.GroupherWidget.q || []).push(arguments)
    }
</script>
<script async src="https://groupher.com/widget/v1.js"></script>
<script>
  GroupherWidget('boot', {
    widgetKey: 'widget_public_example',
  })
</script>
```

必需的 v1 命令：

```text
boot(config)
open(view?)
close()
toggle()
update(context)
shutdown()
```

示例：

```js
GroupherWidget('boot', {
  widgetKey: 'widget_public_example',
  position: 'bottom-right',
})

GroupherWidget('open', { view: 'changelog' })

GroupherWidget('update', {
  url: window.location.href,
  title: document.title,
})
```

`boot` 对 community Widget 是幂等的。`shutdown` 移除 DOM、listener、observer、
定时器以及任何已挂载的 React editor root。

## 构建合约

Vite 构建两层运行时：

```text
stable loader
  /widget/v1.js

cacheable assets
  /widget/assets/widget-runtime.<hash>.js
  /widget/assets/widget-runtime.<hash>.css 或内联到 Shadow 的 CSS
  /widget/assets/rich-editor.<hash>.js
  /widget/assets/rich-editor.<hash>.css 或内联到 Shadow 的 editor CSS
```

Stable loader 应只包含：

- 命令队列接管；
- 配置校验；
- 运行时 base URL 解析；
- custom element/运行时 import；
- 重复加载保护；
- 致命加载错误上报。

Loader 不能包含 Rich Editor 或 content-rendering 应用。

构建产物要求：

- `v1.js` 拥有稳定的非 hash URL；
- 所有运行时 chunk 使用 content hash；
- 生成 source map，用于 Groupher 自己的错误诊断；
- 产物不依赖 Node.js 或 Next.js 运行时；
- 构建输出机器可读的 manifest；
- demo HTML 使用已构建的产物，而不是 source import；
- 构建产物可由一个 workspace 命令复现。

建议的 scripts：

```json
{
  "scripts": {
    "dev": "vite",
    "build": "tsc --noEmit && vite build",
    "preview": "vite preview",
    "type-check": "tsc --noEmit",
    "test": "vitest run"
  }
}
```

具体的 script 名称应在实施开始时与 workspace 约定保持一致。

## 部署合约（v2）

生产 v2 需要一个稳定的公开脚本 URL 和一个 asset 目录。Hosting provider 是
实现选择；URL 合约不能依赖它。

逻辑生产路由：

```text
https://groupher.com/widget/v1.js
https://groupher.com/widget/assets/*
https://groupher.com/api/widgets/v1/*
```

Gateway 或公开入口可以把这些 path 转发到独立的 static 和 API origin。当
Groupher 把 asset 移动到 Vercel、Cloudflare、对象存储或其他 CDN 之间时，
客户无需修改自己的安装片段。

缓存：

```text
/widget/v1.js
  Cache-Control: public, max-age=300

/widget/assets/*.<hash>.js
/widget/assets/*.<hash>.css
  Cache-Control: public, max-age=31536000, immutable
```

部署必须先发布 hash asset，再替换 `v1.js`。这可以避免新 loader 引用尚未
可用的 chunk。

静态 asset 可以使用宽松的跨域读头，因为它们是公开的构建产物。REST API 必
须单独校验持久化的 Widget 状态和请求 Origin。

## 后端边界（历史 REST 草案，已被 GraphQL 实施稿取代）

本节保留原型阶段的 REST 设计记录。当前真实接入拟采用受限 GraphQL 入口与匿名公开读取，入口与分批验收见 [Landing 实施稿](landing-integration.md)。

建议的 Phoenix 路由前缀：

```text
/api/widgets/v1
```

Widget 属于现有 CMS 领域，因为它的 v1 行为读取 community 内容、遵循
community 展示设置，并创建 Groupher Post。仅凭 transport 或 script 边界
无法证明一个独立顶层 `GroupherServer.Widgets` context 的合理性。

使用这些后端归属边界：

```text
GroupherServer.CMS.Widgets
  Read
  Write
  Bootstrap
  Feedback

GroupherServer.CMS.Model.CommunityWidget
cms.community_widgets
```

`CommunityWidget` 独立于 `CommunityDashboard`：

```text
Community
  has_one :dashboard, CommunityDashboard
  has_one :widget, CommunityWidget
```

Dashboard 是管理面，而不是 Widget 数据的所有者。不要把 Widget 字段加到
`CommunityDashboard`，也不要恢复那些仅供 demo 用的 `widgetsPrimaryColor`、
`widgetsThreads`、`widgetsSize` 前端字段作为后端合约。

REST API 层拥有：

- 公开 `widgetKey` 查询；
- Widget 启用状态；
- allowed-origin 校验；
- community 解析；
- DTO 投影；
- 分页限制；
- guest session 处理；
- 基础限流；
- Post 创建编排；
- 未来加入截图时的 asset/upload 集成。

REST controller 调用 `CMS.Widgets`，后者可以把内容生命周期工作委托给现
有的 CMS context。它不能重复 Post、Changelog、Doc 或 Article 的生命周期
逻辑。

当时的草案为 Dashboard 管理面选择已鉴权的 GraphQL 查询和 mutation，为外部浏览器选择
受限的 Widget REST API。两种 transport 共享 `CMS.Widgets` 作为它们各自
的领域边界。

## 已归档的最小 REST API 草案

### Bootstrap

```text
POST /api/widgets/v1/bootstrap
```

请求：

```json
{
  "widgetKey": "widget_public_example",
  "page": {
    "url": "https://customer.example/pricing",
    "title": "Pricing"
  },
  "visitorId": "visitor_local_id"
}
```

响应：

```json
{
  "widget": {
    "publicId": "widget_public_example",
    "enabled": true,
    "content": {
      "enabledViews": ["home", "posts", "changelog", "docs", "feedback"],
      "defaultView": "home"
    },
    "appearance": {
      "primaryColorSource": "community",
      "primaryColorOverride": null,
      "launcherPosition": "bottom-right",
      "launcherSize": "medium",
      "panelStyle": "drawer"
    }
  },
  "community": {
    "slug": "example",
    "title": "Example",
    "logo": "https://..."
  },
  "session": {
    "token": "short_lived_guest_session"
  },
  "home": {
    "posts": [],
    "changelogs": [],
    "docs": []
  }
}
```

Bootstrap 可以包含 Home 所需的小段首页数据，避免立即发起第二次请求。较大
或非默认视图使用 content 端点。

### Content

```text
GET /api/widgets/v1/content?type=post&page=1&pageSize=5
GET /api/widgets/v1/content?type=changelog&page=1&pageSize=5
GET /api/widgets/v1/content?type=doc&page=1&pageSize=5
```

响应：

```json
{
  "entries": [
    {
      "ref": "public_article_ref",
      "title": "Example title",
      "digest": "Short summary",
      "publishedAt": "2026-08-06T00:00:00Z",
      "url": "https://groupher.com/example/post/..."
    }
  ],
  "page": {
    "number": 1,
    "size": 5,
    "totalCount": 20,
    "hasMore": true
  },
  "viewAllUrl": "https://groupher.com/example/posts"
}
```

DTO 刻意排除了较大的 Main article fragment、viewer reaction 状态、Dashboard
字段和应用专属的 layout 数据。

### Feedback

```text
POST /api/widgets/v1/feedback
```

请求：

```json
{
  "title": "Checkout button is difficult to find",
  "body": "[{\"type\":\"p\",\"children\":[{\"text\":\"...\"}]}]",
  "page": {
    "url": "https://customer.example/pricing",
    "title": "Pricing",
    "capturedAt": "2026-08-06T00:00:00Z"
  }
}
```

响应：

```json
{
  "post": {
    "ref": "public_article_ref",
    "title": "Checkout button is difficult to find",
    "url": "https://groupher.com/example/post/..."
  }
}
```

服务端：

```text
通过 public ID 解析 CommunityWidget
  -> 校验 Widget 状态和 Origin
  -> 校验 guest session
  -> 首次提交时创建或复用 guest user
  -> 校验 Rich Editor body
  -> 在配置的 feedback community/thread 中创建 Groupher Post
  -> 返回公开 Post reference 和 URL
```

客户平台账号和 Groupher 登录都被延后。v1 的 guest model 刻意很窄：

- guest user 仅在首次成功提交时创建；
- 打开 Widget 不会创建 Groupher user；
- guest identity 通过短期 Widget session 限定范围；
- 生产级的 claim/merge 和 SSO 规则属于后续文档。

## Community Widget 模型（v2）

v1 每个 community 仅支持一个 Widget：

```text
Community
  has_one :widget, CommunityWidget
```

在出现独立 per-site 内容、外观、生命周期或分析的真实需求之前，不要引入
`has_many :widgets`。同一配置下的多个允许 hostname 由 `allowed_origins`
处理。

概念模型：

```text
cms.community_widgets
  id
  community_id
  public_id
  enabled
  feedback_thread

  content
    enabled_views
    default_view

  appearance
    primary_color_source
    primary_color_override
    launcher_position
    launcher_size
    panel_style

  access
    allowed_origins

  inserted_at
  updated_at
```

`public_id` 在不受信任的浏览器代码中标识 Widget；绝不要暴露 community 数据
库 ID。它不是 secret。授权仍依赖服务端 Widget 状态、Origin 校验、session
校验、限流和请求的操作。

嵌套的 `content`、`appearance` 和 `access` 组是 Widget 配置合约。具体的
数据库表示可以根据校验和查询需求使用 Ecto embeds 或显式字段，但拥有它的
schema 仍是 `CommunityWidget`，而不是 `CommunityDashboard`。

v1 可以为 `/home` 的开发和端到端测试 seed 一个 `CommunityWidget`。

## Dashboard 配置合约（v2）

完整的管理员配置 UI 仍延后，但其产品和数据边界已经固定，因此不会继续沿
用旧的 Widgets demo。

使用：

```text
menu:   Widgets
route:  /$community/widgets/
unit:   DashboardThread/Widgets
```

不要为旧 demo 保留兼容层。它的 Drawer、Modal、Popup、iframe 和 Link tab
把展示、放置和安装维度混在一起。规范化的模型是：

```text
Placement
  Floating
  Inline

Floating panel style
  Drawer
  Modal
  Popover

Installation
  Script
  Direct link
```

v1 仅实现：

```text
Placement:  Floating
Panel style: Drawer
Installation: Script
```

未来的 settings 页应按职责对控件分组：

```text
Content
  Enabled views
  Default view

Appearance
  Follow community PrimaryColor / Custom
  Launcher position
  Launcher size

Display
  Placement
  Panel style

Installation
  Script code
  Allowed origins
  Preview
```

Widget 颜色默认遵循 community ThemePreset PrimaryColor：

```text
primaryColorSource: community | custom
primaryColorOverride: null | CSS color string
```

`primaryColorOverride: null` 表示在 bootstrap 期间解析当前 community 的
PrimaryColor。不要把它快照进 Widget 配置。在 ShadowRoot 内，通过 Widget 自
有的 CSS 变量（例如 `--widget-primary`）暴露解析后的值。

启用的视图使用 Widget 专属的能力，而不是泛化的 thread 类型：

```text
home
posts
changelog
docs
feedback
```

可用集合是 community 已启用能力与 Widget 支持视图的交集。Kanban 仍不在
v1 范围内。

## UI 状态

每个主要表面都需要显式状态：

```text
loader
  idle
  loading
  ready
  fatal error

panel
  closed
  open

content view
  loading
  content
  empty
  error

feedback
  editing
  submitting
  success
  error
```

不要把 loading 或 API 失败表示为空内容列表。

桌面：

- launcher 默认位于右下角；
- panel 在 launcher 上方打开或作为右侧 drawer；
- 在 tab 和异步状态变化时，panel 尺寸保持稳定。

移动端：

- launcher 仍位于浏览器安全区之上可触达的位置；
- panel 变为全高 sheet 或全屏视图；
- 文字和按钮不能溢出；
- Rich Editor 获得焦点时，提交操作不能被键盘遮挡。

v1 视觉语言应保持安静、聚焦工作。它不应复刻完整 Main shell，也不应为每个
section 渲染嵌套卡片。

## 开发 demo

Widget workspace 包含一个静态 demo 宿主页面，行为像客户网站：

```text
frontend/widget/demo/index.html
```

demo 当前：

- 只加载公开脚本合约；
- 包含会暴露 CSS 泄漏的宿主页面样式；
- 支持 launcher 和 panel 交互；
- 演练 Posts、Changelog、Docs 和 Feedback；
- 使用 mock 数据和延迟加载；
- 避免直接 import Widget source module。

Rich Editor 懒加载和本地 Phoenix API 检查属于 v2 demo。

Demo 也是第一个 Playwright 目标。截图如需存在，应放在 `.playwright/` 下，
而不是仓库根。

## 验证

本地已验证：

```text
widget workspace type-check
widget workspace unit tests
widget 生产 build 和 manifest 验证
```

剩余的 v1 浏览器冒烟测试应证明：

- 一个脚本挂载一个 `<groupher-widget>`；
- custom element 拥有一个 open ShadowRoot；
- 宿主页面 CSS 不会可见地重新为 Widget panel 添加样式；
- Widget CSS 不会修改宿主页面；
- launcher open/close 正常；
- 每种 mock 内容类型在延迟加载后渲染一页；
- mock Feedback 校验和提交状态工作；
- `shutdown` 移除元素和 listener；
- `shutdown` 后的第二次 `boot` 仍能工作。

在验证记录中记录 build 输出大小。后端 API、Rich Editor、Playwright 和生产
部署检查属于 v2 验证。

## 建议的实施顺序

### Phase 1: Workspace 和 Build

- 创建 `frontend/widget`；
- 加入 Lit、Vite、TypeScript 和测试配置；
- 创建稳定 loader 和带 hash 的运行时 build；
- 加入静态 demo 宿主；
- 证明 build 和 preview。

### Phase 2: Shadow UI

- 注册 `<groupher-widget>`；
- 把 Tailwind CSS 注入 ShadowRoot；
- 实现 launcher、panel、tab 和显式状态；
- 实现 `boot/open/close/toggle/update/shutdown`。

### Phase 3: 后端 Bootstrap 和 Content（v2）

- 加入 `CommunityWidget` schema 和 `CMS.Widgets` 边界；
- 加入公开 Widget 查询；
- 加入 Origin 校验；
- 加入 bootstrap 端点；
- 加入窄 content DTO 端点；
- 渲染 Posts、Changelog 和 Docs；
- 加入 `View all` 深链接。

### Phase 4: Rich Editor POC（v2）

- 创建 React editor island；
- 把 editor CSS 注入 ShadowRoot；
- 测试 portal 行为；
- 把 Plate value 变化桥接到 Lit；
- 确认懒加载网络请求和清理。

### Phase 5: Feedback 写入路径（v2）

- 加入短期 guest session；
- 首次提交时创建 guest user；
- 校验 Rich Editor body；
- 创建真实的 Groupher Post；
- 展示 success 状态和公开 Post 链接。

## v1 退出标准

v1 在以下条件满足时完成：

- monorepo 中存在独立构建的 `frontend/widget` workspace；
- 一个普通的外部 HTML 页面可以通过一个公开脚本安装它；
- launcher 和 panel 在 Shadow DOM 内使用 Tailwind 样式渲染；
- Home、Posts、Changelog、Docs 和 Feedback mock 视图渲染；
- loading、empty、error、retry 和 submission 状态可见；
- Widget 命令队列和生命周期 API 可工作；
- 已构建的 demo 通过稳定 loader 加载，并经过验证的带 hash 运行时；
- Dashboard `/dashboard/widgets` 页面注入 loader 并启动 mock 模式；
- 登录、SSO、截图和页面标注保持显式延后。

## 后续文档

下一个设计文档应独立：

```text
v2: 页面标注和截图报告模型
v3: 客户平台身份、Groupher 登录、guest 领取和 SSO
v4: 完整的 Widget 配置 UI、targeting、analytics 和生产发布
```

v2 已经同意的截图和标注方向：

```text
一个 feedback Post
  全局截图，带编号 marker
  每个 annotation 一张局部 crop 和描述
  机器可读的 selector、text anchor、rect、viewport、scroll 和 time
  点击全局 marker 聚焦匹配的 annotation
```

这个方向应保持可见，但不扩大 v1 的实现范围。

## 2026-08-08 全链路 Review 记录

### 结论

此条为 2026-08-08 的验证记录。当前 Dash 源码路由为 `/$community/widgets/`。当时验证的入口是
`/:community/dash/widgets`；兼容的 Next 页面为
`/:community/dashboard/widgets`。两个入口都通过 `~/platform` 的共享
`Script` 能力加载 Widget loader，不再各自维护手写脚本注入逻辑。

访问真实入口时的链路如下：

```text
Dashboard widgets route
  -> WidgetPreviewLoader
  -> /widget/v1.js
  -> 本地失败时回退 http://localhost:5173/v1.js
  -> loader command queue
  -> 带 hash 的生产 runtime / 开发态 src/main.ts
  -> <groupher-widget>
  -> Shadow DOM launcher
  -> Lit Drawer 和 mock 数据
```

后端 API、真实反馈提交和身份体系仍属于 v2，不是 v1 未完成项。

### Review 中发现并修复的问题

- Dashboard 实际使用 TanStack 路由，原实现只接入了未被真实地址使用的 Next
  页面；现已同时接入真实路由和兼容页面。
- 页面自行创建和重试 `<script>`，与平台能力重复；现已抽成共享
  `WidgetPreviewLoader`，并使用 `~/platform` 的 `Script` 适配器。
- TanStack `Script` 适配器缺少完整的 load/error 和卸载处理；现已补齐事件
  清理、延迟加载取消、重复脚本复用和未完成脚本移除。
- 开发态 loader 从 Dashboard 跨源加载后错误地按宿主域名解析 runtime；现由
  `/v1.js` 记录自身 origin，并显式启用开发服务器 CORS。
- 开发态动态导入 loader 时构建期 runtime 常量不可用；现增加开发态
  `/src/main.ts` 安全回退，生产 build 仍替换为带 hash 的 runtime 文件。
- loader 在脚本声明式 boot 和预加载命令之间的顺序不稳定；现先执行脚本
  boot，再按顺序回放队列，使后续 `open`、`update` 和 `shutdown` 保持预期语义。
- Dashboard 同时通过脚本 dataset 和公开 API 启动会重复 boot；现由共享 loader
  只发送一次 API boot，脚本 dataset 自启动能力仍保留给普通外部页面。
- Dashboard 卸载时闭包可能仍调用旧的队列 stub，导致 Widget 元素残留；现始终
  读取当前公开 API 后发送 `shutdown`。
- runtime 加载失败后无法重试；现会清空失败的 Promise，后续命令可重新加载。
- Widget 切换 `widgetKey` 或 mock 模式时可能显示旧社区数据；现会重置数据状态，
  同时保留打开状态、当前视图和页面上下文。
- Home 每次重新打开都会重复请求；现会复用已经 ready 的数据。
- 异步请求在切换视图或销毁后可能回写旧状态；Home、内容和 Feedback 请求现均有
  AbortController 与请求序号保护。
- mock 内容和反馈成功态生成了无效假链接；现无真实 URL 时渲染纯文本，不再使用
  `href="#"` 或宿主相对链接。
- Feedback 浏览器原生校验会遮蔽组件错误态，提交过程中也可以继续编辑；现由组件
  统一展示校验信息，并在提交期间禁用输入。
- 命令解析接受模糊数字布尔值和无效 update；现只接受明确的 mock 值，并校验
  `title`、`url` 字段。
- 公共组件、平台适配器和公开解析/请求函数已补充职责注释。

### 验证结果

```text
frontend/widget npm test                         2 files / 7 tests passed
frontend/widget npm run build                    passed
@groupher/frontend-core type-check               passed
@groupher/frontend-dashboard type-check          passed
@groupher/frontend-dash type-check               passed
```

生产 demo 已验证 launcher、Drawer、各 mock 内容页、Feedback 校验/提交、
`shutdown`、二次 `boot` 和 390 x 844 移动端布局。

真实 `https://groupher.localhost/home/dash/widgets` 已验证：

- `/widget/v1.js` 不存在时能回退到本地 Widget 开发服务器；
- 右下角 launcher 出现，点击后展开 Lit Drawer，并展示 mock 汇总数据；
- 离开 widgets 路由后 `<groupher-widget>` 和 launcher 均被移除；
- 返回 widgets 路由后 Widget 能重新挂载。

### 已知但不属于本次 v1 Widget 修复的问题

- Dashboard 当前的 `CopyButton` 内存在嵌套 `<button>`，会产生 hydration 警告；
- Dashboard SSR 中 `CopyButton` 的依赖存在运行时错误，框架会切换到客户端渲染；
- 本地 `/widget/v1.js` 代理当前返回 500，因此开发验证会使用明确配置的 5173
  fallback；生产环境仍需要把 Widget build 产物发布到正式静态地址；
- Widget build 对 demo 中刻意保留的 classic loader script 和 Tailwind sourcemap
  各有一条非阻断 warning。
