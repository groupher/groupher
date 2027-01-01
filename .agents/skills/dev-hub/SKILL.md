---
name: dev-hub
description: 通过 Dev Hub 和 Portless 管理 Groupher 本地开发服务。启动、停止或重启服务，排查本地服务、浏览器登录、会话或 HTTPS 故障，或准备浏览器验收时使用。生产运维和无需启动服务的检查不在适用范围内。
---

# Groupher Dev Hub 本地开发

本地应用进程交给 Dev Hub 管理，浏览器流程使用 Portless 提供的规范 URL 验证。服务重启、系统初始化、登录和业务写入都以用户授权的任务范围为准。只读排查使用 status、logs 和 doctor，保持服务及配置的现状。

## 确认运行环境

在当前仓库根目录运行命令，使用仓库锁定版本的 CLI。不要使用全局 Portless，也不要临时下载其他版本。

```bash
pnpm devhub status
pnpm devhub logs <service-id>
pnpm devhub doctor
```

使用命令实际返回的服务 ID 和 URL，不要凭记忆拼名称或端口。CLI 在控制 Hub 服务之前，会核对 `/api/identity` 是否与当前 worktree 一致。

如果当前版本支持托管辅助环境，在已注册的 checkout 中运行该版本的 `pnpm devhub up`，使用分配给它的产品 URL 和数据库。详见该版本的 `docs/architecture/dev-hub-multi-worktree.md`。`pnpm devhub doctor` 会报告注册情况、已核验的服务快照和数据库迁移状态；浏览器请求是否到达预期后端，还需单独验证。创建或切换 worktree、交接共享运行环境，仍须取得 AGENTS.md 规定的授权。

