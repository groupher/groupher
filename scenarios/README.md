# 业务场景验收清单

在仓库根目录运行命令。[正式验收指南](../docs/infra/tooling/acceptance/scenarios.md)记录执行环境、覆盖、预算和 CI 接入状态。

| 命令                                                                | 结果                                           |
| ------------------------------------------------------------------- | ---------------------------------------------- |
| `pnpm scenario:list`                                                | 列出各检查的原生执行键、业务归属与 System 缺口 |
| `pnpm check:scenarios`                                              | 运行工具测试并校验原生发现结果、重复键及引用   |
| `pnpm scenario:affected --base <sha>`                               | 输出受影响的场景、执行键、命中原因与计划摘要   |
| `pnpm scenario:run post.detail --check bundle`                      | 生成计划并运行去重后的 Community 生产测量      |
| `pnpm scenario:run comment.page --check sql`                        | 在核验过的隔离测试库串行运行注册的 ExUnit case |
| `pnpm scenario:run post.upvote post.undo-upvote --check e2e --list` | 用 Playwright 原生 test list 预览两条往返用例  |
| `pnpm test:e2e`                                                     | 原有全栈浏览器入口，完整运行已有用例           |

`scenario:list`、`check:scenarios` 和 `--list` 仅发现和校验用例。`scenario:run` 将计划与结构化结果写到 `.playwright/scenarios/runs/`，也可用 `--output` 指定新目录。

## SQL 选测边界

SQL 选择先保留原生测试来源、Registry、预算与显式追加触发。后端公共代码、配置、迁移、性能 support、未知脚本及跨域公共输入继续保守展开。普通 UI、图标与 Community 共用入口不再仅因前端共享路径展开全部 SQL；所属业务领域与 GraphQL 选集路径仍可触发。已核对的前端测试规划及汇总工具不作为 SQL 公共输入，但其已批准预算触发继续生效。

统一 PR Planner 对 `backend/api/test/performance/` 下的测试及 support 同时选择后端验证与性能工作流。SQL 内部仍按测试来源和预算计算执行键，support 选择全部 SQL。普通后端测试保留原有验证范围。

## 登记与维护

1. 在发现范围内编写 `*.live.spec.ts`。参照 [About](../frontend/e2e/scenarios/community/about.live.spec.ts)，在 `test` 第二个参数中设置 `{ annotation: { type: 'e2e-key', description: 'community.about.read' } }`。每条测试静态定义一个全局唯一的 E2E 执行键，同文件多条测试分别定义。
2. 在 [registry](registry) 下的领域 JSON 数组中添加业务场景，或给已有场景追加引用。业务 ID 跨文件唯一。一个目标可关联多个入口，一条测试也可供多个场景引用。只登记有业务断言的行为，准备数据不算覆盖。
3. 改标题或在发现范围内移动文件时保留执行键。删除单个归属时保留其他引用，删除测试时清除所有引用。运行 `pnpm check:scenarios`，修复缺键、重复定义、未登记用例或悬空引用。

```json
{ "id": "community.about", "checks": { "e2e": { "tests": ["community.about.read"] } } }
```

### 浏览器服务和数据前置

已证明依赖闭包的原生文件可在现有 `checks.e2e` 中声明 `runtime`，包含 `closed: true`、相对于 E2E scenarios 的 `source`、直接 `services`、`data` 和源码 SHA256 `proof`。现有五条游客读取声明示例见 [Community About](registry/community.json)。声明随原场景计划冻结，CI 成本分片按文件复核证据并展开服务传递依赖；Community 和 home 数据依赖 Auth/Phoenix。来源变化、生产依赖变化、缺证、同来源歧义或未知数据前置均回退原全栈，不能通过声明减少原生测试覆盖。

