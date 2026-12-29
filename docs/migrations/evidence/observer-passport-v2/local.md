# Observer 与 Passport V2 本地验收

日期为 2026-12-17。实施基线为本地 `dev@06de7edab2`。在本任务独立 worktree 的 PostgreSQL 开发库和测试库执行检查。测试使用已有的本机 PostgreSQL 实例，数据库由 Dev Hub 按 worktree 分配。后端依赖和构建缓存按一致的 `mix.lock` 克隆到目标目录，pnpm 使用共享 store 并为此 worktree 单独建立 workspace 链接。

## 批次

| 批次 | 检查                                                                                 | 结果                                                                       |
| ---- | ------------------------------------------------------------------------------------ | -------------------------------------------------------------------------- |
| A1   | Passport 中间件、GraphQL 社区 Logs 和 Activity、字段 action 清单及 Activity 领域回归 | 39 项通过                                                                  |
| A2   | Observer 检测、版本冲突、状态与复发、证据及 MCP 产品关联                             | 29 项通过                                                                  |
| B/C  | 两个社区与平台账号、可信归属、零命中窗口、API 请求和决定分别计数、分组计数及游标     | 联合后端 121 项通过；最后一轮环境约束调整后，相关 Logs、MCP 测试 22 项通过 |
| C    | Core 社区 Logger 和 Dash MCP Insights 的相关 Vitest                                  | 56 项通过                                                                  |
| B/C  | 托管 MCP Worker 摘要、白名单及可信响应元数据                                         | 20 项通过                                                                  |

Webhook 由 Posthouse 负责。仓库目前只有占位界面和协议规划。接入采集前，需要由实际投递方提供稳定的逻辑投递 ID、独立尝试 ID、可信社区、最终状态及留存时间。当前没有这些运行时事实，因此没有展示 Webhook 投递和尝试统计。

## SQL 取样

通过目标 checkout 的现有 ExUnit 入口连接隔离 PostgreSQL。单个样本的耗时用于区分查询与计算，不能用作生产吞吐量或 p95。

| 入口与夹具                                   | SQL                                        | 单次采样                             |
| -------------------------------------------- | ------------------------------------------ | ------------------------------------ |
| Activity stats，同一社区与筛选，领域自行加载 | 全局 Passport、社区管理员、活动分组共 3 条 | 取连接与执行合计约 7.38 ms           |
| Activity stats，使用已加载 scope             | 活动分组 1 条；采样从领域入口开始          | 取连接与执行合计约 0.75 ms           |
| MCP 参数检测，100 次调用                     | 工具分母、参数错误分组共 2 条 Calls 查询   | 0.54 ms、0.37 ms，检测入口约 2.86 ms |
| MCP 授权检测，同一夹具                       | 历史与当前各 1 条 Calls 分组查询           | 0.52 ms、0.35 ms，检测入口约 2.31 ms |
| MCP 证据首分页                               | 使用快照窗口取 1 条 Calls 查询             | 0.44 ms，证据入口约 0.89 ms          |
| MCP 过期快照                                 | 0 条 Calls 查询；发现详情检查后停止        | 证据入口约 0.97 ms                   |
| 社区 API 请求页，多社区和未知归属夹具        | 2 条；按准入行核验社区之后计数、取页       | 2.07 ms、0.55 ms，入口约 5.32 ms     |
| 平台 API 请求页，同一夹具                    | 2 条；平台范围计数、取页                   | 0.19 ms、0.29 ms，入口约 1.03 ms     |

Activity 的两条省略查询分别读取 `passport.global_passports` 与 `cms.communities_admins`，不是跨字段缓存。
MCP 关闭分组的复查在 1、10、50 个分组时都执行 4 条 Calls 查询。验证分别命中冻结证据、恢复与合法发布版本，过期 token 在读取原始证据前拒绝。

## 浏览器

Portless hosts 由用户在交互终端初始化。独立 Dev Hub 核对次级 checkout 身份，Dash、Phoenix 和 Community 均已运行。Chrome 通过已签发的本地测试会话访问目标环境；本次独立开发库内创建两个社区和三类权限账号。所有证据为本地合成业务数据。

- 社区账号打开 `/home/logs`，从自然日分组进入工单发现，再打开事件 Overview 和 Raw。返回列表恢复选定日期。Events、社区 MCP 发现和 API 请求入口可读。同一 GraphQL 请求中授权社区成功，另一社区与平台字段均拒绝。
- 平台账号打开 `/mcp-insights`，从参数错误 Finding 下钻到对应 Trace 并查看 Raw。平台日志返回两个社区的事件，直接查询社区字段拒绝。平台 Logs 与 API 页面可读。执行 MCP 处置，刷新详情后核对保存的发布标识。
- 无权限账号在页面看到平台权限提示，真实浏览器会话仍有效，社区和平台 GraphQL 字段均返回拒绝。

