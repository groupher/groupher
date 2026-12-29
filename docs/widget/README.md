# Widget

> 状态：current

Groupher Widget 在客户网站显示社区已启用的 Post、Kanban、Changelog 和 Doc。Loader 先读取公开外观配置再显示悬浮球。匿名浏览时，用户点击悬浮球后，classic loader 加载带 hash 的 Lit runtime，在 Shadow DOM 中打开面板并读取首屏。默认面板宽 384px，支持放大的桌面视图可扩展至 475px。发帖编辑器顶部提供与 Community 一致的四个分类和整帖可见范围，窄屏可通过返回按钮离开编辑器。头部使用 Groupher 的静态壁纸。面板开合与放大使用浏览器原生动画，并响应减少动态效果偏好。

## 从 Workspace 接入

社区 Lord 打开 Workspace 的 `/$community/widgets/`，保存允许嵌入的精确 HTTPS origin，启用安装并复制代码。每页粘贴一次脚本即可显示悬浮球。重新打开 Workspace 仍能复制相同公开安装 ID。轮换后更新网站上的代码。[安装管理](../../frontend/core/unit/DsbThread/Widgets/index.tsx) · [Loader](../../frontend/widget/src/loader/install.ts)
Workspace 的环境采集开关默认关闭。开启后，发言可附浏览器和操作系统类别、视口宽高。宿主可在已有安装脚本上填写 `data-app-version="2.4.1"`，用于记录发布版本。应用版本最多 64 个字符，允许英文字母、数字、点、下划线、加号和连字符。仅有该发言读取权的社区管理员可查看环境详情。

Dash 的环境采集开关默认关闭。开启后，发言可附浏览器和操作系统类别、视口宽高。宿主可在已有安装脚本上填写 `data-app-version="2.4.1"`，用于记录发布版本。应用版本最多 64 个字符，允许英文字母、数字、点、下划线、加号和连字符。仅有该发言读取权的社区管理员可查看环境详情。

Landing 使用相同协议。将 Workspace 签发的公开 ID 填入构建环境变量 `VITE_GROUPHER_WIDGET_ID`（本地 Dev Hub 对应 landing 服务配置），发布时重新构建并部署 Landing。本地开发更新服务配置后通过 Dev Hub 重启 Landing。轮换会立即使旧 ID 失效，使用该安装的 Landing 必须同步更新构建环境变量。配置后右下角出现「社区动态」悬浮按钮，页面未配置 ID 时省略入口和脚本。Landing 的开发启动和生产构建会先准备 Widget 静态资源。[Landing 安装代码](../../frontend/landing/src/routes/__root.tsx) · [静态构建](../../frontend/landing/scripts/sync-widget-assets.mjs)

## 外观扩展

Loader 和 Lit 面板分别携带自己的 Shadow DOM 样式。后续 Workspace 外观可将经过校验的设置映射到 `groupher-widget-host` 上的 `--groupher-widget-*` 变量。当前预留强调色 `accent`、球图标色 `launcher-ink`、位置 `offset-inline` / `offset-block`、面板颜色 `surface` / `ink` / `muted` / `line` / `hover` 及静态壁纸 `wallpaper`。Workspace 保存主题模式与静态壁纸，强调色自动跟随社区主题。预览随表单选择即时更新，保存后页面重新加载即可生效。外观保存不会轮换安装 ID。[悬浮球样式](../../frontend/widget/src/salon/launcher.css) · [面板样式](../../frontend/widget/src/salon/panel.css)

## 数据与路由

自家页面和 Workspace 管理安装使用浏览器 `/graphql`。Widget 首屏以无凭据的 `GET /api/widget/graphql?widgetId=<public_id>` 读取外观，响应支持 ETag 重新验证。安装停用、轮换或来源不匹配时不显示入口。首次点击才下载 Lit、加载壁纸图片并通过同一路径的 POST 读取内容。Phoenix 校验安装、Origin 和公开读取范围；持久化操作 ID 映射到固定文档。有效 origin 可读取标准 GraphQL 响应及混合凭据错误。客户服务端的社区 API token 使用 `https://api.groupher.com/graphql`。[公开入口](../../backend/api/lib/groupher_server_web/widget/public_endpoint.ex) · [操作合同](../../backend/api/lib/groupher_server_web/widget/operations.ex) · [回归测试](../../backend/api/test/groupher_server_web/widget_public_test.exs)

## 验证

`pnpm --filter @groupher/widget test` 验证触发器与面板；`pnpm build:prod:widget` 检查 classic loader、runtime 和两阶段 gzip 预算；`pnpm build:prod:landing` 将可达资源纳入 Landing 发布物。外站浏览器验收需要登记的客户 origin、真实安装和可读 Post，执行方式见 [Widget workspace](../../frontend/widget/README.md)。[分批实施与验收范围](roadmap/landing-integration.md) · [原型历史](roadmap/embedded-runtime.md)

[页面标注的交互、定位和截图](roadmap/page-annotations.md)
