# CI 验证编排

PR 的唯一执行入口是 [`pr-verification.yml`](../../.github/workflows/pr-verification.yml)。领域工作流通过 `workflow_call` 接入，保留各自的 `push`、手动、夜间及发布边界。PR 调用不传部署密钥，不修改分支保护。`merge_group` 与入口手动重跑使用全量范围。

## 可信计划

入口从事件固定的 base SHA 提取 [`pr-plan.mjs`](pr-plan.mjs)，按累计 `merge-base(base, head) → head` 计算变更，记录重命名两侧、删除、head、实际合成提交及 tree。领域拿到 `ci-plan` 与 `ci-plan-id`，空输入表示原生全量。共享工具链、工作流与未知路径回退全量。已登记的应用与公共源按领域闭包选择：后端运行时不重复验证不消费其源码的前端构建；前端运行时不触发API发布镜像。独立应用只构建本应用，Core公共源覆盖四个前端应用，Press单独构建。API镜像只按Docker实际COPY（含`backend/api/scripts/production_seed.sh`）与Dockerfile/.dockerignore输入选择。Docker COPY边界与已审计快照不一致时，基线策略自动撤销免检并全量执行，直到受信策略更新。Core公共源因后端凭据测试直接消费生成GraphQL操作，仍保留后端跨语言验证。文档、原生独立测试及明确工具目录保留各自领域；仅新增或修改独立 `_test.exs` / 前端 `.test` 文件且其余改动为文档时，受信策略直接签发这些测试文件；后端业务源码及未获证明的删除、改名、辅助文件、宏/动态依赖继续原生全量。前端应用生产源码仅在受信双侧静态依赖图证明范围内使用文件超集：未知生成、动态或文件读取边的所有原生测试消费者强制必跑，改动测试也必须保留；共享 Core、配置及缺证回退全量，不能忽略图缺口。后端独立测试同时要求 Git 双侧源码证据：只有单个 Test 模块且无宏、动态 Code/Module 或外部资源特征时才签发，执行前再次核对 after 内容摘要。独立测试只运行 native 能力与自身格式检查，两个 Search 专项文件额外保留 Search cutover；缺证仍展开全部能力。TestGraph 与 Vitest 原生 affected 探针保留观察与对照，不把候选集合自动提升为免检授权。

首次上线时 base 没有新版 planner，入口固定全域执行，并检查没有任何免检。策略随 PR 修改时也全量。新策略只有进入受信基线后才能授权后续 PR 的免检。GraphQL 文档与生成类型检查始终保留；SDL 生成和预算 replay 在完整契约输入或未知输入下执行。GraphQL 的三个执行能力独立准备，不设置全局重型 Prepare 屏障。

计划同时包含 `targets.frontend`、`targets.reactDoctor`、`targets.e2e`、`targets.vitest`、`targets.browser` 、`targets.backendCapabilities` 与 `backendFiles`。执行器及 Coverage 逐项消费同一清单；独立应用的质量、诊断与构建不展开其他应用。Landing 的注册场景只有 bundle，浏览器交互由独立 Landing E2E 核验。生产依赖尚无证明的 Browser/Vitest 保留 `full-suite`。

执行前计划上传为 `ci-plan`。独立核销再次从相同受信基线计算计划，逐字核对，不能使用候选收据重新解释计划。策略缺失、身份漂移、缺失/重复执行收据、失败、取消与未经证明的 skip 都失败；只有基线策略的 `proven-unrelated-input` 可以不涉及。原生文件/场景覆盖由各领域内部核销，统一核销再验证该领域实际执行的命令、文件/分片收据及版本身份。

## 调度及产物

计划之后分别启动 dev/test 编译生产者和不依赖编译的领域。相同输入的共享产物由生产者一次生成；选中 native 时，test 编译和干净模板在同一 runner 连续完成，避免中间排队、重复工具链准备与下载。仅需编译时保留 compile 入口；dev 在选中 Browser 时同样连续生成编译与 Home 模板，省去额外 runner 排队、工具链准备和编译产物下载；未选中 Browser 时只编译。test 的 integration、search 和 GraphQL replay 同时依赖这个生产者，选中 native 时也会等模板完成，收益以真实 CI 关键路径核对。dev 的静态消费者在选中 Browser 时会等 Home 模板完成；Browser 只等待 dev，后端与 GraphQL 各自消费所需环境，不等待整个后端测试完成。SQL 的 baseline/candidate 仍在同一 runner、不同源码与独立库实测，不消费不匹配的合成树产物。SQL 应用缓存只在编译签收后、迁移和测量前显式保存，避免 `mix test` 新增 `.mix_test_failures` 使缓存内容偏离已记录清单；恢复仍核对完整清单和 BEAM。test 生产者与 SQL candidate 的执行源码及编译环境不同，不跨身份共享。长链不等候静态检查。reusable 的并发 group 使用静态领域前缀，避免 `github.workflow` 在调用时指向同一 caller 导致跨领域取消。GitHub 不保证 matrix 声明顺序就是全局优先级，历史调度模拟不能当作线上保证。

