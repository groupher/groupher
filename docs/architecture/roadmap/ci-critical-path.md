# CI 耗时与全栈场景优化计划

## 当前实施与验收

普通 PR 从首次触发到全部适用检查完成，目标 **180 秒**，上限 **300 秒**。计入排队、依赖等待、失败重跑及间隔。分别记录 push 到触发、必需检查、全部 Actions 和外部评审。按实际 `completed_at` 计算，缺失时把 `updated_at` 标为近似值。并行步骤取实际墙钟，累计用例时间和 runner-minutes 单列。同一提交、范围、Runner 和冷热缓存分组对照，单次运行只说明该次结果。

- 同一 PR 编号和 head SHA 下，GraphQL 与 Documentation 共用一个作业队列，Dev Hub 与 Icons contracts 共用另一个。各队列用 `queue: max` 保留等待中的作业，按实际入队顺序执行。推送按 run ID 和尝试次数隔离。原工作流触发、过期取消、检查名及失败传播均保留，Icons Bundle 独立执行。对照[第四轮全栈](https://github.com/groupher/groupher/actions/runs/53135737387)第 3 片启动前的 131 秒等待，分别核对各片启动时间、四项检查完成时间和整轮耗时。若出现漏跑、意外取消或总耗时增加，移除四个作业新增的 `concurrency` 块，保留原工作流级配置，同步撤下队列断言后重跑。

- [全栈场景](../../infra/tooling/acceptance/scenarios.md#比较策略和产物)在普通 PR 以四片、每片两个 worker 执行完整清单。独立汇总核对原生场景、分片归属、业务步骤和失败传播。手动单片保留对照入口。
- [性能检查](../../../.github/workflows/scenario-performance.yml)在同一 Runner 上分别准备基线与候选，独立空库迁移并串行测量 SQL。两侧按各自输入复用依赖和应用 BEAM，缓存失配时冷编译。PostgreSQL 仅复用已校验镜像，每次重新建库。具体身份检查与回退见[场景指南](../../infra/tooling/acceptance/scenarios.md#比较策略和产物)。
- [后端检查](../../../.github/workflows/backend-tests.yml)的八片测试立即启动。Validate backend 与 Seed、Workspace 验证等待 `setup` 结束后并行执行。预热失败仍执行两项验证，原失败继续生效。各任务独立安装依赖、编译并准备数据库。保留 `mix compile --warnings-as-errors`、[独立空库迁移](../../../backend/api/scripts/fresh_db_migrations.sh)和 Search 切换验证。第 7 片完成原生测试后，在专用空库 `groupher_server_search_cutover_test` 单独执行两项切换用例。各片在 `backend/api` 目录设置 `MIX_ENV=test` 和 `MIX_TEST_PARTITION`，使用原生 Mix 分片及双格式器。

```bash
elixir -r ../../scripts/testgraph/formatter.exs -S mix test --partitions 8 --exclude skip_ci --max-cases 8 --max-failures 1 --formatter ExUnit.CLIFormatter --formatter TestGraph.Formatter
```

[后端实测](https://github.com/groupher/groupher/actions/runs/53134756286)的 11 个作业全部成功。最后一项在触发后 279 秒完成，run 终态约 280 秒。八片的[文件耗时报告](../../../scripts/ci/backend-timing.mjs)核对合并提交的 805 个文件，4,940 项通过、165 项跳过、137 项排除。第 8 片日志确认镜像校验和加载耗时 4.4 秒。该次样本只覆盖后端，不能据此判断整个 PR 达标。

缓存异常时走冷构建。浏览器分片出现串扰、漏跑或证据缺失时判定检查失败。排查时可手动运行单片全量对照，工作流不会自动切换。保留原生八片、空库迁移、两侧实测和全部必需摘要。离线加权回放和影子选测只用于分析。

## 历史调查与阶段记录

以下记录保留当时配置和目标。2026-12-30 只读调查基于 [PR #788 的 4e43e67bc](https://github.com/groupher/groupher/tree/4e43e67bc)，2026-12-31 的本地实施见文末。与 [TestGraph](testgraph.md) 的本地连续开发实验分别核算。

## 判断

先保留 Playwright。全栈工作流在启动浏览器前已花费数分钟，浏览器阶段又把服务准备、真实业务操作和异步等待计在一起。现有数据能定位慢场景，尚不能证明浏览器驱动是主要瓶颈。第一轮优先拆解通知等待、串行执行和重复失败，其次核实环境准备。并行关注 SQL 性能对照，避免全栈提速后另一条工作流仍决定 PR 等待时间。

## 统一计时口径

- 开发者等待时间按同一个提交从首次触发到所有必需检查完成计算，含失败重跑和间隔。另记每次尝试的起止时刻及首次失败，不能将并行工作流相加。
- 单次工作流按该次 `run_started_at` 至完成计算。另列工作流启动、Job 创建、Runner 启动、步骤和收尾。依赖等待、并发组和 Runner 分配需分别查证。
- 成本另计全部 Job 的实际执行时间，包含失败和重跑。增加并发可能减少等待，但会增加 runner-minutes。

### 五次历史成功运行

| Full-stack scenarios                                                         | 首次触发到最终完成 | 最后一次尝试 | 尝试次数 |
| ---------------------------------------------------------------------------- | -----------------: | -----------: | -------: |
| [52718584999](https://github.com/groupher/groupher/actions/runs/52718584999) |              15:22 |        15:22 |        1 |
| [52524537827](https://github.com/groupher/groupher/actions/runs/52524537827) |              34:10 |        14:55 |        2 |
| [52521291340](https://github.com/groupher/groupher/actions/runs/52521291340) |              17:27 |        17:27 |        1 |
| [52510566993](https://github.com/groupher/groupher/actions/runs/52510566993) |              35:05 |        15:38 |        2 |
| [52489818136](https://github.com/groupher/groupher/actions/runs/52489818136) |              19:57 |        19:57 |        1 |

单位为分:秒。最后一次尝试中位数 15:38，首次触发至完成中位数 19:57。两次超过半小时的运行均在首轮 `Run browser scenarios` 失败后重跑。仅凭重跑成功不能认定是偶发失败。样本跨 PR，仅用于定位调查方向。

## 全栈耗时分解

[工作流](https://github.com/groupher/groupher/blob/4e43e67bc/.github/workflows/e2e-scenarios.yml)在普通 PR 传入 `--full-e2e`。[执行入口](https://github.com/groupher/groupher/blob/4e43e67bc/scripts/scenarios/run.mjs)在该模式下不按选测清单过滤。[Playwright 配置](https://github.com/groupher/groupher/blob/4e43e67bc/frontend/e2e/playwright.scenarios.config.ts)指定 Chromium、单个 worker、多个服务健康检查、全局准备和自定义报告。

| 阶段                      | [历史成功样本](https://github.com/groupher/groupher/actions/runs/52718584999/job/163158357319) | [#788 样本](https://github.com/groupher/groupher/actions/runs/52778533834/job/163361965622) |
| ------------------------- | ---------------------------------------------------------------------------------------------: | ------------------------------------------------------------------------------------------: |
| 工作流创建至场景 Job 启动 |                                                                                          46 秒 |                                                                                      135 秒 |
| Checkout                  |                                                                                          16 秒 |                                                                                       72 秒 |
| 构建 PostgreSQL 镜像      |                                                                                          40 秒 |                                                                                       41 秒 |
| 隔离库迁移及依赖准备      |                                                                                         120 秒 |                                                                                      185 秒 |
| 浏览器场景步骤            |                                                                                         623 秒 |                                                                          首次取样时仍在执行 |

#788 从工作流创建到进入浏览器步骤共 489 秒，已含上述准备步骤。历史样本的日志明确显示 `e2e-beam` 缓存未命中，且出现一次编译 1,973 个 Elixir 文件的记录。迁移步骤包含 `mix deps.get`、`mix run` 和 `mix ecto.migrate`，不能全算作数据库耗时。Checkout 使用完整历史，需先核实对照基线和计划生成的依赖。

### 优先调查收件箱和私密工单的四条用例

历史样本日志记录 41 条通过，1 个 worker。按列表报告的四舍五入值累加，用例约 559 秒。以下四条合计约 235 秒，占整个 623 秒步骤约 38%。余下时间包含其他用例及准备、报告、清理等开销。

| 用例位置，按历史日志行号                    |  约耗时 |
| ------------------------------------------- | ------: |
| `community/private-ticket.live.spec.ts:128` |   96 秒 |
| `community/inbox.live.spec.ts:511`          |   66 秒 |
| `community/inbox.live.spec.ts:444`          | 42.8 秒 |
| `community/inbox.live.spec.ts:183`          | 30.2 秒 |

[私密工单](https://github.com/groupher/groupher/blob/4e43e67bc/frontend/e2e/scenarios/community/private-ticket.live.spec.ts#L128)和[收件箱](https://github.com/groupher/groupher/blob/4e43e67bc/frontend/e2e/scenarios/community/inbox.live.spec.ts#L511)包含真实权限变更、订阅、通知和轮询。部分通知等待上限 135 秒，并非固定休眠。需要记录发布、任务入队、消费、通知可见、撤权和清理的实际时间，才能判断慢在业务异步链路、浏览器动作还是测试准备。

## 浏览器实施记录（2026-12-31，待运行验证）

历史两次首轮失败均落在 `community/post/interactions.live.spec.ts` 的取消评论 HEART 后访客读取：`guestHeart` 应为 0，实际仍为 1（Job `162502148064`、`162455003765`）。重试块每轮先 `guest.reload()`，内部断言此前使用默认 15 秒，外层预算为 20 秒；单轮等待会挤占重新加载最新服务端页面的机会。现与同一用例添加 HEART 时的做法对齐，取消后的单轮断言使用 1500ms，保留外层 20 秒、重载、帖子内容和 HEART 数量断言。这是基于失败日志与源码的重试结构修正；尚未在同等 CI 环境复现或验证，不能宣称已解决历史失败。

Inbox/Ticket 的流等待新增脱敏观测：保留每次调用的阶段、总体耗时、结果、请求次数、相对请求时间和响应耗时。原轮询条件、间隔、超时、负向与正向断言不变。夹具记录 Seed、登录、成员创建、私有成员导航、权限变更、浏览器会话关闭、清理预览与应用阶段。报告关联用例文件、Seed run、重试、worker、首末时间，并完整保留多次观测附件。客户端首次命中只能证明该次读取已可见；任务入队、消费、通知写入时刻仍未知，不能用此段总耗时替代队列证据。

实验入口为 `pnpm scenario:run <原有参数> --e2e-workers 1` 或 `--e2e-workers 2`；直接 Playwright 入口可设置 `SCENARIO_E2E_WORKERS=1|2`。无显式设置仍为单 worker，文件内保持顺序。使用同一固定计划、同一提交及同一完整补丁，分别输出到不同产物目录；保持场景集合、Runner、缓存、超时和重试一致，再核对实际执行身份与重试、最慢文件、worker 首末时间和墙钟。当前只提供对照入口，不将正式默认改为 2。

静态隔离核对：每条用例生成 UUID Seed run；成员、社区及清理按 run 归属；用户使用独立 BrowserContext；通过的用例先预览再应用本 run 清理，失败数据保留。全局 `home prepare`、固定服务端口、数据库连接池及后台队列仍共享；需要真实双 worker 运行证实无串扰、资源等待及漏跑。本轮未复用业务夹具、未删除准备、未改变全局准备；仅凭静态隔离不能证明共享资源可以安全并发。

## Playwright 专项排查

先用单个 worker 建立分段基线，再分别验证通知等待、并行执行和测试分层。每次只改变一个因素。历史样本中，社区介绍与文档阅读分别约 1.4 秒和 1.3 秒，同一浏览器执行私密工单却用了约 96 秒。场景差异值得先查，列表报告无法把这 96 秒全部归给 Playwright 或通知队列。

### 异步通知等待如何定位

以私密工单为例，先区分三个业务条件。内部更新不得向订阅者泄露，公开更新只投递一次，撤权后旧订阅失效。逐段核对这三个条件，不能用“最终收到一条消息”替代整条链路。

| 记录区间                                   | 要回答的问题                           | 若耗时集中在这里                                               |
| ------------------------------------------ | -------------------------------------- | -------------------------------------------------------------- |
| 用例开始到完成用户、社区、订阅准备         | 时间花在 Seed 子进程、登录还是页面操作 | 拆分夹具、登录和导航计时，检查重复准备                         |
| 发布请求到事务提交、任务入队               | 请求本身慢，还是任务延迟可执行         | 核对请求耗时、事务边界和任务计划执行时间                       |
| 任务可执行到消费开始，再到通知写入         | 等待调度还是实际处理慢                 | 分开检查队列积压、消费并发、重试及数据库耗时                   |
| 通知写入到收件箱接口首次返回目标记录       | 是否存在读取延迟或轮询间隔             | 记录请求次数、相邻请求间隔、每次响应耗时和目标记录首次出现时间 |
| 接口可见到页面断言通过，再到撤权与清理完成 | 前端刷新、权限生效还是清理拖慢         | 分别核对页面状态、旧链接访问结果和本次数据清理                 |

沿用现有运行 ID 和用例标识关联请求、任务与通知。只记录必要的脱敏标识、时间和结果。区分实际可见时间与首次轮询命中时间；缺少跨进程时间依据时保留未知，避免将整段等待归给队列。

当前部分用例上限为 240 秒，通知轮询上限为 135 秒，间隔配置为 0.5、1、2、5 秒。先测命中轮次及实际等待，再决定是否调整轮询。缩短间隔可能增加服务负载。若业务提供可关联的任务完成信号，可在完成后立即读取真实收件箱并继续核对 UI。对“不应收到通知”的断言，首次读到空列表不足以证明未投递，需保留原观察条件或证明对应事件已处理完毕。不得跳过后台消费、直接写入通知结果或放宽超时来换取通过。

### 并行执行如何验证

第一轮只比较相同 Runner 上的 1 个与 2 个 worker，按文件并行并保留文件内部顺序。历史样本里三条 Inbox 用例同属一个文件，合计约 139 秒。即便其他文件能同时执行，这三条仍在同一个 worker 内依次完成，因此不能按 worker 数推算提速倍数。

1. **确认隔离。** 按运行、尝试和用例分配用户、社区、订阅与数据标识，浏览器会话单独创建。检查共享队列、固定端口、数据库连接池和全局准备。清理只能回收当前用例拥有的数据，失败重试不得继承旧订阅或误删其他用例的数据。
2. **做同口径对照。** 固定提交、场景清单、Runner 规格、缓存状态、超时和重试策略。记录每个 worker 的首末用例、最慢文件、闲置时间、数据库连接等待、通知延迟、清理结果以及整个 Job 的墙钟。并行后用例耗时之和可能超过墙钟。
3. **核验结果。** 按场景身份对照计划与执行记录，保留跳过、失败和重试明细。检查并发写入的报告及截图是否冲突，尤其检查撤权、重复投递和跨用户读取。发生串扰、漏跑或不稳定时恢复单 worker，先查数据所有权。
4. **再决定是否扩展。** 若 2 个 worker 稳定且仍有 CPU、内存和连接余量，再评估 4 个。若慢文件决定收尾，先验证文件内用例可独立执行。跨机分片还要计入额外排队、编译、建库、全局准备和报告合并，只有端到端收益明确时才采用。

### 测试分层如何保持验收等价

先按业务行为逐项登记现有场景、前置条件、必需断言、失败证据和负责验证的层次。第一轮仅优化与目标行为无关的重复准备，保留现有真实端到端路径。下表以私密工单为例，列出各层适合承担的责任。

| 层次            | 适合验证的行为                                                       | 必须保留的边界                                                 |
| --------------- | -------------------------------------------------------------------- | -------------------------------------------------------------- |
| Playwright 全栈 | 用户点击订阅、真实通知到达、页面内容可见性、匿名访问及撤权后的旧链接 | 保留真实浏览器、服务、数据库和异步投递，覆盖跨层连接出错的情况 |
| GraphQL 集成    | 不同角色的访问结果、订阅选择、内部与公开字段过滤、重复操作的接口语义 | 使用真实鉴权和业务入口，不能据接口通过推断页面通过             |
| ExUnit 与数据库 | 任务生成、重复消费幂等、收件人选择、旧订阅失效和投递边界             | 直接验证业务状态和数据约束，仍由全栈场景证明实际投递链路       |

例如，若用例目标是订阅与撤权，先核对现有夹具是否已通过 Seed 或 API 创建用户与社区。只对剩余重复准备评估复用，保持身份、权限、初始数据和清理语义一致。若创建过程本身属于验收目标，仍需保留对应 UI 操作。

如后续提出迁移断言，先列出原场景与新证据的逐项对应关系，检查权限泄露、通知漏发、重复投递和 UI 未刷新等故障能否继续被发现。不能证明等价时保留原场景。本专项不授权删减 E2E、替换正式门禁或引入新的测试框架。

## 建议实施顺序

1. **先查两次首轮失败。** 对照失败步骤、用例、错误、重跑和各次输入。区分真实回归、数据串扰、服务未就绪和超时。禁止通过放宽超时、增加重试或忽略失败制造提速。
2. **随正常 PR 分段计时。** 从现有日志和报告提取服务启动、全局准备、Seed、页面导航、请求、通知等待和清理。缺失处只补最小计时，避免记录令牌或业务内容。分别记录缓存键、恢复结果、实际编译量及数据库迁移耗时。
3. **先验证隔离，再比较 1 与 2 个 worker。** 检查用户、社区、订阅、后台队列、数据库连接、固定端口及清理所有权。先按文件并行，保留文件内顺序。核对同一用例集合、断言、证据、失败传播和重复运行稳定性。单机受限时再考虑跨机分片及其重复准备成本。
4. **评估其他关键路径。** [性能验证](https://github.com/groupher/groupher/actions/runs/52778533797)共 12:29，SQL Job 到第 256 秒才启动，基线与候选测量分别 220 和 162 秒。核实环境可比性后再评估复用。[后端验证](https://github.com/groupher/groupher/actions/runs/52778533796)共 10:11，八分片执行 236～430 秒，启动相差 163 秒。拆开测试和准备耗时再评估均衡。该次 TestGraph 影子步骤跳过。
5. **最后决定是否换工具。** [Playwright 并行](https://playwright.dev/docs/test-parallel)和[跨机分片](https://playwright.dev/docs/test-sharding)已有可用机制。[Cypress Cloud](https://docs.cypress.io/cloud/features/smart-orchestration/parallelization)可按文件跨机调度，[Puppeteer](https://pptr.dev/)可用于浏览器控制对照。只有分段数据指向驱动瓶颈时，才值得用同一业务链路做小样本对照，计入迁移夹具、报告、权限隔离和维护成本。

## 验收与停止条件

按相同场景集合、Runner 规格及冷热缓存分组。报告样本数、单次墙钟、首次触发到签收、重跑率和 runner-minutes。保留真实服务、数据库、权限撤销、异步通知、清理、原始断言、失败传播、SQL 对照及所有正式门禁。若出现漏跑、串扰、证据缺失或失败被掩盖，退回原配置。先以 10～12 分钟作为全栈尝试的探索目标，不能据此承诺整个 PR 用时。

## 2026-12-31 专项实施与报告入口

当时以普通 PR 首次触发到所有必需检查完成的 P95 不超过 3 分钟为目标。当前先建立报告和对照，不能把配置修改、单个成功样本或末次尝试时长当成已达标。全栈与 SQL 原有断言、场景集合和失败传播继续保留；普通 PR、全栈尝试和 runner-minutes 分别核算。

### 当时的必需检查与文档变更口径

本轮核验的 `dev` 分支保护包含八项：`Validate source documentation`、`Build community`、`Frontend Vitest result`、`Browser or load summary`、`Performance summary`、`CodeRabbit`、`HeyDeer Review`、`cubic · AI code reviewer`。它们是当前签收边界；后端矩阵等额外检查的耗时另列，不能将所有检查之和视为签收时间。

纯 `docs/architecture/roadmap/` 下普通 `.md` 的新增或修改，应按 PR 相对基线的累计 diff 判断。向已有代码 PR 再追加一次文档提交，仍是代码 PR，不能仅按最后一笔提交转入文档轻路径。本轮已在 `build-community.yml`、`frontend-vitest.yml`、`e2e-scenarios.yml`、`scenario-performance.yml` 接入纯文档累计 PR 快速路径：从事件固定 base SHA 读取 `.github/actions/classify-roadmap-pr/classify.py`，只有完整确认累计变更均为该目录下模式 `100644` 的普通 Markdown 新增或修改时，才保留必需摘要并跳过对应昂贵步骤。push、未知差异、删除、重命名或非普通文件均进入完整验证；固定 base 缺少分类器时也完整验证。required checks 名称与源文档验证保持原有边界。

追加文档 shadow 是另一个离线入口 `.github/actions/classify-roadmap-pr/shadow.py`，不接入工作流。它核对同一 PR、同一目标基线的前一成功 head、完整检查回执及追加差异，仅输出 `candidate`、`reasons` 和离线证据状态；`authorizes_skip` 始终为 false。它不计算等待时间，也不授权已有代码 PR 复用旧结果免测。

PR #788 的最终累计 diff 涉及 122 个文件。`5938fcb2a` 这次提交仅修改 9 份路线图 Markdown，但当时共有 91 条检查：73 success、5 cancelled、3 failure、9 skipped、1 neutral。后续 `e2dd538a6` 仅修改 1 份 Markdown，观察区间为 15:45:48–16:03:42 UTC；[全栈运行 52784054574](https://github.com/groupher/groupher/actions/runs/52784054574)为 17:54，[性能运行 52784055673](https://github.com/groupher/groupher/actions/runs/52784055673)为 14:38，其中 SQL baseline/candidate 分别约 222/143 秒。这两次末提交都不能证明“纯文档 PR 触发全部检查”，也不能用来代替累计 diff 和必需检查的口径。

### 后端与旧 PR 资源回收

`backend-tests.yml` 的 setup 在编译依赖缓存未精确命中时预编译 `test` 依赖，八个分片与 validate 只读恢复。编译缓存限定为 `_build/test/lib/*`，排除应用 `groupher_server`，不复用应用编译结果；精确键包括 OS、架构、工具链、lock、Mix 项目和 config。setup 记录缓存键与命中结果，各分片记录缓存命中结果，原测试命令的耗时与结果由 GitHub 步骤报告统计。未删减测试、分片或检查；尚需远端冷热缓存样本确认实际重复编译量和净收益。

后端、前端 linter 与 typecheck 仅取消同 PR 的旧运行。push 使用独立运行组；`e2e.yml` 已有策略保持原状。取消节省量按被取消整次运行内已经消耗的所有 Job 时长核算，不能只看最后一个 cancelled Job。

SQL baseline 在 `scenario-performance.yml` 使用 `.scenario-baseline` 专属的 `deps` 与 `_build/test/lib/*` 缓存，排除 `groupher_server`，按 baseline 自身的工具链、Mix 项目与 lock 定键，和 candidate 分开。此优化只复用依赖，baseline 与 candidate 仍各自创建隔离数据库、执行真实 SQL 测量并保留对照结果；不缓存或代替测量输出。

### 分类器与追加文档 shadow 用法

正式分类器由工作流传入 GitHub 事件文件与当前 checkout，不应手工构造输出代替正式检查。离线测试入口：

```bash
python3 -m unittest discover -s .github/actions/classify-roadmap-pr -p 'test_*.py'
python3 .github/actions/classify-roadmap-pr/shadow.py < /path/to/shadow-input.json
```

下面仅展示 shadow 输入结构，`base`、`head`、`previous` 必须替换为当前 checkout 可读取的真实 40 位 SHA；`required_checks` 和 `receipts` 必须替换为同一 PR 当时完整的检查清单及成功回执。示例中的单项检查不是本项目完整签收边界。

```json
{
  "repository": "groupher/groupher",
  "pull_request": 788,
  "base": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "previous": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
  "head": "cccccccccccccccccccccccccccccccccccccccc",
  "required_checks": ["示例检查"],
  "receipts": [
    {
      "check": "示例检查",
      "head": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "base": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "conclusion": "success",
      "event": "pull_request",
      "repository": "groupher/groupher",
      "pull_request": 788,
      "run_id": 123
    }
  ]
}
```

输入不完整、旧 head 不是祖先或追加差异不满足普通路线图 Markdown 条件时，报告相应 `reasons`。即使 `candidate=true`，结果仍标记为未核验的离线输入，不是平台成功证据或免测许可。

### 只读统计入口

统计脚本不依赖项目安装，使用 Node 与已登录的 `gh`，逐次读取指定 SHA 的每个运行及其全部 attempt；也可限定一条工作流运行，避免为轻量验证抓取整个 SHA。

```bash
node scripts/ci/critical-path-report.mjs groupher/groupher <完整40位SHA>
node scripts/ci/critical-path-report.mjs groupher/groupher <完整40位SHA> --run <RUN_ID>
node scripts/ci/critical-path-report.mjs groupher/groupher <完整40位SHA> --run <RUN_ID> --context <其他RUN_ID> <旧SHA的RUN_ID>
node scripts/ci/critical-path-report.mjs --fixture /path/to/attempts.json
node --test scripts/ci/critical-path-report.test.mjs
```

离线输入为 `{ "sha": "...", "attempts": [{ "run": { ... }, "jobs": [...] }] }`，`run` 和 `jobs` 使用 GitHub Actions API 的原字段。单次运行模式校验 `head_sha`，并保留该运行全部重试。

使用 `--context` 在命令末尾列出一个或多个同期运行 ID，读取这些运行的全部 attempt。离线输入可增加与 `attempts` 同结构的 `context` 数组。两组不能重复同一运行的同一 attempt。省略 `--run` 时，目标 SHA 的工作流都在 `attempts` 中。限定单次运行时，汇总只覆盖该运行。同一 PR 同一 SHA 的其他工作流不计入外部竞争。

`overlap` 仅统计显式提供的样本。首次 attempt 从运行创建时起算，重跑从该次启动时起算，均截至最后一个已知完成时间的 Job。其他 PR 记入 `otherPR`，同一 PR 更早创建的不同 SHA 按旧版本推断，记入 `olderSHA`。无法判定归属的 attempt 单列为 `unknownAttempts`。只累计窗口内已分配 Runner 且时长已知的区间。若已有时间能确认 Job 在窗口外，缺失时长或无分配记录也不计入窗口。未提供 `context`、目标运行无法确定唯一 PR 或缺少有效窗口时，`overlap` 为 `null`。

输出包含各 workflow 的首次触发到首次成功完成时间（后续成功重跑只累计成本，不延长该时间）、各 attempt 墙钟近似值、失败步骤、分片启动延迟、已知 runner-seconds、取消运行成本，以及 SQL Job 内 `Measure baseline when supported` / `Measure candidate` 的真实测量步骤耗时（排除缓存恢复与 Post 保存步骤）。API 的 `updated_at` 只是终态近似时间；Job 启动延迟混合依赖、并发组与 Runner 等待，不能冒充纯排队。缺失时长单独计数；运行中的完成时间保持未知。首个失败按步骤结束时间判断；存在缺失或无效结束时间时，`firstFailure` 为 null、`failureTimingUnknown` 为 true，并保留 `failedSteps`，不推测失败先后。SHA 校验后统一为小写再读取与匹配。脚本不读取分支保护，因此不能直接宣称输出是 required checks 签收时间；旧 SHA 的取消成本需要另行采样。

### 尚未启用与验收限制

本轮不启用严格耗时预算、已有代码 PR 追加文档后的旧检查复用免测、后端动态选测或分片重平衡，也不迁移浏览器框架、删减全栈断言、复用 SQL 测量结果或提高失败重试。离线统计测试和工作流静态检查不证明远端缓存行为、冷热收益或 P95 达标。后续先按相同 SHA、Runner 与冷热缓存分组采样，核对必需检查签收、全 attempt 失败重跑及资源成本，再决定严格门禁。
