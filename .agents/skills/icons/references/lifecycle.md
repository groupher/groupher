# 图标新增、删除与移动

以下是维护示例。先确认实际需求、调用方和保存值，再选对应的操作。

## 选择实际源文件

首轮生成命令与目标构建次序见[构建流程](../../../../docs/icon/roadmap/implementation.md#构建流程)。运行前确认 checkout 的 package.json、exports、宿主插件和扫描规则，下面的路径相对 frontend/icons。

| 类型      | 首轮独立包                                     | 长期维护入口                                  |
| --------- | ---------------------------------------------- | --------------------------------------------- |
| Site      | site/catalog.json、site/config.json 和锁定依赖 | 同一语义清单，映射到 providers 的已审核 SVG   |
| 固定 Logo | logos/catalog.json 与分类 TSX                  | 清单和分类 SVG，自动生成组件、单文件及 Sprite |
| IconHub   | raw 素材、许可和 iconhub 路径                  | providers 清单的可选范围和素材，自动发布目录  |
| Devicon   | iconhub/dev.ts 和 jsDelivr                     | providers/devicon 与自托管资源，保存身份不变  |
| Artwork   | artwork 专用组件                               | artwork 清单和 SVG，派生 React 和标准 SVG     |

## Site 系统图标

### 新增

例如工作区新增一个与团队邀请语义不同的「直接加入成员」操作。先找已有 `AddMember`、`InviteMember` 和 `user-plus`。如果 `AddMember` 已经表达同一个动作，复用该语义，目标写法为 `<Icon.AddMember />`。确实需要单独语义时，用 `find` 返回的实际 `expectedVersion` 组成提案。下面的 `AddWorkspaceMember` 是演示名称，用 `user-plus` 复用同一张图。

```json
{
  "expectedVersion": "<替换为 find 返回的值>",
  "entry": {
    "name": "AddWorkspaceMember",
    "category": "actions",
    "description": "直接将成员加入工作区",
    "keywords": ["加入工作区", "add workspace member"]
  },
  "mappings": { "phosphor": "user-plus" }
}
```

将提案保存为 `.playwright/icon-proposal.json`，运行 `node frontend/icons/scripts/author.mjs apply .playwright/icon-proposal.json`。默认库的映射应能生成。有状态配对时一并申请缺失的状态项，按主 Skill 的规则登记 `:fill` 和 `pair`。

### 删除或移动

- **移除废弃语义**。例如某个旧操作已统一为 `Close`。先迁移调用与测试里的旧名称，核对配置表、动态引用和状态配对，再从 `entries` 和每个 Provider 的映射移除旧名称。有配对时，同时修订仍保留状态的配对。其他语义仍使用的原图继续保留。运行 Site 生成命令，确认旧导出消失。
- **移动分类**。例如维护者确认将一个已存在的操作归入 `navigation`。只改该条目的 `category`，保留 `name`、Provider 映射和业务导入，再生成并查看 Gallery 的分类。重命名是另一种变更，需要同步修改调用、映射键和配对名称。
- `author.mjs apply` 可新增、补关键词和补映射。已登记条目的分类调整或删除应修改正式清单，完成后立即运行生成命令。按同一批次更新源清单和生成物，生成脚本内部的锁负责生成和发布。手工编辑源文件的步骤需要排除并发编辑并核对差异。

## 固定 Logo

### 新增

先查清单中的品牌名和变体，用 `inspect-logo` 校验候选 SVG，记录正式来源、版本及许可。把原生 SVG 放进对应分类目录，源文件名采用小写短横线，在清单中分别登记 PascalCase 组件名和源文件路径。

根据实际渲染需求选择分发方式。登录页等需要直接渲染的入口可设置 `"inline": true`，例如 GitHub。适合共享缓存的品牌可使用同源雪碧图，例如 WeChat。

Dash 的分析集成列表和设置弹窗通过 [ProviderLogo](../../../../frontend/core/unit/DsbThread/ThirdPart/ProviderLogo.tsx) 共用一张组件表，由 `provider` 选择 `Logo.GoogleAnalytics` 等静态成员。五个品牌均登记在 `platforms`，采用内联渲染。

运行 `node frontend/icons/scripts/generate-site.mjs` 生成组件和 SVG，再检查实际入口的尺寸、配色和无障碍名称。

### 删除或移动

- **移除废弃标识**。例如某个商店徽章的入口已经撤掉。用导出名查业务、Gallery、配置表和测试。调用方调整完成后，同一批次删除清单条目及其源图形，再生成，确认旧导出和旧雪碧图 symbol 都消失。其他条目共用的许可声明保留。
- **移动分类**。例如把一个标识从 `social` 调整到 `platforms`。移动源图形，同步修改清单的 `category` 和 `path`。如许可文件也移动，同步改 `licenseFile`。保留名称即可保留业务导入和 symbol ID。如果只是把固定品牌改为登录平台内联，调整清单的 `inline`，无需为此移动分类目录。重新生成后确认组件和雪碧图的实际渲染方式。

## IconHub 自选图标

- **新增候选素材**。例如把已核验许可的 Phosphor 源图纳入已锁定来源，目标路径为 `providers/phosphor/regular/<name>.svg`，并登记可选范围。使用规范的小写文件名并保持 Provider 上游版本、许可记录相符。生成索引和同步素材后，在 Marker 选择器验证雪碧图，在实际保存并刷新后验证单文件 Mask、颜色和已有保存值。首轮工具更新上游素材快照时使用 `pnpm generate:icons --refresh` 并审查整批差异。
- **减少候选并评估旧记录**。例如下架一个重复的 `lucide/file-text` 选项。先查该 `provider/name/src` 是否已存入业务数据以及是否被 Site 的配置引用。仓库扫描只覆盖源码。持久化引用需要业务数据证据。仍有保存记录时，保留其旧地址，若现有索引生成无法仅隐藏候选，则先完成相应的候选规则或显式迁移，再删除资源。
- **移动或重命名素材**。例如把用户已选的 Lucide 图标换到 Phosphor。Provider、文件名和路径是已保存身份的一部分。需核实目标图形、迁移已保存的 `provider/name/src` 并验证 `appearance` 保留。不能把同名图形当成自动替换。局部移动只涉及生成或同步目标时，保留原有公开路径和 symbol ID。
- **Devicon 示例**。新增技术选项时，核对 dev 的名称和地址解析。切换自托管后核对清单、许可和真实响应，确认没有 jsDelivr 请求。减少或重命名时核对已有 `dev` 保存值及实际图片 URL。固定 GitHub 登录 Logo 和用户自选 GitHub 分别验收。Emoji 由既有 Marker 和 Twemoji 渲染流程处理，新添或隐藏选项从该选择器的数据源入手。

## Artwork 专用图形

- **新增**。例如为落地页增加一幅仅该场景使用的插图，在 `artwork` 新增经安全检查的 SVG 并登记清单，由生成器提供组件，并在产品页面直接从 `@groupher/icons/artwork/<名称>` 导入。检查颜色、比例和重复实例。
- **删除或移动**。例如落地页撤掉 `DemoTV` 时，先移除它在页面和测试中的引用，再删除对应素材和清单条目。重组时先迁移文件和所有子路径导入。若用途改成通用操作或固定品牌，先在目标类型登记语义或许可并迁移调用，最后删除旧图稿。

## Widget 与静态资源

- 为 Launcher 增加关闭图标时先查 Close，复用已生成的标准 SVG。检查 Shadow DOM 的填充和描边、开合动画及 loader 模块，禁止再手写一份 path。
- 仅替换某个自选图形时，在已接入集中分发的环境中核对受影响库哈希、稳定的 Mask URL、清单指向的 Sprite 和旧页面。新增固定品牌不自动进入用户自选目录。不要手工编辑生成的清单或引入版本目录。

## 核对本地结果

以下命令适用于已提供对应脚本的独立包。

```sh
pnpm check:icons
pnpm test:icons
pnpm dev:icons
pnpm devhub url icons-gallery
```

Gallery 验证分类、检索、复制示例及预览。更改产品调用或资源加载方式时，再验证受影响宿主的构建和浏览器。更改自选素材时，要在真实保存后刷新验证，Gallery 的静态预览只覆盖可见素材。部署与环境边界见 [分发契约](../../../../docs/icon/roadmap/target.md#公网路径与独立发布)。
