# Groupher Icons

> 状态：current

本目录归属系统 SVG、固定 Logo 和自选素材的目录及路径契约。React 只进入 Site、Logo
和插图入口。IconHub 的素材和路径契约可独立使用。Gallery 是本包的独立消费者。

| 入口                           | 目录                             | 主要职责                            |
| ------------------------------ | -------------------------------- | ----------------------------------- |
| `@groupher/icons/site/Close`   | [site](site)                     | 按语义生成的组件和物理图形去重      |
| `@groupher/icons/logos/GitHub` | [logos](logos)                   | 保留品牌外观与局部 SVG 定义         |
| `@groupher/icons/iconhub`      | [iconhub](iconhub)               | 自选图标的名称、Provider 和稳定路径 |
| `@groupher/icons/types`        | [types](site/generated/types.ts) | 系统尺寸、属性、语义名称和品牌类型  |
| Gallery                        | [app](app)                       | 浏览、对照、搜索、复制及审计        |

在仓库根目录运行下列命令。默认 Provider 由 [config.json](site/config.json) 决定。
从[维护规则](../../.agents/skills/icons/SKILL.md)开始添加或复用系统图标。

```sh
pnpm --filter @groupher/icons run generate
node frontend/icons/scripts/check-logos.mjs
pnpm generate:icons
pnpm sync:icons
pnpm check:icons
pnpm test:icons
```

系统和自选素材用不同的生成入口。系统图标由锁定的 SVG 包生成，业务只加载引用到的组件。
自选素材源保存于 [raw](raw)，同步命令为各宿主保留单文件和 Sprite 两种同源 URL。

## 生成报告

```sh
mkdir -p .playwright/icons-refactor/current
node frontend/icons/scripts/generate-site.mjs --check --report=.playwright/icons-refactor/current/coverage-report.json
node frontend/icons/scripts/scan-usage.mjs --out .playwright/icons-refactor/current/usage-report.json
node frontend/icons/scripts/bundle-build.mjs --out .playwright/icons-refactor/current
node frontend/icons/scripts/measure-bundle.mjs \
  --artifacts .playwright/icons-refactor/current/artifacts \
  --graphs .playwright/icons-refactor/current/build \
  --snapshot .playwright/icons-refactor/current/source-snapshot.json \
  --out .playwright/icons-refactor/current/bundle-report.json
```

比较两个已采集的快照时传入 `--baseline`、`--candidate` 和 `--strict`。各路由应有
一致比较条件的浏览器记录，并有模块和零引用对照用于独立图标请求归因。静态预加载、未捕获
浏览器响应或未归因请求按待测处理。完整口径见[实施计划](../../docs/icon/roadmap/implementation.md)。
