# Groupher Icons

> 状态：current

本目录归属系统 SVG、固定 Logo 和自选素材的目录及路径契约。React 只进入 Site、Logo
和插图入口。OAuth 和开发平台 Logo 由组件内联渲染，其余固定 Logo 引用同源 SVG 雪碧图。IconHub 的素材和路径契约可独立使用。Gallery 是本包的独立消费者。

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
可以直接用归档产物采集。配置中的登录凭据由环境变量传入。

用同版本测量工具采集基线与候选后，传入 `--baseline`、`--candidate`、`--out` 和
`--strict` 比较。校验包括各自的源码和工具指纹、构建输入、上游报告、
同条件的浏览器记录及路由交互断言。缺少路由、未完成的交互和无法归因的请求会阻止通过。
CI 在 PR 中用真实生产产物比较 Landing 和 Widget，完整的 SSR 路由验收需要提供隔离数据与环境。
完整口径见[实施计划](../../docs/icon/roadmap/implementation.md)。