`proof`记录已人工审阅的测试、共享 fixture 与数据准备源文件。新增动作或更换 fixture 后须重新审阅闭包；摘要更新本身不构成证明。当前仅 `home` 数据闭包允许减少服务启动，写入/角色/Monitor/Inbox 等未证明范围保留原独立库、完整应用与场景 fixture。详见[前端 CI 模块](../scripts/ci/FRONTEND.md)。

## System 登记和核销

[BS0 盘点](bs0.md)列出首批入口、保留行为和待补断言。[实施计划](../docs/migrations/business-scenarios.md)规定接入批次。BS1 只验证执行合同，当前 `post.edit` 的三项 System 要求均待接入，原有 SQL 引用继续独立执行。

[BS8 生产入口覆盖与证据时效](bs8.md)记录真实样本、剩余缺口和复验条件。

1. 在 [Registry](schema/registry.json) 复用已有业务 ID。尚无任何用例时使用 `checks: {}`，在 `requirements` 中列出目标内唯一的 `name`、`required: ["system"]` 和 `steps: []`。空步骤明确表示缺口。用 `triggers` 补充关联领域路径。
2. 接入时在 `scenarios/system/<领域>/*.system.ts` 导出 `key`、`steps` 和异步 `run(step)`。模块顶层仅声明，发现时会加载模块。执行键和步骤用小写字母开头，可含数字、点和连字符。每步调用 `await step('visible', async () => { /* 业务断言 */ })`，仅断言成功后记录通过。
3. 在 `checks.system.tests` 登记执行键，将对应验收项的 `steps` 改为所需步骤。每项必须唯一匹配同一目标下的一个键，每个键和步骤均须有归属。多个目标可引用同键，按各自步骤核销。空步骤缺口只计入直接选中的目标。重复调用、未声明和漏执行均失败。
4. `pnpm scenario:affected --check system --file backend/api/lib/groupher_server/messaging/notice.ex` 查看影响范围。默认命令只在选中 System 键时运行 System。显式指定 `--check system` 时，零用例或缺口返回失败并保留计划。
5. 运行 `pnpm scenario:run post.edit --check system --output .playwright/scenarios/example` 后，用 `pnpm scenario:summary --system --plan .playwright/scenarios/example/plan.json --artifacts .playwright/scenarios/example --output .playwright/scenarios/example/summary.json` 核对 [报告](schema/report.json)。每个键在 `system/<key>/` 下独立写入 `sample.json` 和 `report.json`。失败报告记录用例来源、错误类别和可定位的步骤，省略原始输出。缺分片、错版本、摘要错误或重复产物均阻止通过。每步结束后原子保存结果，原生超时仍保留已完成步骤。整体通过须等用例正常结束，未取得结果的步骤记为 `not_run`。

[Runner 自测](../scripts/scenarios/system.test.mjs)使用独立夹具验证发现、去重、执行与汇总。[CI](../.github/workflows/scenario-performance.yml)上传 `bs1-contract-fixture` 的计划、分片和摘要。夹具只证明工具合同。真实服务、隔离会话和业务回读按 BS2、BS3 接入。

## BS2 本地受管执行

默认用例只接收 `step`，离线执行，不读取 Hub、不准备 Seed。需要真实服务时在用例模块声明 `export const environment = 'local'`，另以 `export const seedUsers = ['member', 'reader']` 登记额外身份。已有 owner、editor、limited 由 Seed 创建，guest 使用独立匿名会话。声明随执行键冻结到计划中，发现阶段只加载声明。

受管用例的 `run(step, context)` 使用 [本地执行入口](support/environment/runner.ts)提供的 `context.community`、`await context.actor(alias)` 和 `await context.publishPost(key, title, markdown)`。后者只准备已发布 Post，返回文章与快照引用。业务动作和断言由领域用例经 `actor.graphql(query, variables)` 发往当前 Community 的同源 `/graphql`。每个身份独立保存 Cookie，先用正式 CurrentUser 探针核对账号。错误只报告安全类别，禁止输出令牌、正文或原始响应。

