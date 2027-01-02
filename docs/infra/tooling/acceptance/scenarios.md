# 业务场景统一验收

[场景清单](../../../../scenarios/README.md)维护一个用户目标对应一个业务 ID。Registry 引用原生用例，选择器按实际执行键去重，报告将同一个结果关联给全部使用场景。[设计提案](../../../ideas/performance-ci.md)记录测量原则、七阶段完成条件和更广的待接入口。

[BS0 首批盘点](../../../../scenarios/bs0.md)关联原生入口、角色和待补断言。[BS1 System 合同](../../../../scenarios/README.md#system-登记和核销)提供选择、步骤及分片校验。工具夹具的结果单列，真实系统旅程待接入。

## 执行

```bash
pnpm scenario:list
pnpm check:scenarios
pnpm scenario:affected --base <目标分支提交>
pnpm scenario:run post.detail --check e2e --list
pnpm scenario:run post.detail --check ssr
pnpm scenario:run comment.page --check sql
pnpm scenario:run post.detail post.upvote --check bundle
pnpm scenario:run doc.edit landing.home --check bundle
```

本地浏览器从当前已登记的 Dev Hub 环境取得真实 URL。游客夹具用当前 checkout 的 `pnpm seed home prepare`，多身份测试自行创建隔离 Seed run，成功后清理。失败保留 run 供诊断。发起前按[本地环境指南](../../../architecture/dev-hub-local-environment.md)核验 checkout、服务、数据库和规范 HTTPS 地址。

SQL 用当前 checkout 经 Dev Hub 核验并迁移的测试库。CI 使用每侧专用数据库和锁定工具链。普通 `mix test` 和后端 CI 默认排除 `:performance`。专用入口按选定 case 串行执行，采样时排除夹具及独立验证。结构化报告记录实际请求文档、脱敏变量形状、重复指纹、SQL 次数、连接池等待、查询与解码耗时和行数。查询总耗时可包含并行任务，端到端时间取采样窗口时钟。

文章详情直达用原始 HTML 的正文节点、浏览器 Hydration 标记及 Hydration 后内容做断言。在隔离 CI 中，Community 将服务端 GraphQL 操作与 Phoenix SQL 窗口关联，保留每次请求的状态、次数和耗时。所有操作采集有效才汇总页面 SQL。文章详情另外验证已订阅的登录读者、回收站资源和不存在的资源。摘要按身份、浏览器缓存及内容分支分别保留结果，预期的后端拒绝响应不纳入成功读路径的 SQL 总量。浏览器摘要逐个冷暖窗口显示页面 SQL 未采集或实测次数，并独立保留 SSR 正确性判定。浏览器 GraphQL 操作单列，局部页面或 ExUnit 手工重放留在各自口径。评论翻页用独立文章夹具验证游客与登录读者的 offset 和 cursor。真实点击窗口关联浏览器 GraphQL 请求及后端 SQL 请求 ID，要求请求成功且每条完整采集。任一请求失败、漏采或请求 ID 重复时只列明细。CI 开启的 SQL HTTP 包装器仅进入可丢弃环境编译配置。

Bundle 使用 [共享 Vite 测量器](../../../../scripts/scenarios/bundle/measure.mjs) 汇总 Community 文章详情、Workspace 文档编辑页和 Landing 静态首页。Community 与 Workspace 逐文件去重后汇总客户端和 SSR 静态闭包。Landing 验证发布的预渲染 HTML 引用，再测量客户端图和 HTML，部署类型为静态资源。三个目标分别记录原始、gzip、Brotli 体积、静态依赖和异步候选，体积统一使用 KB。Workspace 的身份维度标识目标页面的编辑角色，浏览器认证与实际资源加载另行验证。

## 写入请求的 SQL 回归观察

[SQL 策略](../../../../scenarios/budgets/sql.json)按完整 GraphQL 请求比较 Post 点赞与撤赞、收藏、表情、草稿创建、保存、发布、永久删除、评论点赞、Doc 发布和 Ticket 发布与撤回。每个已登记维度单独对照目标分支，新增一条 SQL 即报告。首次、重放、新命令重复和冲突分别按场景已有夹具采样。永久删除额外在同一提交比较 0 和 20 条评论，预期增量为零。已有线性增长也会触发这条规模规则。

观察模式下，数值超限只报告，缺失基准标为不可比。查询数相同仍需检查字段、指纹、返回行数以及耗时。定位时从前端选集、FrontDesk、Gate、回执、事务写入追到响应组装和缓存更新。把点击后追加请求和异步交付单列，避免与一次 Mutation 重复计数。[Post 点赞](../../../feature/interaction/README.md)和 [Doc 发布](../../../feature/docs/roadmap/release-queue-sql.md)分别记录重构边界。

## 场景覆盖

表中“已接”表示有对应执行器和断言，“本地实测”表示本轮通过实际采样。空白表示当前 Registry 未声明。先核实适用性再调整分母。

| 场景                                                                                                   | E2E                                                   | SSR                                                               | SQL                                                                                                   | Bundle                             | Load                         |
| ------------------------------------------------------------------------------------------------------ | ----------------------------------------------------- | ----------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- | ---------------------------------- | ---------------------------- |
| `post.detail`                                                                                          | 预览重访、讨论读回、无首页分支、真实直达已接          | 游客与订阅读者直达、已删除与不存在、Hydration 和页面 SQL 关联已接 | 游客及登录读者的 `Post` 与已删除状态查询本地实测                                                      | 生产首屏本地实测                   | 游客分散读和热点已接定期任务 |
| `post.upvote`、`post.undo-upvote`                                                                      | 列表及详情往返、本人按钮、独立游客、步骤与重试已接    |                                                                   | 两种操作的首次及重放本地实测                                                                          | 点赞回链至详情首屏共享目标         |                              |
| `post.page`、`post.preview`                                                                            | 无首页列表和预览已接                                  |                                                                   |                                                                                                       |                                    |                              |
| `post.track-view`                                                                                      |                                                       |                                                                   | 首次上报、即时重试和自报机器人排除，独立核对公开计数、私有状态和分析事件                              |                                    |                              |
| `post.create`、`post.edit`、`post.publish`                                                             | Publisher 发布后由独立账号读回                        |                                                                   | 草稿、独立保存、直接发布及重放、草稿发布、重新发布与过期快照拒绝本地实测                              |                                    |                              |
| `doc.edit`                                                                                             |                                                       |                                                                   |                                                                                                       | Workspace 文档编辑首屏生产构建     |                              |
| `landing.home`                                                                                         |                                                       |                                                                   |                                                                                                       | Landing 预渲染首页 HTML 与静态闭包 |                              |
| `doc.publish`                                                                                          |                                                       |                                                                   | Doc 队列发布、同命令重放、游客目录及公开正文读回本地实测                                              |                                    |                              |
| `workspace.initialize`                                                                                 |                                                       |                                                                   | 管理员进入 Workspace 使用的 `WorkspaceAdmission`、`CurrentCommunityGateFacts` 和 `Community` 分别实测 |                                    |                              |
| `post.emotion`                                                                                         |                                                       |                                                                   | 首次表情和公开计数本地实测                                                                            |                                    |                              |
| `comment.upvote`、`post.collect`                                                                       |                                                       |                                                                   | 首次、同 ID 重放、新 ID 重复操作和撤回均本地实测，另核对游客不得写入                                  |                                    |                              |
| `post.trash`、`post.restore`、`post.permanent-delete`                                                  |                                                       |                                                                   | 隐藏、恢复、过期回收站条目拒绝、评论及附件引用清理本地实测                                            |                                    |                              |
| `comment.page`                                                                                         | 真实翻页已接，客户端 ID、缓存及 99/100/101 拆批已验证 |                                                                   | 两种分页、嵌套与 10/50 条作者增长本地实测                                                             |                                    |                              |
| `comment.create`、`comment.reply`、`comment.emotion`                                                   | 独立步骤及读回已接                                    |                                                                   |                                                                                                       |                                    |                              |
| `ticket.transition`                                                                                    |                                                       |                                                                   | User 启动、未完成 Worker 阻断、Worker 完成、Case 解决与过期版本拒绝本地实测                           |                                    |                              |
| `ticket.move`                                                                                          |                                                       |                                                                   | 10／100／1,000 条列内与跨列移动、旧版本拒绝、社区 Gate 行锁等待本地实测                               |                                    |                              |
| `ticket.publish`、`ticket.unpublish`                                                                   |                                                       |                                                                   | 发布审阅版本、移回草稿、生命周期版本与公开可见性本地实测                                              |                                    |                              |
| `ticket.kanban`                                                                                        | 公开读取已接                                          |                                                                   | 游客与内部多列分页、权限和草稿隔离本地实测                                                            |                                    |                              |
| `ticket.page`、`ticket.detail`、`ticket.timeline`                                                      |                                                       |                                                                   | 双视图、来源和日期窗口本地实测                                                                        |                                    |                              |
| `assets.reference`                                                                                     |                                                       |                                                                   | 真实 GraphQL 引用分页、规模增长、跨社区拒绝本地实测                                                   |                                    |                              |
| `background.outbox`、`background.oban`、`background.projection`                                        |                                                       |                                                                   | 受控积压分批入队、缺失调度恢复、点赞批量发布及空闲重领本地实测                                        |                                    |                              |
| `doc.detail`、`changelog.detail`、`community.about`                                                    | 公开读取已接                                          |                                                                   |                                                                                                       |                                    |                              |
| `dashboard.appearance`、`dashboard.seo`、`dashboard.info`、`dashboard.kanban`、`dashboard.docs-marker` | 权限、预览或跨身份读回已接，部分保存走 API            |                                                                   |                                                                                                       |                                    |                              |
| `dashboard.widget-installation`                                                                        | Widget 安装、复制、轮换和重新启用已登记               |                                                                   |                                                                                                       |                                    |                              |

仍待扩展的代表性变体包括独立于回收站的权限拒绝 SSR、真实并发 worker 在队列停止写入后的端到端追平、PostgreSQL 与操作系统级冷缓存负载和浏览器交互指标。候选链路见[原始盘点](../../../ideas/performance-ci.md#主要业务链路清单)。

## CI 的 JavaScript 运行时

验收 Workflow 使用 [Bun 版本文件](../../../../scenarios/.bun-version) 固定场景工具运行时。选择、计划验证、SQL 和 Bundle 编排、报告汇总及定期 Load 请求循环由 Bun 执行。Playwright 用例发现和浏览器驱动继承场景工具的 JavaScript 运行时。各应用使用 Bun 运行 Vite 生产构建，依赖使用 pnpm 和同一份锁文件。Bundle 使用固定版本的 Bun 压缩器生成 gzip、Brotli 数据，样本记录运行时与压缩库版本。切换压缩器后的首轮历史对照可能不可比，保留候选实测，后续使用同一 Bun 版本重测两侧。

选择作业直接由固定版本的 Bun 生成计划，保留计划摘要与候选、基准版本绑定。

```bash
bun scripts/scenarios/select.mjs --base HEAD --full > .playwright/plan.json
bun test scripts/scenarios/*.test.mjs
bun scripts/scenarios/run.mjs comment.page --check sql --scheduled
```

本地 Node v24.12.0 与 Bun 1.4.5 对照中，规划输出四次一致，本轮 45 项场景工具测试在两个运行时均通过。一次交错运行中 Node 两次分别为 2.760 和 1.635 秒，Bun 为 2.287 和 1.703 秒。直接使用 Bun gzip 时，同一生产图的 JS gzip 由 467.954 KB 变为 467.186 KB，CSS gzip 由 29.227 KB 变为 29.312 KB。该轮固定压缩器后采用 Node 口径。 计划不一致时运行时对照会失败，产物列出存在差异的计划字段。

## 比较、策略和产物

- [性能 Workflow](../../../../.github/workflows/scenario-performance.yml)每个 PR、`dev` / `main` push 和手动运行先生成计划。SQL 和 Bundle 并行执行。Bundle 按应用去重构建，社区、Workspace 和 Landing 专属路径只选择对应应用，共享前端依赖改动展开到使用者。两类作业各自在同一 runner 检出并重测基准与候选，候选和基准用各自锁文件。目标分支缺执行器或同口径样本时报告不可比。基线步骤尝试后失败、取消或缺产物时，汇总记为 `baseline-failed` 并保留候选实测。
- [全栈 E2E](../../../../.github/workflows/e2e-scenarios.yml)保留全量，报告按最终尝试列出未选中的失败、超时和中断，单列重试恢复。逐个核销已选原生用例并双向核对业务归属。必需步骤由清单独立声明，最终尝试必须提供对应步骤结果。浏览器和 Load 的汇总在执行作业失败或取消后继续上传已有诊断，并将汇总检查标为失败。[Community Build](../../../../.github/workflows/build-community.yml)先生成同口径场景计划；统一 PR 入口选中构建领域后执行生产构建、消费该产物的 Worker prebuilt dry-run，以及基于模拟 GraphQL 的开发 SSR 检查。它们分别汇总。
- 普通 PR 的全量浏览器检查按[成本分配器](../../../../frontend/e2e/ci/browser-shards.mjs)分到四台独立 Runner。先从最近成功的统一 PR 运行读取文件耗时；缺失、损坏或非双 worker 历史时，使用仓库保存的 R25–28 成功双 worker 文件耗时中位数与 R25–27 固定阶段成本，按两 worker、原生文件内串行和 Monitor 优先估算片尾；新文件取历史中位值。历史只能决定归属，不能排除用例。Monitor 与 Inbox 固定第 1 片；其余文件按剩余成本动态分配，并为第 2、3 片的 BS2/BS3 独立检查预留准备预算。每片两个 worker、`fullyParallel: false`，同一文件内串行。已审阅的五条纯 Community 游客读取在 Registry 声明服务、home 数据和来源摘要，Community→Auth/Phoenix 闭包只在历史模型的最长片和总成本均不劣时归组，完整 41 场景当前仍保留四片全栈，避免廉价游客片挤占容量；生产依赖变化、来源漂移、未知场景或缺可信计划均全栈回退。写入仍使用各自独立数据库、Seed run、角色和浏览器上下文，每片保留实际 home 数据准备。BS2 和 BS3 分别由第 2、3 片执行并留证。手动全量使用单片，可选 `e2e_workers=1` 或 `2`；SSR、Load 和本地入口保留各自配置。历史缺失回退仍覆盖全量；分片计划缺失或与原生清单不符会失败。
- 每片先以未分片的 Playwright `--list` 生成原生全量清单。`Browser or load summary` 核对四片的场景计划、成本分片计划、工具链、锁文件、提交、run、attempt、报告摘要和清单一致性。每个场景键必须在所属文件和分片中恰好成功一次。漏跑、重复、错片、重试、失败或缺报告均阻止签收。合并后仍核销业务步骤、SQL 和清理断言。合并报告时长取最慢片的浏览器时长，整轮墙钟另计准备、排队及汇总。
- [SQL 准备](../../../../scripts/ci/prepare-sql.sh)在同一 Runner 上分离基线和候选 checkout、依赖、编译产物、锁文件与数据库。共享安装串行，两侧编译可并行。按各自版本从空库迁移，串行实测基线和候选。按同一计划、请求和采样口径核对两侧，缺失或不可比时保留原因。历史结果只用于[影子对照](../../../../scripts/scenarios/sql-ci.md)，每轮仍执行真实测量。
- [PostgreSQL 镜像](../../../../scripts/ci/postgres-cache.py)仅在同一 PR 内复用，由浏览器第 1 片发布。核对 Dockerfile、官方基础镜像摘要、平台、基础层、归档校验和、镜像 ID 与版本。缓存不可用或身份不符时按 Dockerfile 完整构建。每片仍启动独立容器、核对数据库身份并迁移。[应用 BEAM](../../../../scripts/ci/elixir-app-cache.mjs)与依赖分开，按工作区、工具链、编译环境和输入内容核对清单与产物摘要。失配时重新编译，命中后仍执行 Mix 编译。镜像和 BEAM 复用均不包含数据库状态或测试结果。
- Full-stack 的浏览器系统包下载缓存在 Runner 专属临时目录，按 Runner 镜像版本、架构、pnpm 锁文件与缓存实现隔离。复用前逐包核对本机官方 APT 索引的版本、架构与 SHA256。索引缺失或不匹配的归档删除后冷装。每次仍运行 Playwright 官方 `install --with-deps chromium`，保留系统依赖、字体、签名校验及安装失败传播。缓存不可用时退回原安装。
- [定期 Load](../../../../.github/workflows/scenario-nightly.yml)每天 18:35 UTC 运行。使用专属社区的六篇已发布 Post，分别给单篇热点和五篇轮转分配互不重叠的文章。准备阶段结束后关闭测试服务，再启动隔离 Phoenix 进程。先读取每篇文章一次，记录首次读耗时和失败率。该窗口只代表新 API 进程中的首次详情读取，数据库仍保留造数后的状态。所有首次读取结束后，才预热并按并发 1 和 4 采集正式热读窗口。有效样本不足时不判定尾延迟回归。同一 runner 按基准 → 候选 → 候选 → 基准交错运行，每个窗口重建并准备自己的临时数据库。汇总从独立目标清单核对所选键，每个目标都须有两轮完整的候选窗口。按轮核对请求文档、工具链及负载条件，再显示指标增量。基准早于负载协议时只保留候选实测，并标明不可比。按当前配置，四轮共 320 秒正式测量窗口，基准缺失时为 160 秒，准备、服务重启、首次读、预热和报告耗时另计。同一定期 Workflow 并行运行深页 SQL 与生产 Bundle 对照，以及文章详情真实 SSR 的冷浏览器和同一浏览器重访。浏览器报告记录 Hydration 和 LCP。共享 runner 的时间数据只作观察。
- 计划绑定基准、候选、清单、选择器与差异路径。显式提交模式要求干净的检出目录，本地工作区模式绑定未提交内容摘要。报告绑定相同计划、两侧提交、Workflow、Job、run 与 attempt，并包含产物摘要。固定样本按计划逐项核销，漏采和多采都会使完整性检查失败，预算仍可保持 Report Only。缺失、采集失败、执行失败、不涉及与不可比使用独立状态。无预算的样本也会显示实测值。基准缺失、重复或执行失败时，摘要保留候选值与不可比原因。重跑整次 Workflow 才生成完整的新 attempt 证据。可比样本保留查询字段、SQL 指纹次数和新增依赖路径差异。CI 摘要显示变化最大的三个指纹及每组一条引入路径，完整差异在 JSON 产物中。
- [SQL 预算](../../../../scenarios/budgets/sql.json)和 [Bundle 预算](../../../../scenarios/budgets/bundle.json)现为 Report Only。测量器已有绝对上限、跨规模、同维度差值及限时例外。严格检查按目标分支策略计算，候选改动单独试算，降低模式、删除预算维度或触发路径会被识别。 性能、浏览器及 Load 汇总在独立作业中执行，优先从已批准的目标提交提取场景脚本。首次接入而目标提交没有汇总器时，产物标记为首次接入观测，完整性检查继续生效，严格预算尚不启用。同版本跨规模比较只使用候选窗口。跨版本比较的目标分支执行失败时，单独标记基线失败。例外只放行指定比较键的数值增长，需要负责人、原因、截止日与最大允许值。
- 启用首个严格策略前，在真实 PR 周期验收工作流触发、全量对照、稳定样本及最终分支保护状态。由仓库负责人保护汇总 Workflow 和策略路径，分别将执行与汇总纳入真实分支保护验收。调整测量口径时重建可比基线。

产物默认写入 `.playwright/scenarios/`。给已有计划汇总时运行 `pnpm scenario:summary --plan <plan.json> --artifacts <执行器报告根目录> --output <summary.json>`。E2E 对照使用 `--browser`，定期执行使用 `--load`，System 分片使用 `--system`。汇总只消费本次计划和运行的报告。

## 本地观测记录

基准 HEAD 为 `3b19c0a88`，实测版本包含本轮未提交改动。Node 24.12、Elixir 1.20.5、OTP 29、PostgreSQL 14.23，macOS arm64。报告时间用于定位慢窗口，样本不足以建立运行时预算。

| 检查                                            | 本地观测                                           |
| ----------------------------------------------- | -------------------------------------------------- |
| 公开评论，10 / 50 条                            | SQL 41 / 40 次，用户表 SELECT 2 / 2 次             |
| Offset 两页                                     | SQL 41 / 36 次                                     |
| Cursor 两页                                     | SQL 40 / 35 次                                     |
| 嵌套评论、置顶与回复                            | SQL 47 次                                          |
| 点赞首次 / 重放，撤销首次 / 重放                | SQL 34 / 25 次，31 / 25 次                         |
| 直接发布首次 / 重放                             | SQL 144 / 12 次                                    |
| Post 创建草稿 / 保存修改                        | SQL 81 / 92 次                                     |
| Post 草稿发布 / 重新发布 / 过期快照拒绝         | SQL 110 / 91 / 33 次                               |
| Post 详情 GraphQL，游客 / 登录读者 / 已删除状态 | SQL 17 / 19 / 8 次                                 |
| Post 浏览上报首次 / 即时重试 / 机器人排除       | SQL 17 / 12 / 9 次                                 |
| Dashboard 初始化，`Community` / `SessionState`  | SQL 7 / 4 次，按操作独立采样                       |
| Doc 队列发布首次 / 同命令重放                   | SQL 276 / 14 次                                    |
| 评论点赞首次 / 重放 / 重复 / 撤销               | SQL 49 / 12 / 33 / 43 次                           |
| 帖子收藏首次 / 重放 / 重复被拒 / 移除           | SQL 66 / 26 / 24 / 61 次                           |
| 表情、移入回收站、恢复                          | SQL 61、64、59 次                                  |
| 过期回收站条目恢复被拒绝                        | SQL 9 次，保留当前回收站条目                       |
| 永久删除，0 / 20 条评论                         | SQL 117 / 137 次                                   |
| 永久删除，1 / 20 个附件位置                     | 两侧均为 SQL 117 次，保留另一篇文章的共享引用      |
| Ticket User 启动 / Worker 完成 / Case 解决      | SQL 61 / 61 / 59 次，未完成 Worker 阻断 SQL 23 次  |
| Ticket 单列 / 跨列，10／100／1,000 条           | 各规模均为 SQL 49 / 54 次，各更新 1 行 Ticket 状态 |
| Ticket 公开发布 / 移回草稿                      | SQL 109 / 81 次                                    |
| Ticket 列表，游客前两页 / 内部页                | SQL 17、17 / 49 次                                 |
| Ticket 看板，游客 / 内部                        | SQL 29 / 74 次                                     |
| Ticket 详情，游客 / 内部，及公开时间线          | SQL 16 / 37、5 次                                  |
| 资产引用，10／50 条，页大小 10                  | 三个采样页均为 SQL 18 次                           |
| Outbox 积压，120 条分两批并空轮询               | SQL 4、4、1 次，全部仅入队一次                     |
| Oban 空闲检查 / 修复 4 条调度                   | SQL 1 / 17 次                                      |
| 点赞投影 worker 首次 / 重放                     | SQL 42 / 1 次，作者通知仅生成一次                  |
| Post 详情客户端首屏 JS，原始 / gzip / Brotli    | 2,423.023 / 467.954 / 379.833 KB                   |
| Post 详情客户端首屏 CSS，原始 / gzip / Brotli   | 192.376 / 29.227 / 22.981 KB                       |
| Post 详情 SSR JS 静态闭包，原始 / gzip / Brotli | 7,684.625 / 1,355.283 / 1,033.464 KB               |
| Dash 文档编辑首屏 JS，原始 / gzip / Brotli      | 5,225.589 / 1,267.674 / 1,004.292 KB               |
| Dash 文档编辑首屏 CSS，原始 / gzip / Brotli     | 195.418 / 30.395 / 23.982 KB                       |
| Landing 首屏 JS，原始 / gzip / Brotli           | 1,902.417 / 296.695 / 245.047 KB                   |
| Landing 首屏 CSS，原始 / gzip / Brotli          | 201.130 / 31.399 / 24.892 KB                       |
| Landing 预渲染首页 HTML，原始 / gzip / Brotli   | 387.002 / 68.741 / 47.914 KB                       |

同一生产目标由 `post.detail` 和 `post.upvote` 共享。实测引入编辑器后，首屏编辑器模块由 0 变为 6，JS gzip 变为 1,024.656 KB，增量 556.702 KB。还原后为 0 个及 467.954 KB。初始图已有一个 Dash Wallpaper GraphQL Schema 模块，暂未设为禁止项。 评论翻页代理接入后，客户端首屏 gzip 实测保持 467.954 KB JS、29.227 KB CSS，SSR JS 静态 gzip 较上一次本地构建增加 0.243 KB。

受控 N+1 注入在两个样本追加逐条用户查询，用户表 SELECT 变为 12 / 52 次，跨规模增长由 0 变为 40。使用报告通过同一门禁计算，限制设为 0 的受控严格策略可检出回归。常规 SQL 计划登记 47 个 case，夜间计划另含评论深页、Ticket 移动的列规模及社区锁等待、Outbox 积压交接、Oban 调度恢复和互动投影共六个 case。定期深页 case 使用 220 条根评论，实际从第 181 条起返回 20 条，offset 和 cursor 分别执行 37、35 次 SQL。另在统计窗口结束后对实际分页 SELECT 执行 `EXPLAIN (ANALYZE, BUFFERS)`。该夹具中两种排序节点实际处理 200、21 行，命中共享块 1,798、358 个。报告保留节点类型、处理行数、循环和 Buffer 统计，绑定参数仅在 ExUnit 进程中用于解释该查询。Community 单目标生产构建与测量先前本地约 30–39 秒，三个应用最新同一计划重测耗时 85.9 秒，每个应用构建一次。Dash 和 Landing 的首轮观测暂未设预算。Ticket 移动测量前用真实内部列表核对 10／100／1,000 条列规模。被移动条目和 Worker 经过正式创建命令，其他条目用原生内容仓与 Ticket 状态构建。调整夹具后单跑耗时 7.8 秒，移动查询次数与更新行数保持一致。 社区锁用例通过独立 PostgreSQL 连接持有真实社区行，确认 `moveTicket` 的连接已被阻塞后释放。报告保存从 PostgreSQL `waitstart` 到观察时刻的等待下界。夹具中的 Ticket 移动在断言后回滚，临时社区通过 Seed 清理。 完整定期 SQL 计划最新本地执行 35.5 秒，53 个 case 全部通过，77 个样本均与计划核对一致。此前社区行锁探针的等待下界为 2.536 毫秒。远程安装、缓存命中、排队、机时与误报率待真实 PR 运行记录。

已在目标 worktree 的隔离 Dev Hub 和 PostgreSQL 上完成真实 Chrome 验收，覆盖点赞往返、评论翻页、文章 SSR 与 Hydration、讨论发布并由游客读回。

评论翻页的每个点击窗口均从首屏 20 条翻到下一页 1 条，并逐条核对评论标识。游客只有 `PagedComments`，Offset 和 Cursor 分别执行 SQL 36、35 次。非作者成员还各发起一次单 ID 的 `CommentViewerStates`，两个窗口分别执行 SQL 64 次（38 + 26）和 63 次（37 + 26）。这四个窗口的 6 个 GraphQL 请求均成功并有唯一、完整的 SQL 样本。审核通知仅在当前账号是内容作者时请求，服务端继续校验所有权。[审核通知组件](../../../../frontend/core/unit/AlertWall/ReviewNotice.tsx) · [评论翻页浏览器用例](../../../../frontend/e2e/scenarios/community/post/comment-page.live.spec.ts)

文章详情的游客和订阅者冷浏览器与同浏览器重访各发起 5 个服务端 GraphQL 请求，分别执行 SQL 68 次与 64 次，Hydration 均没有重复发起首屏 `Post` 或 `PagedComments`。已删除页返回 HTTP 200，不存在页返回 HTTP 404，保留预期拒绝的逐操作证据。远程定期任务实跑和远程 PR 基线仍待核验。部署与分支保护待目标分支维护者核验。

Workspace 迁移后，浏览器原生执行键改用 `workspace.*`，Dashboard 配置业务场景的 `dashboard.*` 标识仍对应原配置合同。文档编辑器 Bundle 在候选构建中使用 Workspace 应用和路径；测量键 `dash.doc.editor` 与依赖分组键 `dash` 保持不变以便精确核销迁移前目标分支的生产构建产物。历史测量键不参与运行时路由、应用包或部署身份选择。

## GraphQL N+1 跨规模检测

列表、批量状态及关联加载变更按 [GraphQL N+1 跨规模回归检测](sql-n-plus-one.md) 选择对应 SQL case，核对同一正式 operation 在实际 1/20 规模下的总量、指纹重复及绑定组合。P0 目前仅报告数值风险，执行与采集完整性仍由场景验收保护。
