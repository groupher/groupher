# 站点图标与品牌标识

> 状态：current

[Gallery](https://icons.groupher.com/) · [目录与接口](roadmap/architecture.md) · [构建与发布](roadmap/implementation.md) · [新增与维护](roadmap/authoring.md) · [项目 Skill](../../.agents/skills/icons/SKILL.md)

[首轮验收基线](roadmap/baseline.md)保留单文件导入阶段的证据。[第二轮验收目标](roadmap/target.md)列出当前实现需要复测的公开分发和性能边界。

## 从使用场景选择入口

| 场景                     | 入口与真实调用方                                                                                                                                                                                                                                                                                            |
| ------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 固定操作和状态           | Site 系统图标，见[文档设置抽屉](../../frontend/core/unit/DsbThread/CMS/Docs/Editor/Tabs/SettingsDrawer/index.tsx)和[资源操作](../../frontend/core/unit/DsbThread/AssetsHub/List/ItemActions.tsx)                                                                                                            |
| 登录、商店徽章等固定品牌 | Logo，见[登录平台映射](../../frontend/core/ui/AccountUnit/providers.ts)。保留比例、主题、来源和许可                                                                                                                                                                                                         |
| 用户为文档节点指定图形   | [MarkerPicker](../../frontend/core/ui/MarkerPicker/index.tsx) 选择，[MarkerRender](../../frontend/core/render/MarkerRender/IconNode.tsx) 解析，[IconHub](../../frontend/core/ui/IconHub/index.tsx) 渲染。保留 [Marker](../../frontend/core/spec/marker.d.ts) 的 type、provider、name、src 和可选 appearance |
| 专用插图、旗帜           | Artwork。图表和交互绘图仍由所属业务维护                                                                                                                                                                                                                                                                     |

React 业务使用以下命名空间的静态成员。构建器将引用转换成内部子路径。

```tsx
import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

const close = <Icon.Close size='lg' className='size-6' />
const brand = <Logo.GitHub />
```

系统默认 Phosphor Regular，只有登记的状态变体使用 Fill。默认 md 为 16px，lg 为 20px，Tailwind、Salon 或显式 CSS 可覆盖。系统图标继承 currentColor，装饰图形默认隐藏，纯图标按钮提供无障碍名称。业务不得传 width、height、weight 或 provider。使用有限的静态组件表，禁止动态索引命名空间。首轮 Vite 实验中，固定使用三个图形，库从 20 扩至 1,000 个时，子路径转换模块数保持 6，未转换的聚合入口从 40 增至 2,000。第二轮使用相同规模重做[对照实验](roadmap/implementation.md#入口与开发性能实验)。

## 资源从哪里加载

| 资源                   | PR #637                                                                     | 长期目标                                                   |
| ---------------------- | --------------------------------------------------------------------------- | ---------------------------------------------------------- |
| 系统图标和指定内联品牌 | Apply、Community、Dash、Landing 构建时打包                                  | 保持内联，系统操作不等待 CDN 或清单                        |
| 其他固定 Logo          | 四个宿主分别发布 /icons/logos.sprite.svg                                    | 通过同源代理读取集中发布的 /logos.sprite.svg               |
| 自选素材               | Community、Dash、Landing 同步四库单文件、Sprite 和许可。Devicon 经 jsDelivr | 五库自托管，首次打开选择器按需取目录，数据库保留稳定路径   |
| Widget、Inspire Me     | 各自内联手写图形                                                            | Lit 从 SVG 子路径取文本，React 使用统一命名空间            |
| Gallery                | 浏览、对比、搜索、复制。Audit 只在本地开发可用                              | 与静态资源共享域名，独立发布，公网 /gallery-audit 保持 404 |

PR #637 的 Apply 单独发布 /icons/licenses/Site.txt。品牌 Sprite 随附声明。上游替换和宿主变化都要检查实际产物的许可。

## 开发与验证

在仓库根目录按任务选择命令。生成、同步、生产构建与远程发布是不同操作，详见[构建流程](roadmap/implementation.md#构建流程)。

```sh
pnpm dev:icons
pnpm devhub url icons-gallery
pnpm check:icons
pnpm test:icons
```

从[登录面板测试](../../frontend/core/ui/AccountUnit/Panel.test.tsx)和[文档 Tabs 测试](../../frontend/core/unit/DsbThread/CMS/Docs/Editor/Tabs/index.test.tsx)核对固定操作。在 SideTree 实际保存并刷新文件、链接、置顶项，回读 API。只有规范 Phosphor file-text 在选用 Phosphor 时能复用相同内联图形，其他库同名素材仍按原选择显示。

[路线图](roadmap/README.md)列出目标决策、分批验证、发布回滚与[独立复审和实施任务](roadmap/handoff.md)。