验收截图保存在 worktree 的 `.playwright/` 下，文件为 `observer-v2-community-findings.png`、`observer-v2-ticket-evidence.png`、`observer-v2-platform-findings.png` 和 `observer-v2-mcp-trace.png`。本地测试账号的头像资源有一项外部 DNS 失败，页面、证据和权限检查已完成。独立 Dev Hub 与合成夹具留作复查。

## Review 回归

在同一 worktree 的托管测试库执行 Observer、凭据、MCP HTTP 入口和社区 Logger 回归，共 69 项通过。用两个环境的过期夹具验证 Logs、读取审计、API 请求、API 准入决定、MCP 调用、关联反馈与主体配额各自的留存边界。API 请求分开运行授权与范围回归，社区和平台查询在预装 Scope 下各执行两条 SQL，对授权集合计数后取页。

在独立的临时 PostgreSQL 实例按 Observer 升级前表结构准备一条无归属的 MCP 历史记录并备份。按原迁移执行 001 至 005，历史环境仍为空，省略环境的新写入被拒绝，带平台审计的 down 被拒绝且审计行仍存在。另一个临时库从备份恢复后核对原迁移版本和原记录 ID。受管开发库也已应用 005。

Core Logger、Dash Insights、来源浏览界面共 58 项前端测试通过。新增断言覆盖直达发现及独立取详情、证据游标、概览默认可读、Raw 按需展开，以及只显示当前页有实项的分组。

在独立 Dev Hub 的 Chrome 会话中，社区管理员从 `/home/logs?view=mcp` 打开参数异常发现，刷新后仍能查看同一发现的证据，浏览器前进和后退恢复对应页面。平台管理员从 `/mcp-insights?view=logs` 分别打开工单发现和日志事件，两种详情地址均可刷新。两个页面都核对了 Overview 和按需展开的 Raw。截图为 `.playwright/observer-review-community-mcp.png` 和 `.playwright/observer-review-platform-log.png`。社区测试账号仍有一项外部头像资源 DNS 失败。

## 第二轮 Review 回归

- 后端共 66 项专项回归通过。从真实 `/api/graphql` 入口执行两个社区的别名字段，故障注入使第二个社区的准入审计写入失败。两个字段均返回业务数据，仅第一个社区的审计入库，整条请求的社区归属为空。另验证同一社区的两个字段会完成归属。社区读取仅返回已归属的请求，平台读取同时包含跨社区和未知归属请求。
- 在加载授权范围后，社区和平台请求页各执行两条只访问 `observer.api_requests` 的 SQL。单次社区采样分别约 0.66 和 0.30 ms，平台约 0.25 和 0.24 ms。采样用于核对查询路径和耗时量级。
- 隔离 PostgreSQL 以 Observer 升级前 schema 和合成历史记录为基线，应用 001 至 006。迁移前已有的 API 请求保留空社区归属。在无新环境配额且有平台审计的情况下运行 Ecto 整批回滚至 001，006 拒绝开始。逐行比对迁移版本、API 请求、Finding、读取审计和 MCP 调用均一致。升级前备份在另一临时库恢复并核对原迁移版本与 MCP 记录 ID。受管开发库和测试库已应用 006。
- 前端 60 项通过。新增测试覆盖 URL 中的旧游标自动替换、刷新到新快照后读取首页、连续失效只恢复一次并显示手动重试。Chrome 分别使用社区 MCP 和平台 Logs 发现的真实链接重现无效游标。两个页面都清除了证据游标，保留发现 ID、列表游标和时间窗口，并展示第一页证据。截图为 `.playwright/observer-review2-community-evidence.png` 与 `.playwright/observer-review2-platform-evidence.png`。

## 提交前复审

最新复审确认三项修正均通过。分批提交时补齐了社区日志 URL 的来源视图校验，覆盖 Findings、Events、MCP、API 四个入口。重新执行 72 项后端、64 项前端和 20 项 MCP Worker 回归。Dash 类型检查及 GraphQL 和 Gate 合同检查通过。

Chrome 中，社区管理员直达 API 页并成功读到请求计数。刷新保留 API 视图，切换至 MCP 后用浏览器返回可恢复 API 视图。

API 请求表的环境列和检查约束随 API 建表迁移提交，核心环境迁移可独立应用。在隔离 PostgreSQL 分别按版本升序应用 001 至 006，以及先应用核心迁移再应用 API 的 002、006。两条路径下，整批回滚均在 006 停止，迁移版本和受保护的行保持一致。升级前备份已在独立临时库恢复。
