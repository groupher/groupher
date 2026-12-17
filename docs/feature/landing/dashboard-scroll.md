# Landing Dashboard 展示区

首页按 Appearance、CMS、Access、Imports、Integrations、SEO / RSS、Workspace 的顺序介绍 Dashboard。每章四个卡位。独立演示直接占据一个卡位，使用组件自带的内容和说明。常规图文卡和 Appearance 首卡保留两段介绍与「了解更多」样式。「了解更多」待对应文档就绪后接入链接。

## 演示归属

| 章节       | 卡片位置（按阅读顺序） | 演示                               |
| ---------- | ---------------------- | ---------------------------------- |
| Appearance | 第一、第三张           | 页面布局与当前壁纸、页头与页脚导航 |
| CMS        | 第二、第三张           | 内容管理菜单、标签管理             |
| Access     | 第二张                 | 管理员权限                         |
| Imports    | 第二张                 | 导入来源与通知渠道                 |
| SEO / RSS  | 第三张                 | 搜索和社交分享预览                 |

在[章节配置](../../../frontend/landing/src/widgets/Landing/DashboardIntros/catalog.ts)中用 `widget` 指定独立演示，文案键提供无障碍名称。图文卡使用同一文案键定位标题、简介和详细说明，可通过 `preview` 提供预览。调整顺序时连同演示一起移动。

## 布局与滚动

宽屏使用吸顶目录和双列瀑布流。点击目录项或按回车会跳到对应章节。页面滚动时，[Chapter](../../../frontend/landing/src/widgets/Landing/DashboardIntros/Chapter.tsx) 观察整章是否进入视口中线，[DashboardIntros](../../../frontend/landing/src/widgets/Landing/DashboardIntros/index.tsx) 据此更新目录高亮。手机按单列阅读。

[展示区样式](../../../frontend/landing/src/widgets/Landing/DashboardIntros/styles.css) 按列宽缩放独立演示，以各组件的内容高度参与瀑布流排版。首卡壁纸横向铺满，浮出的布局面板两侧露出页面背景。画布尺寸由 CSS 预留，卡片外壳和空白预览跟随页面的深浅主题。

修改布局或演示归属后，运行 Landing 类型检查和[滚动交互回归](../../../frontend/e2e/scenarios/landing/dashboard-scroll.spec.ts)，核对桌面锚点与键盘导航、手机单列布局及演示所属的卡片位置。
