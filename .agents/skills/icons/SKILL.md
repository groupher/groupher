---
name: icons
description: 在 Groupher 新增、删除、移动或复用系统图标、Logo、自选图标和专用图形时，核对语义、素材和调用位置。
---

# Groupher Icons

先查阅[当前入口](../../../docs/icon/README.md)和[新增图标决策](../../../docs/icon/roadmap/authoring.md)。阅读控件的实际动作、按钮的无障碍名称、附近用法及保存值。系统操作用 Site，固定品牌用 Logo，用户保存的选择用 IconHub。GitHub 登录与文档节点自选 GitHub 分别核对两个入口。

## 查重和归类

在仓库根目录运行下列命令。

```sh
node frontend/icons/scripts/author.mjs find Close
node frontend/icons/scripts/author.mjs find user-plus
node frontend/icons/scripts/scan-usage.mjs --out .playwright/usage-report.json
node frontend/icons/scripts/scan-usage.mjs --check .playwright/usage-report.json
```

每次准备变更时重新执行查询和扫描。旧报告仅在输入指纹、扫描范围、格式和依赖报告仍匹配时可用；目录刚加入的条目也要纳入查重。正式分类和语义来自 [catalog.json](../../../frontend/icons/site/catalog.json)。

- 同一动作复用已有名称，例如关闭抽屉用 Close。
- 不同动作可以复用同一图形，例如 AddMember 与 InviteMember、Plus 与 Create。
- 用途不明时说明候选和触发条件，例如方向箭头与返回。由维护者确认用途、分类和品牌变体。
- 品牌先确认已有变体、来源、版本和许可，再按 Logo 分类登记。使用 `node frontend/icons/scripts/author.mjs inspect-logo .playwright/candidate.svg` 检查原始素材的脚本、事件、外部引用、全局样式和局部引用；同页多实例的渐变、遮罩及裁剪引用须通过 SSR 和水合检查。许可无法核实的素材交由维护者复核。
- 自选素材校验 Provider、name、src 和 appearance 的保存、读取及渲染链路。已有用户选择通过 IconHub 渲染。

## 新增、删除和移动

直接打开[分类维护示例](references/lifecycle.md)，按 Site、固定 Logo、IconHub/Devicon 或 Artwork 选对应的操作。先查当前清单和调用方，再按示例更新源与生成物。删除或移动自选图标前还要确认已保存的 Provider、名称和路径是否需要保留。

## 写入与验收

`find` 返回候选和 `expectedVersion`。新语义用包含 `expectedVersion`、`entry` 和 `mappings` 的 JSON 提案。entry 字段沿用正式清单，mappings 以 Provider 为键，值为同库 SVG 的源文件名。明确允许 Fill 的状态使用 `:fill` 并登记其配对。成对新增时用一个 `entries` 数组提交两条 `{ entry, mappings }`。为已有语义补齐 Provider 时保留原条目的语义并登记缺失映射。已有语义或来源发生冲突时交由维护者判断。

```sh
node frontend/icons/scripts/author.mjs apply .playwright/icon-proposal.json
node frontend/icons/scripts/generate-site.mjs --check
node frontend/icons/scripts/scan-usage.mjs --out .playwright/usage-report.json
```

写入命令共用工作区锁。版本冲突时重新运行 find，再依据最新结果复用或提交新的提案。生成失败后查看具体名称、Provider 和源文件。异常终止后由下一次运行恢复中断的发布，恢复遇到外部修改时保留当时的记录供核对。

调用迁移后验证受影响宿主的类型、图标尺寸、无障碍名称、浅深色和实际交互。检查引用和生成差异。分类变更、默认 Provider 切换和发布由维护者负责。
