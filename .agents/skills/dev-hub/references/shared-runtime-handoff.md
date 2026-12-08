# 在 worktree 之间交接 Dev Hub

按[分支与 worktree 归属约定](../../../../AGENTS.md#branch-and-worktree-ownership)，常规工作在当前本地分支和 worktree 中完成。只有用户明确授权将共享本地运行环境移到指定 checkout 时，才使用本流程。实现或测试授权、加载本 skill、工作区有未提交改动、并行工作，都不构成切换授权。缺少授权时，先说明在当前 checkout 遇到的具体障碍和拟切换的目标，再向用户确认。发现 Hub 归属与预期不符时，不要自动新建 checkout。在打断服务前，按 [PR 集成流程](../../grstack/references/pr-integration.md)准备好目标环境。常规服务操作和健康排查见 [Dev Hub](../SKILL.md)，运行环境边界见[本地环境指南](../../../../docs/architecture/dev-hub-local-environment.md)。

1. 记录原仓库根目录的规范路径、HEAD、Hub 身份和各服务状态。在所属 checkout 中运行 `pnpm devhub status`，分别记录原本正在运行、已停止和已经异常的服务。恢复时以这份记录为准，不要启动全部服务。
2. 确认目标 HEAD 和该版本支持的测试数据操作。核对数据库 schema 是否兼容目标运行环境及恢复方案。交接前确认实际使用的开发数据库和测试数据库。旧版共享运行环境可能复用原数据库；已注册的辅助环境有独立目标，按[常规 Dev Hub 流程](../SKILL.md)操作。需要迁移时，在切换前明确已获批准的目标库、版本及恢复步骤，不要在启动时自动迁移。
3. 在原 checkout 中通过 `pnpm devhub stop <service-id>` 停止运行中的服务，先停调用方，再停依赖。通过原终端或会话按 Ctrl-C 停止 Hub；如果桌面应用持有服务端进程，则使用 Quit 退出。应用如果只是连接到由外部 `make dev` 启动的服务器，退出应用不会停止该服务器。
4. 无法使用原会话时，对照记录的 Hub 身份，核对服务端 PID、命令、checkout 和父进程链。服务端支持 SIGINT/SIGTERM 优雅退出；在已授权的交接中，只向核实过的 Hub 服务端 PID 发信号，并等待退出。只结束 `make` 包装进程可能会遗留 Node 服务端。不要按宽泛的进程名匹配、使用 SIGKILL 或改用其他端口绕过归属检查。对于归属未核实的监听进程，先排查再继续。
5. 在可控制的终端会话中，从目标 checkout 启动 `make dev` 并保留会话句柄。确认在该 checkout 中运行 `pnpm devhub status` 成功，再通过 Hub 的默认依赖链启动需要的应用，验证健康状态和规范 URL。若健康检查等待超时，但编译仍在进行，检查日志并继续等待同一进程，不要重启编译器。
6. 趁目标代码和 schema 仍然可用，完成测试数据清理并撤销测试会话。通过各自的控制句柄停止目标服务和 Hub。执行事先明确的 schema 恢复计划，通过 `make dev` 启动原 Hub，恢复之前记录的服务集合。核验原仓库身份、服务健康状况及一个规范产品页面。临时 checkout 中的进程全部退出且证据已保存后，才可移除该 checkout。

跨资源清理与问题记录见[测试资源清理流程](../../grstack/references/test-cleanup.md)。验收涉及数据库克隆或恢复演练时，使用[数据库迁移演练](../../db-migration-rehearsal/SKILL.md)。

恢复失败时立即报告，并准确说明服务及 schema 当前状态。在 `.playwright/` 中保留不含敏感信息的交接记录，包括两个仓库根目录及 HEAD、原服务集合、会话句柄、已批准的迁移、验收结果和恢复检查。不要在 worktree 之间复制 Hub 凭证或用户的私有状态来通过身份校验。
