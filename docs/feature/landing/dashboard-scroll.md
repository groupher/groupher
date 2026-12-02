# Landing Dashboard 展示区滚动重构

展示区由 Landing 首页的 DashboardIntros 负责。当前发布七个完整章节，另两项保留定义，待补齐演示和介绍。

## 阅读体验

访客向下浏览首页即可依次看到 Dashboard 的各项能力，也可以直接跳到感兴趣的章节。保留区块总标题和简介。桌面采用左窄右宽的双栏，章节顺序沿用当前入口顺序。

| 位置                   | 内容与行为                                                                                                                               |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| 左侧约三分之一         | 在展示区内吸顶。每项显示小图标和标题，以字重和主题色标识当前章节。点击标题通过页内锚点跳转，键盘也可操作。                               |
| 右侧约三分之二         | 各章沿页面依次排布。先看产品演示，再看该章现有 checklist。宽屏可将较长清单排成两列，保持原阅读顺序。章节由内容撑高，下一章可以自然露出。 |
| 手机及放不下目录的窗口 | 每章按标题、简介、演示、checklist 顺序阅读。背景色归属对应章节，随章节一起滚过。                                                         |

以「布局 & 样式」为例，访客读到清单末尾的「壁纸，辉光，毛玻璃效果」时，左侧仍高亮「布局 & 样式」、背景仍为布局主题。继续向下，下一章「内容管理」进入视口中部，左侧才高亮「内容管理」，背景由紫过渡到蓝；向上回看时按同一位置恢复。阅读过程中可以停下、快滑或离开展示区。

## 背景归属

目前七层背景以 500ms 的 opacity 过渡切换。它们既是颜色，也是 Landing Scene 可覆盖的样式入口。保留展示区的 `data-landing-section='dashboard'` 和下面的 class，由当前 Scene 决定实际渲染的深浅主题表面。

| 章节               | 现有背景 class                         |
| ------------------ | -------------------------------------- |
| 布局 & 样式        | landing-gradient-purple                |
| 内容管理           | landing-gradient-blue                  |
| SEO / RSS          | landing-gradient-cyan                  |
| 标签设置           | landing-gradient-green                 |
| 管理员 & 权限      | landing-gradient-red                   |
| 页头 & 页脚        | landing-gradient-brown                 |
| 导入 & 通知        | landing-gradient-yellow                |
| 嵌入集成、统计分析 | 两项强调色均为黄色，当前均未绑定背景层 |

桌面把现有渐变放在两栏背后、限于本展示区的可视区域。渐变层以接近一屏的高度绘制；若将渐变拉满九章总高度，当前看到的颜色会因阅读位置而失真。沿用 CSS opacity 过渡，让导航和背景消费同一当前章节。快速滚过多章时直接过渡到最新目标，减少动态效果时直接显示目标背景。

最后两章目前分别展示占位文字，简介和清单也复用了「导入 & 通知」。SECTIONS 按现有顺序发布七个完整章节。新增可见章节时，补齐演示与介绍，在背景 salon 中关联场景渐变，并加入 SECTIONS。

## 目录与职责

保留 Landing 下的 `DashboardIntros` 入口。此次改动集中在展示区外层，九个演示已有独立组件和配套 salon，可直接作为章节内容使用。下图列出当前结构，九个演示目录折叠展示。

```text
Landing/
├── DashboardIntros/
│   ├── index.tsx              # 组合总标题、背景、导航和章节，持有当前章节
│   ├── constant.ts            # 有序章节配置，复用路由键、文案、图标，关联演示组件
│   ├── spec.d.ts              # 从配置推导章节键，定义跨组件使用的类型
│   ├── styles.css             # 吸顶边界、响应式演示画布和减少动态效果
│   ├── SectionNav.tsx         # 左栏锚点导航，高亮当前章节标题
│   ├── IntroSection.tsx       # 一个右栏章节，含锚点、移动端标题、演示和清单
│   ├── ChecklistItem.tsx      # 单条勾选项，迁自 SideIntros/FeatItem.tsx
│   ├── Backdrop.tsx           # 桌面共用背景层，随当前章节切换
│   └── LayoutTab/ … TrendTab/ # 现有九个演示目录
└── salon/
    └── dashboard_intros/
        ├── index.ts           # 区块布局、断点、吸顶边界
        ├── section_nav.ts
        ├── intro_section.ts
        ├── checklist_item.ts
        ├── backdrop.ts        # 渐变 class、显隐和过渡；手机章节复用配色
        └── layout_tab/ … trend_tab/
```

