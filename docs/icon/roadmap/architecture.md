# 独立图标包与 Gallery

> 状态：planned

[现行接口](../README.md) · [长期决策](target.md) · [构建与发布](implementation.md)

## 边界与目录

`frontend/icons` 与 Core 平级。包名为 `@groupher/icons`。Core 组合选择器、弹层、主题与业务保存逻辑。图标包不依赖 Core、Salon 或宿主路由。将首轮生成脚本使用的 Core 格式化配置迁至仓库公共位置或包内，并同步更新工具输入指纹。Gallery 是独立消费者。

### 首轮包结构

[PR #637](https://github.com/groupher/groupher/tree/bde94398ade4c1b1cd7d8c613c20389484c24c5e/frontend/icons) 中的 site/catalog.json 同时登记语义和各库映射，site/config.json 指定 Provider。site/generated 存放组件、语义导出、类型和许可。logos 按分类维护 TSX 与清单，生成 entries 和雪碧图。raw 是自选素材快照，Site 还从已安装的锁定依赖读取 SVG。请按所在分支实际路径操作。

### 目标目录

```text
frontend/icons/
├── site/
│   ├── catalog.json        # 语义、分类、关键词、状态配对、各库映射
│   └── config.json         # 生成时选择 Provider
├── providers/              # raw 的归宿，Site 与自选目录共享输入
│   ├── catalog.json        # 版本、来源、许可、可选范围
│   ├── phosphor/           # regular/、fill/、LICENSE
│   ├── lucide/
│   ├── heroicons/
│   ├── fa/
│   └── devicon/
├── logos/                  # catalog.json、原生 SVG、来源声明
├── artwork/                # catalog.json、插图与旗帜 SVG
├── iconhub/                # 类型、保存路径、清单读取与校验
├── generated/              # 仅由工具生成
│   ├── react/              # site/、logos/、artwork/
│   ├── svg/                # site/、logos/、artwork/
│   └── types/
├── app/                    # 独立 Gallery workspace
├── scripts/                # 生成、静态分析、构建转换、发布工具
├── tests/
└── package.json
```

目录表达所有权。源图只在 providers、logos 或 artwork 中维护一次。发布用 manifest.json、稳定地址及哈希 Sprite 在构建输出目录组装，禁止作为另一份手写清单。React、原生 SVG 和类型通过 package.json 的 exports 分开暴露，禁止依赖 generated 的物理位置。

```text
site/catalog.json + site/config.json + providers/     logos/ 与 artwork/
                       └───────────┬──────────────────────┘
                             校验、规范化、去重
                  ┌────────────────┼─────────────────┐
             React 与类型       标准 SVG         可发布静态资源
                  │                │                  │
          业务源码按需转换      Widget 内联       清单、Sprite 和许可
                  │                                   │
            宿主 JS 与 SSR                 icons.groupher.com 根路径
```

## 业务接口

### 命名与职责

React 业务使用固定命名空间。对照[现行导入方式](../README.md#先确认当前分支)，按需转换和 Lint 必须同时生效。

```tsx
import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

const actions = [{ key: 'copy', Glyph: Icon.Copy }]
const brand = <Logo.Codex />

function Disclosure({ expanded }: { expanded: boolean }) {
  const ToggleIcon = expanded ? Icon.Collapse : Icon.Expand
  return <ToggleIcon />
}
```

| 用途     | 约定                                                                            | 示例                                         |
| -------- | ------------------------------------------------------------------------------- | -------------------------------------------- |
| 基础图形 | 方向或形状本身有意义时使用                                                      | `Icon.ArrowRight`、`Icon.Plus`               |
| 操作     | 业务行为优先，避免把当前造型写死                                                | `Icon.Back`、`Icon.Create`、`Icon.AddMember` |
| 状态     | 清单中成对定义。允许显式声明实心变体                                            | `Icon.Bookmark`、`Icon.Bookmarked`           |
| 品牌     | 保留专名大小写，有多个外观时用用途区分                                          | `Logo.GitHub`、`Logo.AppStoreBadge`          |
| 自选资源 | 保留 `IconHub` 渲染入口，`MarkerPicker` 负责选择，`MarkerRender` 负责解析保存值 | `provider`、`name`、`src`、`appearance`      |

局部变量用 `ToggleIcon` 等具体名称，配置项中组件引用用 `Glyph`，避免遮蔽 `Icon`。清单键、源 SVG 文件名和用户保存值分开维护。清单生成具名导出、`TIconName`、`TIconSize`、`TLogoName`，均从包的类型入口消费。与现有 IconHub 同名类型相遇时局部别名为 `THubIconName`。禁止给命名空间加字符串索引签名。

### 系统图标生成

默认 Phosphor Regular。在生成阶段选择一套 Provider，业务端不传 `weight` 或 `provider`。例如 `Icon.Expand` 在 Phosphor 对应 `caret-down`，在 Lucide 对应 `chevron-down`。多个语义可共享同一图形，按库、源文件和变体去重。缺项报告语义和源路径并停止生成。只有完整覆盖的库才能作为全站默认值。

按锁定的 `@phosphor-icons/core` 版本校验来源，刷新到 providers 后由普通生成任务离线读取。以首轮映射为例，`Icon.Bookmark` 对应 `regular/bookmark-simple.svg`，`Icon.Bookmarked` 对应 `fill/bookmark-simple-fill.svg`。只有清单明确登记的状态变体可以选 Fill，按需读取，保持 IconHub 的 Regular 目录和保存值不变。校验源文件、许可、状态配对与图形去重。删除 Fill 样本时覆盖率应下降，选中该库的构建应报告缺失，禁止悄悄改用 Regular。

### 尺寸与颜色

`size` 是可选的组件属性，省略时使用 `md`。档位 `xs/sm/md/lg/xl/2xl` 分别对应 12/14/16/20/24/32 px。业务侧可用 Tailwind 或 Salon 覆盖。以下计算值按默认 Tailwind 间距和 16px 根字号举例。

| 调用                                          | 预期尺寸                             |
| --------------------------------------------- | ------------------------------------ |
| `<Icon.Close />`                              | 16 × 16                              |
| `<Icon.Close size="lg" />`                    | 20 × 20                              |
| `<Icon.Close size="lg" className="size-6" />` | 24 × 24                              |
| `<Icon.Close className="size-4 md:size-6" />` | 默认 16 × 16，达到 md 断点后 24 × 24 |

优先级为生效的 CSS 尺寸、显式 size、默认 md。生成组件把档位换算为根 SVG 的 width 和 height 展示属性，原样传递 className。避免用内联 style、强制优先级或额外的默认 size-* 类锁定尺寸。验收读取浏览器计算宽高，同时覆盖响应式、Hover 和 Salon 场景，检查宿主全局 SVG 规则。保持 viewBox 比例，图标尺寸不决定按钮点击区域。

仅用 Omit 不能拒绝含有额外属性的变量展开。目标类型同时声明可选的 never 属性。

```ts
type Forbidden = 'width' | 'height' | 'weight' | 'provider'
type TIconProps = Omit<SVGProps<SVGSVGElement>, Forbidden | 'size'> & {
  [K in Forbidden]?: never
} & { size?: TIconSize }
```

生成组件在运行时取出 size，剔除四个禁用属性，再把其余属性传给根 SVG，最后设置内部计算的宽高。只接受尺寸表自身声明的字符串键。JavaScript 调用传入 null、数字、未知字符串或 toString 等原型成员名时均回到 md。不要把 size 或 Provider 参数写入 DOM。品牌徽章保留自然宽高比。

允许消费者通过 className 或 style 设置 CSS 尺寸。优先用 Salon 或 Tailwind。显式 `style={{ width: 32 }}` 是合法的 CSS 覆盖，仅改变宽度，不自动同步高度。需要正方形时同时设置两轴或使用 size-*。生成组件本身不写内联尺寸。

未启用 `exactOptionalPropertyTypes` 时，`width={undefined}` 可能通过类型检查。保留此边界用例，断言运行时仍使用组件计算的宽度，不依赖该编译选项兜底。

验收同时覆盖直接传参、变量展开和绕过类型的 JavaScript 调用。例如 `const props = { className: 'size-6', width: 100 }` 配合 `<Icon.Close {...props} />` 应在类型检查时报错。绕过类型后 SVG 宽高属性仍为 16，CSS 计算尺寸为 24。逐个验证 height、weight、provider 和错误档位，确认合法的 aria 属性与事件仍能透传。

- 填充或描边按源图形使用 `currentColor`，保留 `fill="none"` 和原始线宽。消费方用 `fg`、Rainbow 或交互状态传色。迁移时检查旧的 `fill` 类，尤其是描边图标。装饰图标对辅助技术隐藏，纯图标按钮由按钮提供可访问名称。

### 按需打包与应用隔离

- 源码只允许静态成员和显式有限组件表。Lint 与转换共享导入绑定解析，禁止计算索引、枚举、展开、解构、整体传参或再导出。业务直引单文件报错。构建内部按需导入不受源码禁令影响。
- 每个宿主都在扫描聚合入口前完成转换。开发预构建、HMR、SSR、预渲染和测试均须覆盖。若模块数随库大小增长，修复转换并重新验证。详见[入口实验](implementation.md#入口与开发性能实验)。
- [Widget](../../../frontend/widget/src/components/Launcher.ts) 从 `@groupher/icons/svg/site/Close.svg?raw` 读取构建时已验证的完整 SVG。?raw 仅表示 Vite 文本导入。保留 Lit 和 Shadow DOM，检查旧 fill、stroke 样式，不引入 React 或 JSX runtime。
- [Inspire Me](../../../frontend/inspire-me/src/components/FeedbackPage/PostItem.tsx) 使用 Icon.OpenExternal、Icon.ChatCircle、Icon.CaretUp，验证按钮名称、尺寸与外链。所有宿主验证实际分发的许可。
- Gallery 允许全量浏览。复制结果必须符合业务 Lint。仅本地开发提供引用位置和报告，公网构建排除 Audit 模块、报告和服务端接口。

### Logo 与主题

每个品牌条目声明展示方式、来源、许可和可用变体。切换系统图标库不改变品牌外观。

| 类型                 | 本地渲染                           | 静态资源用法                                              |
| -------------------- | ---------------------------------- | --------------------------------------------------------- |
| 原色，如 Codex、微信 | 保留填充、渐变，必要时增加中性底色 | 独立 SVG 图片                                             |
| 单色，如 OpenCode    | 继承 `currentColor`                | CSS Mask 配合 `background-color: currentColor`，验证 CORS |
| 明暗双版本           | 宿主传入实际主题，选择对应资源     | 按主题选择不同 URL，避免主题与系统偏好不一致              |

清单指定内联品牌，其余固定品牌通过同源 /icons/logos.sprite.svg 加载。外部图片不继承页面颜色。集中服务使用根路径 /logos.sprite.svg，更新和回滚见[发布流程](implementation.md#发布与回滚)。保留原始许可，验证导出后的渐变引用、对比度及加载失败时的可读名称。

### IconHub

文档侧边树的文件、链接和置顶项保留完整 Marker 结构，包括 type、provider、name、src 和可选 appearance。用户自选的 dev 技术品牌与产品固定 Logo 可共用素材，不能互换保存值。保留单文件与 Sprite 两种资源形式。外部 SVG 的 `<use>` 存在跨域限制，宿主将 /icons/* 代理到图标域名根路径。目录首次打开才读取，保存值不含哈希。系统操作不走这条加载链路。

## Gallery

| 页面       | 使用方式                                                                        |
| ---------- | ------------------------------------------------------------------------------- |
| Site Icons | 按用途、语义名、别名检索。切换明暗背景与尺寸。点击复制带类型的 JSX              |
| Logos      | 按品牌分类查看原色、单色及明暗变体，展示来源与许可                              |
| IconHub    | 按图标库浏览原始素材，明确区分可自选图形与已批准的系统语义                      |
| Compare    | 同一语义横向比较各库，在 Sidebar、Drawer、Button 和工具栏中预览。缺失项显式标出 |
| Audit      | 列出重复候选、未引用项、直接导入、待迁移项与无法解析的动态用法                  |

详情抽屉显示语义、源文件、尺寸预览、引用位置和复制入口。统计按业务调用点计数，单独标注测试、示例和动态候选。展示页切换图标库只影响预览。新增图标遵循[查重和归类流程](authoring.md)。引用位置与源码信息仅面向内部开发环境。

### 覆盖率与成本

以清单要求的语义及状态变体总数为分母，成功解析且源文件存在的映射数为分子。逐库列出已覆盖、缺失及覆盖率。去重后的源文件数单独统计。查看单图标的原始、优化后 SVG 和生成组件字节数、复用来源、引用次数、宿主与首屏路由。未测数据标记为待测，单图标压缩结果不代替整页构建测量。
