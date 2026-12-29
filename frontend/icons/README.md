# Groupher Icons

> 状态：current

本目录归属系统 SVG、固定 Logo 和自选素材的目录及路径契约。React 只进入 Site、Logo
和插图入口。OAuth 和开发平台 Logo 由组件内联渲染，其余固定 Logo 引用同源 SVG 雪碧图。IconHub 的素材和路径契约可独立使用。Gallery 是本包的独立消费者。

| 入口                                     | 目录                           | 主要职责                                           |
| ---------------------------------------- | ------------------------------ | -------------------------------------------------- |
| `@groupher/icons/site`                   | [site](site)                   | 通过 `Icon.*` 消费系统语义，构建前转换为内部子路径 |
| `@groupher/icons/logos`                  | [logos](logos)                 | 通过 `Logo.*` 消费品牌，保留比例和局部 SVG 定义    |
| `@groupher/icons/svg/site/Close.svg?raw` | [系统 SVG](generated/svg/site) | Lit 从构建输入取得已校验的 SVG 文本                |
| `@groupher/icons/iconhub`                | [iconhub](iconhub)             | 自选图标的名称、Provider 和稳定路径                |
| `@groupher/icons/types`                  | [类型](generated/types)        | 系统尺寸、属性、语义名称和品牌类型                 |
| Gallery                                  | [app](app)                     | 浏览、对照、搜索、复制及开发审计                   |

## 品牌源文件与站点标识

[品牌清单](logos/catalog.json) 的 `path` 使用分类目录和小写短横线文件名，`name` 使用 PascalCase。
例如 `product/groupher-lite.svg` 对应 `Logo.GroupherLite`。生成的组件、SVG 子路径和 Sprite ID 仍以 `name` 为准。

导航和页脚使用带外框的 [Groupher](logos/product/groupher.svg)，小尺寸入口和 Favicon 使用
[GroupherLite](logos/product/groupher-lite.svg)。两者都内联渲染。社区自定义标识继续使用社区配置。

修改 Groupher 源图后，在仓库根目录运行 `node frontend/icons/scripts/generate-site.mjs`，再运行
`node frontend/icons/scripts/groupher-assets.mjs`，将无框版 ICO 同步到 Landing、Community、Dash、
Apply 和开发网关。脚本也同步 Landing、Dash 的品牌 PNG，加 `--check` 可校验这些产物。
Dash 的 `/groupher.png` 也供 MCP OAuth 使用。

## Landing 插图

首页和 Pricing 专用 SVG 放在 [landing](landing) 中。源文件使用小写短横线，
在 [Landing 清单](landing/catalog.json) 登记 PascalCase 组件名和源文件路径。
首页通过 `@groupher/icons/landing/LandingForum` 一类入口使用生成的 React 组件。
其他应用也使用的插图和旗帜继续由 [artwork](artwork) 管理。

首屏的 Forum、Kanban 和 Changelog 共用 `--landing-sticker-accent`。需要随壁纸调整时，在
`.landing-stickers` 或其父级设置这个 CSS 变量即可覆盖深浅主题的默认紫色。

## 生成与检查

在仓库根目录运行下列命令。默认 Provider 由 [config.json](site/config.json) 决定。
从[维护规则](../../.agents/skills/icons/SKILL.md)开始添加或复用系统图标。

```sh
pnpm --filter @groupher/icons run generate
pnpm generate:icons
pnpm sync:icons
pnpm check:icons
pnpm test:icons
```

已审核的上游 SVG 归档在 [providers](providers)。Site 按清单生成 React、标准 SVG
和类型，IconHub 按自选范围生成目录。普通构建从本地素材生成，业务宿主只加载引用的系统图标。
Widget 从 SVG 子路径读取文本。Inspire Me 的反馈外链、评论与投票通过 `Icon.*` 复用系统语义。

## 生成报告

先通过宿主的正常生产构建生成路由树等构建输入。若采集时发现生成文件有变化，
检查采集前后的源码快照，再用已稳定的输入重新构建。每次构建使用新的目标目录。

```sh
node frontend/icons/scripts/bundle-build.mjs --out .playwright/icons-refactor/current
node frontend/icons/scripts/bundle-build.mjs --zero --out .playwright/icons-refactor/current-zero
node frontend/icons/scripts/generate-site.mjs --check --report=.playwright/icons-refactor/current/coverage-report.json
node frontend/icons/scripts/scan-usage.mjs --strict --out .playwright/icons-refactor/current/usage-report.json
node frontend/icons/scripts/measure-bundle.mjs \
  --capture .playwright/icons-refactor/browser-profiles.json \
  --artifacts .playwright/icons-refactor/current/artifacts \
  --graphs .playwright/icons-refactor/current/build \
  --snapshot .playwright/icons-refactor/current/source-snapshot.json \
  --coverage .playwright/icons-refactor/current/coverage-report.json \
  --usage .playwright/icons-refactor/current/usage-report.json \
  --zero .playwright/icons-refactor/current-zero \
  --out .playwright/icons-refactor/current/bundle-report.json
```

`--capture` 接收按[路由 ID](scripts/bundle-routes.json)组织的浏览器采集配置。SSR 路由需要
可访问的隔离生产环境，或指向受控本地测试数据的归档 Worker 回放。Landing 和 Widget
可以直接用归档产物采集。Inspire Me 用同批 Worker 构建产物中的反馈数据回放，
使用 [归档采集配置](scripts/bundle-artifact-profiles.json) 访问反馈首页及平台列表。
配置中的登录凭据由环境变量传入。

用同版本测量工具采集基线与候选后，传入 `--baseline`、`--candidate`、`--out` 和
`--strict` 比较。校验包括各自的源码和工具指纹、构建输入、上游报告、
同条件的浏览器记录及路由交互断言。缺少路由、未完成的交互和无法归因的请求会阻止通过。
CI 在 PR 中用真实生产产物比较 Landing 和 Widget，完整的 SSR 路由验收需要提供隔离数据与环境。
完整口径见[实施计划](../../docs/icon/roadmap/implementation.md)。