开始前通过 `pnpm devhub doctor --service community --json` 核对当前 checkout、full 实例、专属 dev 库、迁移与服务。使用受管 Phoenix、Auth 和 Community，本地产品入口只接受当前环境的规范 HTTPS。Runner 不启动服务。未就绪、错环境或存在未结记录时阻塞。本地模式拒绝 CI。输出目录使用当前 checkout 的 `.playwright/scenarios/` 下的新目录。

[GitHub 隔离自验](../scripts/scenarios/bs2-ci.mjs)使用 `environment = 'github'`，只在全栈工作流的 GitHub 托管 scenarios job 运行。沿用独占数据库标记、Seed Guard 和 Playwright 管理的服务。核对 checkout、版本、运行身份、固定 Community 地址和服务健康。串行执行身份与并发准入、强杀和独立进程回收。强杀分片保留失败及已完成步骤，另存回收结果。工作流单独上传 `bs2-isolated-evidence`，这组夹具只验证设施。真实业务 Smoke 与本机 secondary 验收另行签收。

每次执行在 [监督进程](support/environment/supervise.ts)中分配独立 Seed run，启动 Bun 前先在 `.tmp/scenario-recovery/` 登记归属。该目录只供本机回收，排除在上传目录外。父进程核对进程组退出后，按原身份清单重新列出账号，预览并核对本轮社区、阻塞项与未确认文章，再执行清理。报告须具备 `environment`、`seedRun`、`instanceId` 及 `cleanup: "cleaned"` 才能通过。

失败、超时、强杀或清理未确认时保留记录。外层用 `pnpm scenario:recover --plan <原计划路径> --key <执行键> --run <Seed run>` 重新核验同一环境及旧进程终止证据后才可回收。单个 checkout 同时只准入一个受管执行，子进程须等待监督方登记进程组后才可准备数据。禁止按前缀清理、自动重发或删记录绕过核验。归属不明或 pending 时保留现场，由操作员核对。原生工具测试和受管业务验收分开记录。

## 现有断言和前提

下面按数据来源归纳断言范围。完整映射由命令生成。已覆盖仅指有对应断言，部分覆盖表示还缺目标事实，未覆盖限于这组全栈用例。

### 游客与首页数据

[CI](../.github/workflows/e2e-scenarios.yml) 使用独立数据库，[全局准备](../frontend/e2e/ci/prepare.ts) 只在 CI 执行 `seed home prepare`。本地需已有 `/home` 对应资源。

| 入口      | 已有断言及缺口                                                                                                      |
| --------- | ------------------------------------------------------------------------------------------------------------------- |
| About     | 社区简介、社区概况可见，未核实统计值                                                                                |
| Changelog | 打开 Cloudflare preview routing enabled，详情 URL、非空正文及刷新标题                                               |
| Doc       | 常见问题可见、canonical 指向首页。具体 FAQ 正文未覆盖                                                               |
| Kanban    | 看板标题及参与人数按钮可见，卡片内容和状态流转未覆盖                                                                |
| Post      | “如何优化接口响应时间”预览正文非空，直达同一链接后正文一致。另有真实详情直达用例采集原始 HTML、Hydration 和 GraphQL |

### 独立社区与多账号

[用户夹具](../frontend/e2e/fixtures/users.ts) 为每条使用 users 的测试建独立 run，执行 `theme-edit-permission`，为登录角色分别创建浏览器上下文。`member` 只创建并登录账号，社区成员资格待核实。成功后清理，失败时按 seed run 排查。[Seed 调用](../frontend/e2e/fixtures/seed.ts) 核对 run 和工作区，报告不得输出登录凭证。

