# Workspace 迁移执行记录

- 实施分支 `dude/dash-to-workspace`，初始 dev 为 `5996cf69de69fd2d0a3c3b75bf81c2c7ed933447`，包含 Monitor V3 PR #659。
- 原始 repo 为 dev 的 `7a67c7ab1`，存在独立文档改动；目标 worktree 基于 origin/dev 创建，由当前会话关联。
- P0 重新计算文件路由（107 条 createFileRoute 声明），V3 新增四个 Monitoring 页面并移除旧 Logs。已同步原始迁移文档及索引。
- P1/P2 菜单、设置、权限及页面归位并行实施。
- P3 权限与性能尚待集成实测。
- P4 应用身份、基础设施、服务身份、Auth 与 Import 并行实施。
- 依赖准备：使用独立的 Node 26.15.1、pnpm 12.25.1 工具链与 Bun；pnpm 离线 frozen install 成功。Monitor worktree 的 Mix lock 与目标一致，克隆 deps 和 _build 至本 worktree，后续须正常执行编译。
- 共享运行环境尚未切换。浏览器、SQL、生产构建及 Worker 验收待实施，暂未登记为通过。