- **HeadTabs → SectionNav。** 将切换按钮改成章节锚点，每项显示图标和标题。导航读取入口传入的当前章节，点击走页面原生定位。
- **SideIntros → IntroSection 和 ChecklistItem。** 标题与简介从同一份配置读取，在窄屏随章节呈现。移动现有勾选项组件及其 salon；清单容器和演示布局由 IntroSection 负责。迁完后移除旧 SideIntros 目录、head_tabs 和 side_intros 样式。
- **滚动状态归 index。** 每个 IntroSection 直接调用 Motion 的 `useInView` 并报告该章进入或离开阅读区域。入口按章节顺序选出一个当前键，传给 SectionNav 和 Backdrop。演示组件只负责自身内容与动画。
- **渐变归 salon。** 将现有外层 salon 中的背景 class 和显隐规则移到 backdrop.ts，继续使用 Scene 已识别的 class。每个组件自行调用 salon。
- **维护入口。** 例如调整「布局 & 样式」的简介或清单，改 constant.ts；调整其产品演示，进 LayoutTab/；调整所有章节的清单位置，改 IntroSection 及其 salon。

## 实现

1. **整理章节。** 以现有 [INTROS](../../../frontend/landing/src/widgets/Landing/DashboardIntros/constant.ts) 和稳定的路由键组织顺序、标题、简介、清单及演示组件。将 HeadTabs 换成章节导航，把 SideIntros 中的清单移到对应演示下。保留区块总标题的翻译入口。当前「查看示例」缺少处理函数，「了解更多」指向首页；有真实目的地的入口才放到对应清单下方。
2. **建立页面流。** 在 [DashboardIntros](../../../frontend/landing/src/widgets/Landing/DashboardIntros/index.tsx) 渲染连续章节，调整原先固定 720px 高且裁切内容的容器。左栏用 CSS sticky，右栏用原生页面滚动。组件各自使用 salon。为各章预留演示尺寸，避免挂载动画或加载资源时把阅读位置推走。
3. **用 Motion 判定当前章。** Landing 已依赖 motion，TechStacks/Keyboard 已使用 `useInView`。复用该 hook，以整章（含清单和章末间距）作为观测对象，用 viewport margin 将有效区域收窄到视口中部。按实际视口高度设置上下像素边距，窗口尺寸变化时更新。章节进入中线附近的窄带时更新当前键，离开窄带时保留上一次选择。目录锚点只负责导航，抵达后的可见章节决定高亮，避免点击和滚动争写状态。[Motion useInView](https://motion.dev/docs/react-use-in-view)
4. **控制演示开销。** 章节外壳、锚点和清单始终占位。复用可见性判断启动或暂停有循环动画的演示。整章与清单持续占位，React Activity 隐藏离开视口的演示并保留本地交互状态。媒体查询遵循系统的减少动态效果设置。滚动仅用于确定章节，现有背景层已支持淡入淡出，首版无需逐帧 scroll 监听、手写 IntersectionObserver 或第二套渐变插值器。

## 验收

- 从上一展示区向下滚入、逐章阅读、快速跨章和反向回滚。左侧高亮标题、演示对应的 checklist 和背景始终指向当前章，滚出最后一章后目录随区块离开。
- 鼠标或键盘从第一章直达后面的章节，检查目标位置、焦点可见性和当前项标识。短窗口与手机竖屏可读完最长清单，页面无横向溢出。
- 默认 Scene 核对七组原有背景，再在有 Dashboard 表面覆盖的 Scene 里检查深浅主题。切换中途立即反向滚动，背景应回到最终章节；打开减少动态效果后仍能完整浏览。
- 运行 Landing 的 type-check，并用[滚动交互回归](../../../frontend/e2e/scenarios/landing/dashboard-scroll.spec.ts)覆盖桌面与窄屏行为。Dev Hub 主环境可在本地首页验收上述路径。若调整 Scene 映射，补跑现有 appearanceCss 测试。

现有背景规则见 [Dashboard salon](../../../frontend/landing/src/widgets/Landing/salon/dashboard_intros/index.ts) 和 [Scene 样式生成器](../../../frontend/landing/src/stores/coverScene/appearanceCss.ts)。