数据库产物区分干净迁移模板 `dev.dump` / `test.dump` 与 Browser 专用 `browser.dump`。dev 模板生产者先封存干净库，再通过既有 `Seed.Home.Prepare.run()` 初始化一次 LiteHome 并封存业务快照；后端和 SQL 不消费带 Home 的库。Browser 各分片恢复至自己的新库，恢复后只读核对 Home、4 篇帖子、3 篇更新日志、标签/分组、发布身份及原有 Outbox/Search 状态，再写 `restored-browser.json`；消费端不再调用 Home Seed。登录态、场景写入、搜索归属和故障恢复继续独立，不能清空业务事件换取准入。

[`backend-db-snapshot.mjs`](backend-db-snapshot.mjs) 是生产、恢复和业务清单核销的共用实现；[`backend-db-template.mjs`](backend-db-template.mjs) 限定 Actions 数据库与 Docker 传输。快照绑定源码输入、执行提交、run/attempt、PostgreSQL 身份、角色定义、dump 校验和与业务清单指纹；干净迁移与 SQL 克隆使用 migration 输入身份；Browser 生产与消费使用 browser 身份，额外纳入 Home fixture、快照和本地 Browser 工具，避免本地 Browser 脚本使 SQL 模板失效。损坏、不匹配或非空目标直接失败，不重建、不补 Seed。原生 PostgreSQL 本地验收使用同一共用实现，可以证明独立库恢复、数据完整性及拒绝行为；本机 PG14、Actions Docker PG15、角色跨集群传输及 artifact 网络开销属于不同平台证据，必须分别报告，不能用本地耗时代替真实 CI。

前端每应用一次准备执行 lint、format 与 type-check，逐命令记录结果且不短路；React Doctor 独立诊断。Worker 合同按目标复用准备。四应用的同输入生产构建与 Worker dry-run 在同 runner 复用产物；不同 baseline/candidate、SSR 或测量构建继续隔离。前端质量与 React Doctor 各最多同时运行两个目标，避免短任务一次占满队列。后端按能力组织原生文件并按历史成本分片（当前全量历史输入生成六片：五个 DB、一个 JS；不假设用例有四路并行）；MCP 保留独立一次执行，干净迁移检查及独立数据库保留。

统一核销上传 `ci-coverage-receipt`，领域使用唯一 `ci-<domain>-receipt[-target]`。顶层保留五个准确必需名称：`Validate source documentation`、`Build community`、`Frontend Vitest result`、`Browser or load summary`、`Performance summary`。它们要求统一核销成功，因此其他领域失败也不会被五项绿灯遮蔽。reusable 内部的同名检查带 caller 前缀，不依赖其名称匹配保护。三个外部评审结果与发布权限仍由原有配置决定。

Planner 与 Coverage 的 checkout 仅取策略所需文件，使用 blob 过滤但保留完整提交历史，继续独立核对 merge-base 与双侧变更。

领域实现与原生收据详见[前端指南](FRONTEND.md)和[后端指南](BACKEND.md)。普通独立任务只可复用同 run、同计划、同执行身份且未被新失败替代的成功收据；性能比较保持同 attempt。

## 本地与线上验收

```sh
node --test scripts/ci/pr-plan.test.mjs scripts/ci/graphql-contract.test.mjs
node scripts/ci/pr-plan.mjs create . BASE_SHA HEAD_SHA EXECUTION_SHA /tmp/ci-plan.json BASE_SHA full
```

领域脚本测试、工作流静态检查与文档检查在整体集成后统一进行。历史回放说明启动延迟、准备/缓存冷热和 runner 秒假设。首次完整 CI 才能验证真实平台可执行性与耗时；不能据此声称没有遗漏所有未来变化、每项优化的独立因果或连续稳定达标。现行 SQL 基线继续同机实测，摘要 shadow 不能充当时间基线。

## 当前执行图回放

`pr-dag.mjs` 从当前 YAML 的真实 `needs`、受信目标和后端/浏览器原生分片清单展开 PR 图，记录每个 workflow 的内容摘要。Vitest 直接枚举当前原生清单，缺失历史采用中位成本。回放不执行测试，也不会触发 Actions。

```sh
bun scripts/ci/pr-dag.mjs PLAN.json BACKEND_PLAN.json BROWSER_PLAN.json PREVIOUS_RUN.json DAG.json
python3 scripts/ci/pr-replay.py DAG.json REPLAY.json
```

每个节点保留实测或估计的成本来源；后端有效并行、浏览器与 Vitest 准备、产物传输均是显式模型假设。`pr-replay.py` 的 `schedule` 可以消费该图，核对依赖、领域 `max-parallel`、峰值、runner 秒与模拟排队时间。它不保证 GitHub 的全局排程优先级，不能把历史包络或模拟排队当作真实 CI 收益或计费金额。

Home 初始化次数必须来自公共 `home.observe` 观测：producer 与各 consumer 在恢复前开始 session，持续采集真实 `LiteHome.seed` / `Seed.Home.Prepare.run` 的调用及结果，直到 Playwright、清理和服务退出后结束。`start` / `watch` / `finish` 的完整 ledger 才可签收；缺采样、未关闭或 pending 状态直接拒绝，恢复成功和计划中的零次均不能代替实测计数。
