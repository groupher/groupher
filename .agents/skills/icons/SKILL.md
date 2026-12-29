---
name: icons
description: 在 Groupher 新增、复用、删除、移动或审查图标、Logo、Marker 与插图时使用。核对清单、React 或 Lit 入口、SVG 生成、引用和分发。
---

# Groupher Icons

先查阅[当前入口](../../../docs/icon/README.md)和[新增图标决策](../../../docs/icon/roadmap/authoring.md)。阅读控件的实际动作、按钮的无障碍名称、附近用法及保存值。系统操作用 Site，固定品牌用 Logo，用户保存的选择用 IconHub。GitHub 登录与文档节点自选 GitHub 分别核对两个入口。

## 先识别分支能力

结合[目录与接口](../../../docs/icon/roadmap/architecture.md)和[构建与发布](../../../docs/icon/roadmap/implementation.md)核对实际文件。源码 API、素材目录和线上分发可能分批切换，三者分别确认。

- 缺少 frontend/icons/package.json 时按迁移前的调用和资源查重，不运行下列独立包命令，不创建第二套清单。实施独立包后续任务时先确认首轮集成基线。
- 首轮分支的单图标子路径只用于历史维护和性能对照。第二轮业务引用同时通过 AST 检查、Vite 按需转换和引用审计。
- React 业务统一使用以下形式。只允许静态成员和有限组件表。禁止业务直引单图标、别名、解构、计算索引、遍历、展开、命名空间传参与再导出。生成器、转换结果和 Gallery 全量浏览按职责豁免。

```tsx
import * as Logo from '@groupher/icons/logos'
import * as Icon from '@groupher/icons/site'

const close = <Icon.Close />
const brand = <Logo.Codex />
```

- 系统组件用 size、Tailwind 或 Salon 调尺寸，不传 width、height、weight、provider。按钮提供无障碍名称。Widget 用 `@groupher/icons/svg/site/Close.svg?raw` 导入可信图形，不带入 React 或远程字符串。Inspire Me 遵循 React 规则。
- 只编辑正式来源。providers 存放上游快照，generated 下的文件由工具维护。Logo 和 Artwork 按清单及生成器要求维护原生 SVG，开始前检查该条目对应的源文件。Vite 的 ?raw 导入读取构建时校验的标准 SVG。

## 查重和归类

以下命令从仓库根目录执行。新建 worktree 时先按 [GrStack 工作区依赖准备](../grstack/SKILL.md#prepare-worktree-dependencies) 确认本地 workspace 依赖已安装，再运行查重或生成脚本。

```sh
node frontend/icons/scripts/author.mjs find Close
node frontend/icons/scripts/author.mjs find user-plus
node frontend/icons/scripts/scan-usage.mjs --out .playwright/usage-report.json
node frontend/icons/scripts/scan-usage.mjs --check .playwright/usage-report.json
```

每次准备变更时重新执行查询和扫描。旧报告仅在输入指纹、扫描范围、格式和依赖报告仍匹配时可用。目录刚加入的条目也要纳入查重。正式分类和语义来自 `frontend/icons/site/catalog.json`。

- 同一动作复用已有名称，例如关闭抽屉用 Close。
- 不同动作可以复用同一图形，例如 AddMember 与 InviteMember、Plus 与 Create。
- 用途不明时说明候选和触发条件，例如方向箭头与返回。由维护者确认用途、分类和品牌变体。
- 品牌先确认已有变体、来源、版本和许可，再按 Logo 分类登记。使用 `node frontend/icons/scripts/author.mjs inspect-logo .playwright/candidate.svg` 检查原始素材的脚本、事件、外部引用、全局样式和局部引用。同页多实例的渐变、遮罩及裁剪引用须通过 SSR 和水合检查。许可无法核实的素材交由维护者复核。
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

Site 提案与生成器共用工作区锁。对尚未接入事务的操作，避免并发手工修改并在写入前复核输入。版本冲突时重新运行 find，再依据最新结果复用或提交新的提案。生成失败后查看具体名称、Provider 和源文件。异常终止后由下一次运行恢复中断的发布，恢复遇到外部修改时保留当时的记录供核对。

调用迁移后验证受影响宿主的类型、图标尺寸、无障碍名称、浅深色和实际交互。检查引用和生成差异。分类变更、默认 Provider 切换和发布由维护者负责。

## 按改动选择验证

- 仅使用已有图标时，检查类型、Lint、宿主主题和真实交互。改清单、源图和生成器时补齐生成一致性、许可、重复实例、水合和引用审计。新增品牌校验每条局部引用及随产物分发的许可。
- 修改转换时覆盖预扫描、HMR、SSR、预渲染和生产客户端。核对未用图形裁剪、独立系统请求为零、首屏 gzip 和 Brotli 分别不增长。单文件性能对照仅用于实验。
- 修改静态资源时检查清单、稳定地址、受影响库的 Sprite、旧会话和回滚。公网站点根路径无 /icons 前缀，目标业务代理保留 /icons/*。先验证集中服务是否已接入。只部署 Gallery 不代表已切换业务。未获授权不得发布、改 DNS 或写生产数据。
