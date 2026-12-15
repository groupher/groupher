# 站点图标与品牌标识

> 状态：current

`frontend/icons` 维护系统图标、固定品牌标识和用户自选素材。业务代码按图标由谁决定来选择入口。

| 用途                     | 入口                                                | 使用例                                |
| ------------------------ | --------------------------------------------------- | ------------------------------------- |
| 产品决定的操作和状态     | `@groupher/icons/site/<名称>`                       | 关闭设置抽屉用 Close，复制链接用 Copy |
| 固定品牌标识             | `@groupher/icons/logos/<名称>`                      | GitHub 登录用 GitHub                  |
| 用户选择并保存的图标     | Core 的 `MarkerPicker`、`MarkerRender` 和 `IconHub` | 文档目录的文件、链接与置顶项          |
| 产品插图、旗帜和特殊表情 | `@groupher/icons/artwork/<路径>`                    | 保留与内容或品牌表达相关的原图        |

## 调用

```tsx
import Close from '@groupher/icons/site/Close'
import GitHub from '@groupher/icons/logos/GitHub'

<button type="button" aria-label="关闭" onClick={close}>
  <Close size="lg" />
</button>
<GitHub className="size-5" />
```

业务从单图标子路径导入。Vite 原生模块实验固定消费 3 个图形，生成规模从 20 增到
1,000 时，子路径一直转换 6 个图标模块，聚合入口则从 40 增到 2,000 个。系统和品牌聚合
入口提供完整的静态导出，供 Gallery 等需要整套数据的工具使用。业务配置表应存放有限的静态图标组件。

系统图标默认 16px，`lg` 为 20px。根 SVG 展示属性提供默认宽高，Tailwind、
Salon 或显式 CSS 可以分别覆盖。系统图标继承 `currentColor`。独立的装饰图标默认隐藏，
图标按钮需要自己的无障碍名称和点击区域。品牌徽章保留原始宽高比。

## 固定 Logo 资源

OAuth 和开发平台的固定 Logo（例如 GitHub、Linux DO、Google、Firefox、Notion）
由组件内联渲染。其余固定 Logo 共用同源 `/icons/logos.sprite.svg`。两类组件均接受
SVG 的尺寸、class 和颜色属性。

业务使用 `@groupher/icons/logos/<名称>` 单组件入口。Gallery 等需要整套 Logo 的工具
可以通过 `import * as Logo from '@groupher/icons/logos'` 使用 `<Logo.GitHub />`。
产品宿主与 Gallery 从同一组生成资源发布雪碧图。

修改 [Logo 清单](../../frontend/icons/logos/catalog.json)或图形后，运行
`node frontend/icons/scripts/check-logos.mjs` 更新组件入口和雪碧图，使用
`pnpm check:icons` 检查生成结果。

## 素材与保存契约

- 系统语义和 Provider 映射集中在 [Site 清单](../../frontend/icons/site/catalog.json)。
  生成器从锁定版本的 Phosphor Regular 读取图形，只有已登记的状态变体能读取 Fill。
  同图不同语义可复用一份 SVG 实现。切换 Provider 前须补齐该库的全部映射。
  Apply 将当前 Site Provider 的上游许可随生产构建发布为 `/icons/licenses/Site.txt`。
- [Logo 清单](../../frontend/icons/logos/catalog.json)登记外观、来源和许可。AI 图标保存
  Lobe Icons MIT 声明。其他继承资产保留原有出处，外部素材来源和独立许可状态列在清单。
- [IconHub 路径工具](../../frontend/icons/iconhub/paths.ts)与[素材和许可](../../frontend/icons/raw/README.md)
  由独立包提供。Core 负责弹层、主题与持久化。文档 Marker 保存原有 `type`、
  `provider`、`name`、`src` 及可选 `appearance`。当系统使用 Phosphor 时，只有
  Canonical Phosphor file-text 可以复用相同的行内图形；其他 Provider 的 file-text 继续
  走 IconHub。dev 品牌保持其原有保存值和渲染入口。

## 分发与发布

| 图标或宿主                                 | 分发方式                                                                                 |
| ------------------------------------------ | ---------------------------------------------------------------------------------------- |
| Apply、Community、Dash、Landing 的系统图标 | 随各宿主构建，组件在页面内渲染 SVG。                                                     |
| 固定 Logo                                  | OAuth 和开发平台标识由组件内联，其他固定 Logo 使用当前宿主的 `/icons/logos.sprite.svg`。 |
| IconHub 自选图标                           | Community、Dash、Landing 构建时同步同源 SVG、雪碧图和许可。                              |
| IconHub 的 Devicon 自选图标                | 沿用 jsDelivr 的 Devicon 资源地址。                                                      |
| Widget、Inspire Me                         | 保留各自的图标入口和构建流程。                                                           |

图标包的产品文件变动会触发四个业务宿主的构建和 Worker 验证。合入 `dev` 后由各自的
Worker 工作流发布。**[Icons Gallery](https://icons.groupher.com/) 独立发布**，用于浏览、
比对和复制。只改 Gallery 应用目录时，按 Gallery 流程单独发布。业务页面从各自宿主取用图标。
参见 [Gallery 发布流程](../../frontend/icons/app/README.md)。

## 维护与 Gallery

```sh
pnpm dev:icons
pnpm devhub url icons-gallery
pnpm check:icons
pnpm test:icons
```

Gallery 可按名称、别名、分类和关键词搜索，切换主题、尺寸和 Provider，查看状态配对并复制
JSX。开发环境的 Audit 使用实际报告。静态构建仅公开图形、类别、来源和许可证。源码位置、
调用审计和测量细节由开发服务提供。

常用维护命令见[独立包 README](../../frontend/icons/README.md)；新增和复用工作流见
[项目级 icons Skill](../../.agents/skills/icons/SKILL.md)。设计依据和历史验收要求见
[架构](roadmap/architecture.md)、[实施计划](roadmap/implementation.md)和[新增图标](roadmap/authoring.md)。