工作区采用 `verifyDepsBeforeRun: warn`：运行脚本时会提示依赖差异，不会自动安装依赖。如果启动失败或缺少 CLI 依赖，需要为关联 checkout 准备依赖，先按 [GrStack 的 worktree 依赖准备流程](../grstack/SKILL.md#prepare-worktree-dependencies)检查，再安装。将补依赖作为任务授权范围内的独立步骤。不要让状态或日志命令触发工作区依赖下载，也不要靠启动替代服务来绕过 CLI 缺失的依赖。

在服务配置抽屉里编辑本地配置，数据保存在 `local/dev-hub/config/<serviceId>.env`。已声明的数据库和缓存设置应在此处修改，不要改 `services.ts`。保存后，下次启动服务时才生效。抽屉显示下次启动将采用的配置来源，并隐藏密钥值；要了解当前进程，还需查看它实际加载的配置。如果旧版应用 dotenv 文件中有仍需使用、且位于允许列表内的外部凭证，将其移入服务配置。Hub 已不再从这些旧文件加载运行配置。详见[本地集中配置](../../../docs/architecture/dev-hub-local-config.md)。

Dev Hub 会自动准备服务凭证并保存在私有状态中。浏览器用户登录有独立的身份流程，见[本地登录排查](references/local-auth.md)。

- **Hub 不可用。** 先用 `pnpm devhub status` 区分进程退出、残留监听、无响应和身份冲突。任务需要启动环境且状态为 `stopped` 时，已注册环境可使用 `pnpm devhub up` 安全回收失效运行登记后启动。出现 `orphaned` 时，按输出的服务和端口核实残留归属，不清空登记或另起一套服务。旧版主环境使用 `make dev` 或打开已安装的 Dev Hub 应用。仅在开发 Hub 自身时使用 `make dev.dev`。
- **现有 Hub 的 API 返回 HTML。** 需要正常重启 Hub。先检查对托管服务的影响，再通过原终端或应用停止 Hub。不要启动第二个 Hub，也不要直接发送进程控制请求来绕过身份校验。
- **Hub 属于其他 worktree，或端口、域名已被其他进程占用。** 报告冲突。不要改端口、抢占别名或结束身份未经核实的进程。

默认在当前分支和 worktree 中工作，遵循[分支与 worktree 归属约定](../../../AGENTS.md#branch-and-worktree-ownership)。用户明确授权切换运行环境后，按[共享运行环境交接流程](references/shared-runtime-handoff.md)记录原服务集合，并在验收后恢复。切换前按 [PR 集成流程](../grstack/references/pr-integration.md)准备临时 PR checkout 及其缓存。

## 通过 Hub 操作

检查本地数据库时，单条查询使用 `pnpm devhub db inspect --target dev --sql 'SELECT …'`；交互检查使用 `--interactive`，每行一条只读语句。命令会根据当前 checkout 核验目标数据库，创建临时只读角色，并在正常退出时删除该角色。检查测试数据库时使用 `--target test`。此机制无法隔离不受信任的 SQL 或具有外部副作用的数据库函数。详见[多 worktree 数据库契约](../../../docs/architecture/dev-hub-multi-worktree.md)。

```bash
pnpm devhub start <service-id>
pnpm devhub restart <service-id>
pnpm devhub stop <service-id>
pnpm devhub url <service-id>
```

`start` 会沿服务的默认依赖链启动。仅在调试范围需要时才显式选择 `chain`、`related` 或 `self`。不要切换到 `self` 来绕过失败的依赖或启动检查。保留运行正常的服务，只重启任务需要的部分。

`url` 会让 Hub 再次准备 Portless，然后返回规范 URL。等待目标服务进入运行状态；未就绪时查看日志。无法获取规范 URL 时，不要改用直接监听地址。

仓库根目录的 `dev:*` 脚本和公开的 Make 开发目标都是 Hub 的别名。服务定义中配套的内部 `:managed` 脚本或 `.managed` Make 目标仅供 Dev Hub 调用。不要直接运行这些目标或应用包的 `dev` 脚本，不要直接用 Vite、Phoenix、Uvicorn、Workers 或其他启动器另起实例，也不要用 `&`、`nohup` 或其他工具把临时服务器放到后台。

## 初始化和恢复 Portless

Hub 的 Web 启动、开发 API 和桌面端冷启动共用一套准备流程。启动、重启服务及通过 CLI 查询 URL 时都会重新检查环境，包括 HTTPS 代理、CA 信任和根据服务定义生成的静态别名。

- 无需安装操作系统开机服务。单独出现 `Installed: no` 并不表示故障。
- macOS 冷启动显式使用 `--unprivileged --https --port 443`。常规准备流程不会写入 CA 信任或 hosts。Linux 的低端口权限取决于机器配置，不要自动修改系统策略。
- 首次建立 CA 信任和初始化 hosts 使用 `pnpm portless:setup`。用户授权初始化或修复后才运行。如果命令提示输入密码，向用户说明具体用途，请用户在终端完成这一步。不要接收或保存密码。
- 初始化结果通常会保留。移除 CA 或增加主机名后可能需要再次执行 setup，也可能再次需要授权。
- 已有代理运行正常时会复用。CLI 包的版本和运行中守护进程的版本需要分别确认；升级包本身无法证明守护进程已重启。
- `pnpm portless:sync` 复用常规准备流程，不要用手工维护的别名清单替代，也不要用 `--force` 抢占别名。

如果已登记的隔离环境在新别名的 DNS 校验处退出，操作者授权后可从该 checkout 执行 `DEV_HUB_SYNC_HOSTS=1 pnpm devhub up`。Hub 在核对 Portless 路由归属后同步托管 hosts 项，然后继续正常的 DNS 与 TLS 校验。该入口复用当前代理与 CA，适用于已存在代理和 CA 的 secondary。

代理、TLS、CA 信任、别名或服务依赖失败时，指出具体失败环节，暂停依赖它的浏览器验收，继续其他独立检查。不要通过改端口、关闭 TLS、忽略浏览器证书错误、重写 hosts 或认证/代理设置、增加绕过检查的开关来制造验收通过的结果。

若修复该环节在授权范围内，修正实际负责它的代码或配置，再重新运行 Hub 准备流程。故障本身不构成另起替代服务或扩大任务范围的授权。

## 验证与报告

在实际产品的规范页面验证用户要求的交互。登录、Cookie、回调、导航和写入应走对应的产品入口。Hub API、服务通信与健康排查可使用内部回环请求；这些请求只能验证相应的内部环节。代理正常或 GraphQL `__typename` 返回成功，也无法证明端到端业务流程正确。

类型检查、构建和普通单元测试可直接运行。已有的具名 E2E 或一致性测试可按文档自行启动隔离的测试监听器，仅用于对应测试，不要用作替代开发环境。依赖数据的浏览器检查使用 `/home/xx` 社区，截图存放在 `.playwright/`。

报告时列清磁盘上的改动、当前 Hub 或守护进程实际加载的内容、执行过的检查及尚存的阻碍。诊断信息中的凭证和 Cookie 必须脱敏。因环境前置条件未满足而中断的验收，按实际状态报告。

## 参考资料

按当前问题选读：

- [本地开发手册](../../../docs/infra/local-development.md)说明运行拓扑、产品路由和具名的一致性验证流程。
- [Portless 集成](../../../docs/infra/portless.md)说明环境准备、初始化、别名和 worktree 限制。
- [Dev Hub README](../../../local/dev-hub/README.md)说明 Web 与桌面端入口、进程归属和日志位置。

需要了解实现时，用 CodeGraph 查看 `local/dev-hub/src/server/services.ts`（服务定义）、`portless.ts`（共用准备流程）和 `cli.ts`（CLI 与 API 行为）。不要在本 skill 中复制端口表或执行逻辑。

## Agent 日常验证与只读查询

- 先查本树已有证据。已接入 TestGraph V1 时，获授权的本地后端日常验证默认使用 `pnpm verify:affected --backend --testgraph`，每次复用本树默认周期。用 `node scripts/testgraph/continuous.mjs` 查默认周期，命名周期用 `node scripts/testgraph/continuous.mjs <名称>`。只读查看失败、回放与时效。局部通过仍待验证，不为查状态重跑。
- 最终交付使用 `pnpm verify:affected --backend --testgraph --finalize`。核对 `acceptedCurrent: true`，另外完成任务要求的 SQL、场景和正式 CI。独立任务可在每次命令使用同一个 `--continuous <名称>`，命名周期完成后换新名称。单次退出连续反馈加 `--no-continuous`，原生回退去掉全部 TestGraph 参数，保留范围及未决失败。独立全量 `--full` 不关闭周期。
- 查询实时进度时，使用启动时打印的 `verificationId` 和 `attempt`，或用 `node scripts/testgraph/read.mjs active` 确认本树对应的 `id` 和 `attempt`。用 `node scripts/testgraph/read.mjs <verificationId> <attempt> summary` 查摘要，按需将末项换为 `impact` 或 `diagnostics`。重试后重新核对，运行目录名不能当作 verificationId。
- 验证结束后再查本树 `.playwright/testgraph/<运行 ID>/result.json`。stale 或规划回退可能没有 V3 计划，此时以本地终态收据为准。
- 通过 Dev Hub MCP 查询时先用 `tools/list` 确认工具。`devhub_status` 查服务和活动验证，`devhub_impact` 查范围、优先原因与回退，`devhub_verification` 查进度、首败和时效，`devhub_diagnostics` 查断言预期和实际值。按需用游标或首败 errorId 展开。函数关系用 CodeGraph，业务数据用获授权的产品 MCP。
- 查询不启动服务、不重算、不跑测试。Hub 离线时说明离线，改读本地收据。仅明确要求历史时传 `history: true`。过期、缺失或漂移时报告缺口，身份冲突或越权直接拒绝。采集完整、本轮预测匹配均不能授权 L3/L4 或减少必测项。未接入或观测异常时按[验证指南](../../../docs/infra/tooling/validation.md)恢复原生入口，保留原范围和失败。详见[观察收据与复核条件](../../../scripts/testgraph/README.md)。
