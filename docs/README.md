# Groupher 文档

> 状态：current

## 产品理念与设计

先读[产品总览](product/README.md)。评估方向看[愿景](product/vision.md)、[定位](product/positioning.md)和[取舍原则](product/principles.md)。设计面向成员的体验看 [Community](product/community.md)，设计团队工作看 [Workspace](product/workspace.md)。跨模块术语查[核心概念](product/concepts.md)。

## 如何查当前行为

从应用或功能的 README 查当前用法，从模块的 roadmap/ 查演进依据。[全局路线图](roadmap.md) 汇总跨模块待办。未确定归属的[问题](issues/README.md)和[想法](ideas/README.md)可独立记录。

## 应用

应用专题从下列 README 进入。宿主运行命令和未单设专题的服务见[仓库子应用清单](../README.md#子应用)。

- [`auth/`](./auth)、[`workspace/`](./workspace)、[`community/`](./community)、[`apply/`](./apply)
- [`assets-hub/`](./assets-hub)、[`import/`](./import)、
  [`converter/`](./converter)
- [`gateway/`](./gateway)、[`press/`](./press)、[`umami/`](./umami)、[`widget/`](./widget)
- [Landing 宿主](../frontend/landing/README.md)、[Inspire Me](../frontend/inspire-me/README.md)、[审核 AI Worker](../backend/review-ai-worker/README.md)
- 规划中的 [产品 MCP](./mcp/README.md)、[`ai/`](./ai)、[`posthouse/`](./posthouse)、[`risk-center/`](./risk-center)

应用划分原则及运行时边界见 [`architecture/apps.md`](./architecture/apps.md)。

## 主要逻辑链路

[`feature/`](./feature) 按业务能力组织跨前后端设计，包括 Activity、Article、Gate、
Lifecycle、Interaction、Post、Docs、Wallpaper、Reporting 和 Search。

## 工程与交付

- [图标体系](icon/README.md)收录独立图标包、品牌、自选素材和 Gallery，详见[目录与接口](icon/roadmap/architecture.md)、[构建与发布](icon/roadmap/implementation.md)和[图标维护 Skill](../.agents/skills/icons/SKILL.md)。

- [浏览器场景测试](e2e/README.md)包含 Playwright 本地与 CI 启动方式、seed 角色和跨应用场景。
- [项目规则](rules/README.md)与[验证矩阵](infra/tooling/validation.md)给出命名、边界和各类改动对应的检查。
- [`architecture/`](./architecture)：跨领域的工程规则和架构决策。
- [`infra/`](./infra)：本地开发、服务寻址、公共协议、诊断和工程工具。
- [`deploy/`](./deploy)：部署拓扑、发布、切流、回滚和生产验收。
- [`migrations/`](./migrations)：跨应用或跨框架的阶段性迁移记录。

新增产品决策进入 `product/`，实现文档优先进入所属应用或 Feature，不再按前端/后端或完成状态划分目录。

## 文档角色与命名

### 产品文档

`product/` 保存跨模块、长期有效的产品决策。记录服务对象、使用场景、取舍和未决问题，标明方向、待验证假设或提案。保留原始讨论和迁移记录的地址，双向链接到承接结论的专题。当前行为、实施进度与发布证据由所属模块维护。产品方向改变时同步更新对应专题，避免将导航占位或工作树实现写成已发布功能。

### 模块文档

[Monitor 模块指南](monitor/README.md)说明三来源记录、Stats、Summary及检测生命周期的当前用法。

模块 README 是当前用法的入口。写清作用、职责归属和架构，用真实调用展示主要链条，链接可复用的实现、消费者与代表性测试。随行为变更同步更新。较长且可独立查阅的合同使用语义文件名，如 [Gate Context](feature/gate/context.md)。小模块可由一篇 README 完整说明。

| 材料       | 归属与维护方式                                                                                                                 |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------ |
| 模块演进   | 模块的 `roadmap/` 保存设计、实施顺序和版本历史。已落地结论回收到 README 或专题合同。区分设计、工作区实现、合入和生产验收。     |
| 问题记录   | `docs/issues/` 按现象命名。需要跨轮排查或交接时记录复现、已排除原因、根因及回归证据。简单修复可直接使用现有 issue、测试与 PR。 |
| 早期想法   | `docs/ideas/` 按期望结果命名，记录受益人、问题与未决点。讨论中可暂缺模块归属；决定实施后链接到模块设计。                       |
| 跨模块演进 | 共同决策保留一份，由各模块链接。涉及分批实施、切换或恢复时使用 `migrations/`；根 `roadmap.md` 只汇总剩余事项。                 |

按实际材料创建目录。issue 或 idea 与承接它的设计、修复或验收记录互链，链接文字说明关系，原始记录保留稳定地址。当前 README 链接理解和修改本模块所需的材料。设计和历史文档标明状态与当前入口；协议本身的版本号保留原义。[Gate 样板](feature/gate/README.md)

## 状态约定

以下五种状态用于目录 `README.md` 等索引文档，表达该目录或索引的整体权威性。
具体方案正文可以继续使用“已实现”“实施中”“待生产验收”等更细的中文进度说明，
但不得用它们替代目录索引中的标准状态值。

- `current`：当前实现或合同以本文为准。
- `in-progress`：目标已确认，但仍有实施或验收未完成。
- `planned`：处于设计或规划阶段，尚未实施。
- `superseded`：存在明确的新文档取代本文，必须链接到替代文档。
- `historical`：仅保留历史背景，不再作为当前依据。
