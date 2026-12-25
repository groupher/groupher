# 业务场景验收清单

在仓库根目录运行命令。[正式验收指南](../docs/infra/tooling/acceptance/scenarios.md)记录执行环境、覆盖、预算和 CI 接入状态。

| 命令                                                                | 结果                                                    |
| ------------------------------------------------------------------- | ------------------------------------------------------- |
| `pnpm scenario:list`                                                | 列出 E2E、SSR、SQL、Bundle、Load 的原生执行键和业务归属 |
| `pnpm check:scenarios`                                              | 运行工具测试并校验原生发现结果、重复键及引用            |
| `pnpm scenario:affected --base <sha>`                               | 输出受影响的场景、执行键、命中原因与计划摘要            |
| `pnpm scenario:run post.detail --check bundle`                      | 生成计划并运行去重后的 Community 生产测量               |
| `pnpm scenario:run comment.page --check sql`                        | 在核验过的隔离测试库串行运行注册的 ExUnit case          |
| `pnpm scenario:run post.upvote post.undo-upvote --check e2e --list` | 用 Playwright 原生 test list 预览两条往返用例           |
| `pnpm test:e2e`                                                     | 原有全栈浏览器入口，完整运行已有用例                    |

`scenario:list`、`check:scenarios` 和 `--list` 仅发现和校验用例。`scenario:run` 将计划与结构化结果写到 `.playwright/scenarios/runs/`，也可用 `--output` 指定新目录。

## 登记与维护

1. 在发现范围内编写 `*.live.spec.ts`。参照 [About](../frontend/e2e/scenarios/community/about.live.spec.ts)，在 `test` 第二个参数中设置 `{ annotation: { type: 'e2e-key', description: 'community.about.read' } }`。每条测试静态定义一个全局唯一的 E2E 执行键，同文件多条测试分别定义。
2. 在 [registry](registry) 下的领域 JSON 数组中添加业务场景，或给已有场景追加引用。业务 ID 跨文件唯一。一个目标可关联多个入口，一条测试也可供多个场景引用。只登记有业务断言的行为，准备数据不算覆盖。
3. 改标题或在发现范围内移动文件时保留执行键。删除单个归属时保留其他引用，删除测试时清除所有引用。运行 `pnpm check:scenarios`，修复缺键、重复定义、未登记用例或悬空引用。

```json
{ "id": "community.about", "checks": { "e2e": { "tests": ["community.about.read"] } } }
```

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
