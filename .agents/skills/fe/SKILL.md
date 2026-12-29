---
name: fe
description: 在 Groupher 的 Core 和各产品宿主中开发或评审组件、Salon 文件、Tailwind 样式、常量、类型、路由和查询时，遵循项目前端约定。
---

# Groupher 前端

项目约定优先于通用 React 惯例。在用户说 `go` 或以其他方式授权修改前，只做只读分析，先讨论设计、影响和取舍。

## 定位改动

从受影响的宿主路由入手，按[目录归属](../../../docs/rules/fe.md#目录归属)定位负责该功能的 UI、查询、手写的 GraphQL operation 或服务端 handler。修改 Core 时，找出使用该能力的宿主，在相关宿主中验证共享行为。修改 Widget 时，检查其嵌入运行环境。

普通 GraphQL 请求统一使用 `/graphql`，每个 HTTP 请求选择一个操作。修改分页选集时核对真实请求的页大小、模式和 revision，SSR 与浏览器复用分页变量构造，并用代表性操作和变量运行严格回放。 [GraphQL 开发维护](../../../docs/architecture/graphql-execution.md#开发维护) · [验收矩阵](../../../docs/infra/tooling/validation.md#graphql-验收矩阵)

## 评审组件

将修改的组件、对应的 Salon 和直接使用该组件的调用方放在一起评审。遵循[组件拆分约定](../../../docs/rules/fe.md#组件拆分)、[样式写法](../../../docs/rules/fe.md#class-书写)及[常量和 spec 的归属](../../../docs/rules/fe.md#constant-与-spec)。修改交互时，检查控件的无障碍名称、键盘操作、焦点可见性和减少动态效果时的表现。

涉及动效、触摸操作或实际内容导致的布局问题时，查阅 [UI 交互检查](references/ui-interaction.md)中对应的部分。

## 路由与元素语义

- 普通导航使用链接。改变状态、触发 mutation 或必须拦截导航的操作使用按钮。
- 路由负责自己的路径参数和搜索参数，并为它们声明类型。结合 TanStack Router 使用 [Core 的共享 Link](../../../docs/architecture/platform/links.md)。生成的路由树由各宿主负责。
- 不要手动修改生成的路由树，也不要让业务代码依赖其内部节点结构。
- GraphQL 服务端状态交给 [TanStack Query](../../../docs/architecture/urql-to-tanstack-query.md)。本地状态放在对应的 store 或路由中；只有明确需要时才增加状态层。

## 运行时与打包边界

- 体积较大的编辑器、Widget 及产品专用运行时代码，由实际需要它们的路由或交互按需加载。
- 默认宿主不得加载 Widget 的 loader、运行时或 CSS。Widget 负责自己的 Lit/Shadow DOM 运行时和专用 CSS 构建；只能从 Core 引用范围明确的共享契约或工具。
- Rich Editor 的运行时和 CSS 在编辑器入口延迟加载，Widget 中的编辑器也遵守此约定。
- 修改 provider、依赖时间的 UI、动态导入或共享导出时，检查服务端与客户端边界、首次渲染稳定性和打包影响。

公开路由或共享导入发生变化时，按[统一验收指南](../../../docs/infra/tooling/acceptance/scenarios.md)分别观察真实原始 HTML、Hydration 和生产构建目标。按 KB 报告体积，浏览器请求与静态构建产物分别取证。

## 验证

- 需要本地服务或浏览器验收时，使用 [Dev Hub](../dev-hub/SKILL.md)。
- 先运行所属 workspace 的类型检查和相关单元测试；共享契约有变时，再扩大 Core 的检查范围。
- 路由定义有变时，重新生成路由并对产物做类型检查，不要将无关的生成文件变动加入暂存区。
- 对影响交互、路由、响应式布局或视觉表现的改动，使用浏览器验证。依赖数据的流程在 `/home/xx` 社区测试。
- Playwright 截图放在 `.playwright/`，不要放在仓库根目录。
- 报告中区分原有的无关失败和本次改动引入的失败。
