# Icons 长期架构与验收

> 状态：planned

[模块入口](../README.md) · [目录与接口](architecture.md) · [复审与实施任务](handoff.md)

## 决策与起点

业务 React 统一写 `<Icon.Close />` 和 `<Logo.Codex />`。构建工具按静态成员拆成单图标导入，Lint 在提交前和 CI 中强制执行。Lit 使用同源生成的标准 SVG。系统操作随代码内联，静态素材由 [icons.groupher.com](https://icons.groupher.com/) 集中发布。

[PR #637 的 bde94398](https://github.com/groupher/groupher/tree/bde94398ade4c1b1cd7d8c613c20389484c24c5e/frontend/icons) 是复审基点。该候选业务使用单文件导入，扫描器拒绝聚合入口。Gallery 已独立上线，产品仍分别构建和同步资源，Devicon 走 jsDelivr。合并该 PR 不会自动启用下文的转换、Lint、集中分发或新宿主接入。实施前重新核实合并状态和实际基线。

## 一个图形从哪里来

| 位置（相对 frontend/icons）                     | 唯一维护内容                                                      | 派生结果                             |
| ----------------------------------------------- | ----------------------------------------------------------------- | ------------------------------------ |
| site/catalog.json、site/config.json             | 语义名、关键词、配对、Provider 映射与当前选择                     | 系统组件、标准 SVG、类型             |
| providers/                                      | 由锁定的第三方来源同步的 SVG 快照、版本、许可、可选范围和来源清单 | Site 输入、用户可选的单文件和 Sprite |
| logos/、artwork/                                | 按分类存放原生 SVG，清单登记名称、来源、许可、变体与展示方式      | 组件、标准 SVG、品牌 Sprite          |
| iconhub/                                        | 用户选择值、路径解析、清单读取与校验契约                          | 供 Core 的选择器和渲染器使用         |
| generated/react、generated/svg、generated/types | 生成器独占，禁止手改                                              | 按包子路径暴露，消费者不依赖内部目录 |
| app/、scripts/、tests/                          | Gallery、生成发布工具、回归测试                                   | 公网站点、开发审计和发布证据         |

将现有 raw 素材归入 providers，记录可复现的上游输入。普通构建离线读取已审核快照，只有明确刷新素材时访问上游。系统与自选素材重用同一份 Provider SVG，但可选范围独立。默认 Phosphor Regular，Fill 仅用于已登记状态。切换 Provider 前验证完整映射、状态配对及许可，缺项阻止发布。多个语义可共享同一图形，禁止根据路径相同自动合并语义。

例如 Close 映射到 Phosphor Regular 的 x.svg。生成器从一个源文件输出 React 组件和可直接打开的 Close.svg。将现有品牌 TSX 转为原生 SVG 时保留 viewBox、比例、颜色、渐变和局部引用。拒绝脚本、事件、外部引用和影响页面的样式。内联实例隔离 ID，Sprite 内按 symbol 隔离，覆盖重复渲染、SSR 和水合。许可不明的新增或扩大发布素材须先完成来源复核。

## 业务接口与强制检查

```tsx
import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

export function CloseButton({ onClose }: { onClose: () => void }) {
  return (
    <button type='button' aria-label='关闭' onClick={onClose}>
      <Icon.Close size='lg' className='size-6' />
    </button>
  )
}

export const brand = <Logo.Codex />
```

允许 `const Toggle = expanded ? Icon.Collapse : Icon.Expand` 和 `const actions = [{ key: 'copy', Glyph: Icon.Copy }]`。系统默认 md 为 16px，lg 为 20px，根 SVG 展示属性允许 Tailwind、Salon 和显式 CSS 覆盖。保留 currentColor、响应式和悬停态。类型和运行时拒绝外传 width、height、weight、provider，非法 size 回退 md。品牌保留原始宽高比。

| 规则           | 允许                                                                  | 必须报错                                                                             |
| -------------- | --------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| React 业务导入 | 固定别名 Icon、Logo 的命名空间导入                                    | 默认或具名导入、其他别名、业务直引单文件、私有生成路径、绕道导出、动态导入与 require |
| 引用           | JSX 静态成员、有限条件表达式、显式组件表                              | Icon[name]、Icon['Close']、解构、枚举、展开、把整个命名空间赋值或传参                |
| 边界           | 类型从 types 获取，专用插图走 artwork，用户素材走 iconhub，Lit 走 svg | 从 Core 反向引入业务逻辑、Widget 引入 React、产品打包 Gallery 或整套 Provider        |

将规则接入仓库 Lint、编辑器可用的检查和 CI。对源码做基于作用域的 AST 分析，诊断包含文件、行列、违规表达式及替代写法。Lint、引用审计和转换复用绑定识别逻辑。现有 check-import.mjs 的聚合禁令必须同步更新。Gallery 全量枚举、生成器、专门测试夹具和转换后的内部模块按明确目录及用途豁免。禁止给业务目录整体放行。Gallery 的复制示例、Skill 和脚手架同步改为统一 API。

### 构建前转换

在 Vite 导入分析、依赖预构建扫描和聚合入口解析前处理实际消费源码，包括跨 workspace 的 Core。覆盖 dev、HMR、生产 client、SSR、预渲染和测试。逐个验证扫描阶段，不能只验证最终产物。转换示意如下。

```tsx
// 业务源码
import * as Icon from '@groupher/icons/site'
const glyph = <Icon.Close />

// 内部结果，仅供构建使用
import IconClose from '@groupher/icons/site/Close'
const glyph = <IconClose />
```

只改绑定到指定导入的引用。处理局部同名遮蔽、现有变量冲突、类型引用、重复使用、非 JSX 静态成员、源码映射和热更新。保留 TypeScript 自动补全与未定义成员报错。复用现有单文件去重能力，不能产生纯系统图标共享请求。无法静态分析时给出构建错误。禁止静默回到全量入口。

## 宿主与资源加载

| 消费方                                                                                          | 最终用法                                                          | 验收重点                                                                   |
| ----------------------------------------------------------------------------------------------- | ----------------------------------------------------------------- | -------------------------------------------------------------------------- |
| Core、Community、Dash、Landing、Apply                                                           | React 统一接口，直接或经 Core 消费。Core 只组合交互、主题和持久化 | SSR、水合、预渲染、独立请求、每个宿主的许可                                |
| [Inspire Me 的 PostItem](../../../frontend/inspire-me/src/components/FeedbackPage/PostItem.tsx) | 外链、评论、投票分别复用 OpenExternal、ChatCircle、CaretUp        | 保持原尺寸、颜色、点击区和名称，加入体积与发布检查                         |
| [Widget 的 Launcher](../../../frontend/widget/src/loader/launcher.ts)                           | Close 和消息入口使用标准 SVG，沿用 Lit 与 Shadow DOM              | 校对描边与填充、开合动画、第三方页面嵌入，loader 与 runtime 都不引入 React |
| Gallery                                                                                         | 与产品共享清单，预览、搜索、对比、复制                            | 公网无 Audit，开发端按需加载审计，过期证据不能显示通过                     |

Widget 通过 `import closeSvg from '@groupher/icons/svg/site/Close.svg?raw'` 读取完整 SVG 字符串。这里的 ?raw 是 Vite 导入方式。包导出必须覆盖该路径并有类型声明。只允许内联构建时已校验的内容，禁止直接插入远程响应和用户输入。支持多个图元、分组和局部定义。图表、交互绘图等专用 SVG 保持原有业务归属。

## 公网路径与独立发布

| 资源       | 稳定地址示例                                                               | 更新方式                               |
| ---------- | -------------------------------------------------------------------------- | -------------------------------------- |
| Gallery    | https://icons.groupher.com/                                                | 独立构建，保留其他已发布资源           |
| 标准单文件 | /site/close.svg、/logos/figma.svg、/artwork/…                              | 文件名由清单明确映射，检查大小写碰撞   |
| 自选素材   | /phosphor/heart.svg、/lucide/bookmark.svg、/heroicons/…、/fa/…、/devicon/… | 自托管，移除运行时 jsDelivr 依赖       |
| 雪碧图     | /logos.sprite.svg、/lucide.sprite.svg                                      | 每库独立生成，保留 symbol ID           |
| 索引与声明 | /manifest.json、/licenses/…                                                | 与素材同批发布，按实际分发范围附带许可 |

以上路径相对 icons.groupher.com 根目录。公网不再叠加 /icons 前缀，不设置人工版本目录。业务宿主保留同源 /icons/*，Worker 仅代理允许的资源路径，去掉前缀后从集中静态服务读取。例如 /icons/lucide/bookmark.svg 对应 /lucide/bookmark.svg。外部 SVG use 通过同源路径加载。禁止代理 Gallery、审计接口和任意目标地址。校验 MIME、缓存头、404、缺失资源及路径边界。

产品的系统图标及指定内联品牌始终随代码发布，不读取远端清单。固定外置 Logo 直接使用同源稳定 Sprite，使用前重新验证缓存，新 symbol 必须先于引用它的业务代码上线。已加载页面不会自动替换现有 SVG。自选图标按需读取清单，存储保持 type、provider、name、src 和可选 appearance，不持久化哈希 URL。保留 dev 的逻辑路径和规范 Phosphor file-text 特判，其他 Provider 的同名图形按原选择渲染。已保存值可直接按稳定路径显示，首次打开选择器才加载目录。

### 发布一次 Logo 或自选素材

1. 例如新增 Figma 时，先查重并审核来源，将 Figma.svg 与清单放入对应品牌分类。只有进入可自选范围的素材才出现在选择器。更新图形时保持既有名称和 symbol ID。
2. PR 校验 SVG、许可、清单、生成一致性和消费测试。合入 dev 后 CI/CD 对每库独立生成单文件、Sprite、清单和许可。内容相同的文件不改变哈希。单独修改 Gallery 不能覆盖或删除资源。
3. 先上传带内容哈希的资源，例如 /lucide.sprite.a83f21c9.svg。验证字节、symbol 及许可后，再发布相互一致的稳定地址与 manifest.json，清单引用已存在的哈希文件。禁止并发任务用旧清单覆盖新发布。
4. 哈希资源长期缓存且内容不可变。稳定地址和清单通过 ETag 重新验证，更新后失效集中服务与宿主代理缓存。保留旧哈希资源覆盖仍有效的缓存、打开的会话和回滚窗口。清单请求失败时保留已验证目录或提供重试，不清空保存值。
5. 公网探测通过才算发布成功。失败时保持或恢复上一份完整清单与稳定路径，验证新旧页面均可用。删除或改名先审计代码引用与持久化值，明确迁移或阻止删除，避免悬空引用。

只改可独立分发的素材或目录时，发布 Icons 即可。新增 React 调用、内联图形变化、组件 API 或代理逻辑变化时，重建受影响宿主。按实际产物依赖触发，避免仅按目录推断共享 Provider 的影响。新增静态文件不会自动改变业务界面。

### 清单与消费示例

以下片段展示同一条自选记录的两种读取方式。清单按 Provider 给出内容寻址的 Sprite 和可选名称。哈希由实际文件内容生成。

```json
{
  "lucide": {
    "sprite": "/lucide.sprite.a83f21c9.svg",
    "icons": ["bookmark"]
  }
}
```

选择器通过同源 /icons/manifest.json 取得目录，拼出 /icons/lucide.sprite.a83f21c9.svg#lucide-bookmark。保存时仍写入稳定的 /icons/lucide/bookmark.svg。刷新后直接使用该地址作为 Mask。切换 Provider 或更新 Sprite 不需要改写已保存的路径。

## 交付验收

- 先在同一源码、工具、路由和数据条件下测单文件基准。固定生成 20 个改变引用数，再固定引用 3 个、生成 20/200/1000 个。比较未转换聚合、具名、单文件、转换后命名空间。记录冷启动模块、HMR、SSR HTML、跨路由分包和 sourcemap。转换后未使用模块不能随库规模增长。保留失败样本。
- 各宿主兼容路由首屏 JS gzip 不增长。Landing 每条路由的 Brotli 可增加至多 128 字节，其他宿主的 Brotli 不增长，系统图标独立请求为零。用零引用对照处理共享分包。另报 HTML、CSS、JS、SVG、Sprite、清单合计与真实传输量，区分冷暖缓存。单列 Inspire Me 和 Widget，不能沿用未覆盖它们的结论。
- 首屏脚本经产物校验并确认仅构建文件名的哈希不同、原始大小相同时，记录压缩差值，按同一份 JS 内容处理。
- 验证 Lint 正反例、类型、转换结果、主题与状态、无障碍名称、重复 ID、SSR 水合和断网。真实保存并刷新 Tab、Pin、文件、链接，回读 API 核对跨库选择、dev、appearance 和 file-text。检查首次打开选择器之前没有目录请求。
- 在隔离环境演练仅改一个库、并发发布、失败回滚、旧标签页、缓存重新验证、单改 Gallery 和仅改内联系统图标。核对各宿主发布触发、许可及公网 Audit 404。更新项目 icons Skill、模块 README、包与 Gallery 指南及测试。记录基线、候选 SHA 和证据，区分本地、CI、预览和生产结果。