| 入口与身份                          | 已有断言及缺口                                                                                                                       |
| ----------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| 帖子讨论，owner、登录用户、游客     | Publisher 发布后读正文、评论 ID、作者读问题、游客展开回复、双方读回 HEART 添加与撤销。未覆盖分页，写入和多身份读回按业务步骤独立报告 |
| 列表点赞，owner 准备 MINIMAL 帖子   | 登录用户点击与重访、游客刷新均检查计数往返。用 `aria-pressed` 验证本人选中状态，按尝试采集写请求及游客轮询                           |
| 详情点赞，owner 准备新帖            | 同样检查计数，另核对正文。用 `aria-pressed` 验证本人选中状态，按尝试采集写请求及游客轮询                                             |
| 无首页社区，owner 准备新帖          | 游客列表 HTTP 200，原始 HTML 含侧栏和标题且无首页链接。游客及登录用户均读到正文                                                      |
| 主题发布，editor 与访客             | 保存 Solarized 后刷新保持选中，访客读回相同主色                                                                                      |
| 主题拒绝，limited 与 owner          | 保存返回 4353，owner 刷新确认未变                                                                                                    |
| 主题预览，owner                     | 放弃后及刷新后均未选中备选主题                                                                                                       |
| Docs Marker，owner 创建标签和置顶项 | 改名响应、跨图标库切换、遮罩及保存后的树数据                                                                                         |
| 社区信息，owner 与 editor           | owner 经 API 写简介，editor 表单读回                                                                                                 |
| 看板列名，owner 与游客              | 放弃编辑后经 API 保存，游客读回新列名                                                                                                |
| SEO，owner 与游客                   | API 保存后表单读回，游客页面的 og:site_name 匹配                                                                                     |

后三项的 API 写入不能证明完整的 UI 保存路径。本机浏览器实跑及远程 CI 状态见正式验收指南。

## 扩展原生测量

- SQL 用例放在 `backend/api/test/performance`，设置 `@moduletag :performance` 和唯一的 `@tag scenario_case: "业务 ID/case"`，再登记对应的 `checks.sql.cases` 及 [SQL 样本矩阵](sql-samples.json)。用夹具的计划维度声明每个预期样本。运行中才产生的统计值放在指标字段。优先使用现行客户端文档与原生 ExUnit 正确性断言。测量预期拒绝时声明唯一业务错误码，并核对公开读回或资源状态。意外错误或漏采仍会使采样失败。
- Bundle 目标定义在 [生产 Bundle 目标表](../scripts/scenarios/bundle/targets.json)。已有目标只需追加 `checks.bundle.targets` 引用。首屏、列表和互动应有各自的目标与证据。
- 多业务步骤先在 [必需浏览器步骤清单](browser-steps.json) 用原生执行键登记业务 ID，再在 Playwright 测试添加对应的 `scenario-step` annotation，并用业务 ID 命名 `test.step`。选择时核对声明，汇总时逐项核销清单。普通用例直接使用原生最终状态。
- [Registry 格式](schema/registry.json)和[报告格式](schema/report.json)可供工具消费。预算从 [budgets](budgets) 管理，候选策略在 CI 试算，已批准策略来自目标分支。

- GraphQL N+1 P0 的 fixture、样本比较、受控注入与 CI 摘要见 [跨规模回归检测](../docs/infra/tooling/acceptance/sql-n-plus-one.md)。

### Monitor 运行监控

[Monitor 原生场景](../frontend/e2e/scenarios/dash/monitor.live.spec.ts)登记 Overview 三来源与单来源权限、HTTP 200 部分执行失败及三个决定的单层 Drawer、Finding→Evidence→Record、平台 API 单来源权限、四页中文暗色窄屏。测试读取真实 GraphQL；单来源重试场景仅注入明确标记的失败，不 mock 成功数据。默认创建自己的随机 Seed run，在现有 `home` 通过公开可信本地 Lord 初始化和 `seedAs admin invite/accept` 准备四身份；无监控账号仅授 `dashboard.theme.update` 以合法进入 Dash。使用公开 `case monitor-v3` 准备 Logs/MCP 受控样本和实际 API Plug 请求。失败保留 run，成功只清理自有 run 的账号/权限，不删除 `home`。

