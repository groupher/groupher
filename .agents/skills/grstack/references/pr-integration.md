# PR 集成验收

按[分支和 worktree 归属约定](../../../../AGENTS.md#branch-and-worktree-ownership)，默认使用当前本地分支和 worktree。缺少测试工具、工作区有改动或希望并行，都不构成新建工作副本或切换分支的授权。确需例外时，先说明当前工作副本里遇到的具体障碍和拟使用的目标，获得用户明确授权后才在该范围内操作。加载此 skill 本身不授予这些权限。

对于已获授权的例外，以实际 PR 版本和测试所需的最少工具准备可复现的工作副本。先检查目标版本具备哪些能力，再选运行环境。当前工作副本已有所需代码和工具时，直接使用。已有验收副本的 HEAD 和叠加改动仍相符时，继续复用，避免因重建而丢失已有的应用构建缓存。

## 准备目标工作副本

1. 记录 PR 的 head SHA、base SHA，以及所需的每个 fixture 提交或要叠加的未提交文件改动。先检查建号、按作用域授权、会话和创建 Article 等能力；如果 UI 只列出公开 Post，还要确认支持 `--publish`。支持的命令见[测试数据准备](../../seed/SKILL.md)。准备 fixture 可以走正式的 Publisher/Commands，验收中的产品操作仍须通过实际 UI 完成。
2. 只有用户明确授权创建隔离副本时，才在记录的 PR SHA 上创建分离 HEAD 的 worktree，并只应用已列出的工具提交或补丁。运行 `git diff --check` 并审阅最终差异。将 schema 字段改名等必要的 fixture 适配记录下来，限定在临时工作副本内。产品冲突需要修复产品代码，不可用未记录的测试补丁掩盖。
3. 将目标的 `pnpm-lock.yaml`、`pnpm-workspace.yaml`、相关包的清单、`backend/api/mix.lock`、`mix.exs` 及编译期配置和备选缓存来源逐一比较。核对 Node/pnpm 和 Elixir/OTP 版本、体系架构以及 `MIX_ENV`，检查本地 workspace 导出需要但被 Git 忽略的生成文件。仅锁文件一致不足以确认缓存或 fixture 兼容。

<a id="reuse-caches-without-mixing-checkouts"></a>

## 在不同工作副本之间复用缓存

目标版本支持多 worktree 时，参照 `docs/architecture/dev-hub-multi-worktree.md` 中的依赖和验收标准。使用缓存前，核实兼容性、归属，以及目标实际加载的代码路径。

- **Elixir 依赖源码。** `mix.lock` 兼容时，优先用文件系统克隆或复制已有依赖源码，让目标副本独立持有。只有准备操作不会修改目录时才可共享 `MIX_DEPS_PATH`。目录的持有方仍在使用时，不得对其运行 `deps.get`、`deps.update` 或 `deps.compile`。用 `mix deps` 检查依赖。在目标工作副本自己的路径或 Hub 已支持的配置中提供运行时依赖，不要为了传环境变量而在 Hub 外重新启动服务。
- **Elixir 构建。** 选取兼容且没有写入的缓存，为目标工作副本准备独立的 `_build`，保留权限和时间戳。优先使用文件系统的克隆或复制能力。避免用符号链接让两个活跃的工作副本共享可写的 `_build`。针对目标源码正常运行增量 `mix compile`，让 Mix 重新编译已过期的应用模块和编译期配置。即使锁文件和源码一致，复制到另一个项目路径的 `_build` 仍可能触发应用全量编译；编译日志证实前，只能算复用了依赖缓存。不要为了获得热缓存反复复制或重建临时副本。源码或 `elixirc_paths` 发生变化时应正常编译，不要用 `--no-compile` 或手动复制 BEAM 文件掩盖变化。在承诺热启动前，记录已有构建适用于 `dev` 还是 `test`。
- **pnpm。** 使用目标工作副本自己的 workspace 链接，验证 `@groupher/contracts` 和 Core 实际加载目标代码。指向来源 worktree 的 `node_modules` 符号链接可能把 workspace 包解析回来源副本，导致验收失效。检查包链接本身的实际路径，例如 `frontend/workspace/node_modules/@groupher/frontend-core` 和 `@groupher/contracts`，不能只检查依赖目录是否存在。对注入到目标目录的包，还需通过代码改动验证实际加载的版本。目标链接缺失时，用 `pnpm install --offline --frozen-lockfile` 复用 pnpm store；这是显式的依赖准备步骤，可能运行包的生命周期脚本。若离线缺包，先报告缺失的依赖，获得授权后再联网安装。不要反复启动 Vite 来逐个排查缺失的包链接。
- 如果目标 workspace 已配置 `verifyDepsBeforeRun: warn`，应保留该设置。若旧工作副本缺少它，先将审阅过的配置作为工具改动叠加并记录，再执行 pnpm 脚本。查询状态或日志时不能意外触发依赖安装。

验收 schema 需要隔离数据副本时，按[数据库迁移演练](../../db-migration-rehearsal/SKILL.md)操作。不要仅为了让工作副本启动就在共享开发库上执行迁移。

## 验收与恢复

确认目标工作副本加载自己的代码，并支持测试所需的 fixture 和数据库操作。如果已登记次级环境 B，在 B 中通过其 Dev Hub 命令操作，核实开发库和测试库身份及产品 URL，同时保持 A 继续运行自己的工作副本。若旧版本缺少隔离运行时能力，而测试依赖该运行时，则需另行取得[共享运行时交接](../../dev-hub/references/shared-runtime-handoff.md)的授权。仅创建分离 HEAD 的工作副本无法隔离运行时。

记录实际 PR SHA、叠加的路径或提交、缓存来源和检查结果、fixture 的运行名与别名、验收过的 UI 操作以及保留的产物。将截图和不含机密的记录放在 `.playwright/` 下。按[测试资源清理](test-cleanup.md)回收本轮 fixture、恢复原运行时，仅移除本任务创建的临时工作副本。真实多账号流程仍需单独验收；仅通过单元测试或模拟 Auth 流程无法证明它可用。