本轮复验可显式使用 `MONITOR_E2E_RUN=monitor-v3` 复用已经准备的受控账号；此模式不准备或清理该 run。执行：`pnpm scenario:run monitor.overview monitor.api-record monitor.finding-record monitor.mcp-record monitor.platform-mcp monitor.permissions monitor.narrow-locale monitor.source-retry --check e2e`。使用系统 Chrome 时设置 `PLAYWRIGHT_USE_SYSTEM_CHROME=1`，仍使用 Dev Hub 登记的规范 HTTPS 和受信任 CA。API Finding 真实 Cron 的两个窗口另行验收，不以受控覆盖或 native 空态断言代替。当前没有启用未经可比测量的严格性能预算。

Monitor 的 `monitor.source-retry` 场景明确执行仅 API Summary 的浏览器网络 abort 故障注入，Logs/MCP 保持真实请求，取消故障后点击重试并验证真实 API 响应。没有 mock 成功数据。

平台 MCP 的常规场景只做可重复的真实产品 Preview 和当前人工处置控件检查。最后一次人工处置验收可显式设置 `MONITOR_E2E_RESOLVE=1`，对本 run 的受控问题执行实际 Resolve；若初态已处置且存在真实新复发，须先通过原产品入口审阅复发证据并 Reopen，再 Resolve。随后验证处置前真实 Evidence token 和真实列表游标因 `status_version` 换代而失效，并从 UI 回首页恢复。该模式会改变受控问题的人工状态，不强制重置生命周期，没有真实新复发时不能对已处置问题重复运行。正常可重复场景不设置此开关。

### 收件箱托管验收

单独手动触发 [Full-stack scenarios](../.github/workflows/e2e-scenarios.yml) 的 `workflow_dispatch`，使用已存在的候选 ref。默认运行完整浏览器功能用例。复用工作流时保持 `load_only=false`、`ssr_only=false`。仅验证收件箱时，在同一 GitHub 托管 job 完成专属库迁移和浏览器准备后，沿用 `Run browser scenarios` 的环境运行 `bun scripts/scenarios/run.mjs accounts.inbox --check e2e --head "$SCENARIO_HEAD" --output inbox-e2e`。列出用例时追加 `--list`。

`SCENARIO_INBOX=1` 在隔离 Phoenix 进程显式启用事件来源和话题。搜索在 Seed 前完成写权接管，使用隔离身份并关闭旧供应商。Community 使用普通开发构建，邮件外发保持关闭。两个场景分别创建专属账号和社区，成功后走 Seed 清理。

- `community.account.inbox-isolation` 从 home 的 Post 页核对普通账号默认提及和直属回复，操作双流标读、通知设置、退出及切号，检查旧详情和标读引用拒绝。
- `community.account.inbox-private-edit` 通过本人 GraphQL 建立私有社区和成员实例，订阅 Docker 全文话题，编辑帖子并提及成员，核对单条未读、重放、暂停、撤权和重新加入。
- `community.account.inbox-private-post` 验证私有帖子新评论订阅、站内标读、撤权与重授后旧消息和订阅失效。

禁止压测期间，避免通过 PR、向 dev 或 main 推送及手动触发 [Scenario performance](../.github/workflows/scenario-performance.yml) 启动性能任务。[Scenario nightly](../.github/workflows/scenario-nightly.yml) 的定时和手动入口都会触发 Load 和性能作业。单独运行 Full-stack scenarios 时，只有 `load_only=true` 才进入 Load 分支。

### 文章搜索托管验收

`search.articles` 复用完整浏览器功能验收的隔离写权和 Seed。用例 `community.search.owned-articles` 通过社区搜索框提交真实查询，检查公开命中的当前路径，并在移入回收站后重新查询确认结果消失。仅在托管环境且 `SCENARIO_INBOX=1` 时执行。
