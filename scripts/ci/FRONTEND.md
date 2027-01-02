# 前端 CI 模块

本模块负责应用静态质量、共享 Vitest、生产构建与 Worker dry-run、关键浏览器测试和全栈浏览器分片。PR 是否涉及某领域由统一验证计划决定；进入领域后，没有缩减覆盖证明的范围仍完整执行。公共输入为 `ci-plan` 和 `ci-plan-id`，空输入不表示免检。总体编排和独立核销由统一 PR 入口负责，发布与定时任务保留独立边界。

## 质量与命令收据

[`frontend-linter.yml`](../../.github/workflows/frontend-linter.yml)承担 Core、Workspace、Community、Apply、Landing、Inspire Me 六个可选目标的质量检查；受信计划的 `targets.frontend` 和 `targets.reactDoctor` 分别决定执行目标，替代独立 `frontend-typecheck.yml`。每个目标安装一次依赖，由 [`frontend-quality.mjs`](frontend-quality.mjs)执行三项原生 workspace 命令：`lint`、`format:check`、`type-check`。失败不短路，其余命令仍执行；任何非零退出均使目标失败。React Doctor 独立运行并保留诊断、annotation 和 JSON，不写 PR 评论。

[`worker-contract.yml`](../../.github/workflows/worker-contract.yml)以相同执行器分别检查 Route Contract 与 Edge Router；每目标安装一次依赖并执行 `lint`、`type-check`、`test`。此处复用准备，不复用测试结果。

收据包含计划 ID、事件 execution、PR head、实际 checkout revision、run/attempt、目标、原命令名称、退出码和耗时。质量产物名为 `ci-frontend-receipt-<target>`，合同产物为 `ci-route-receipt-<target>`。收据缺失不会被当作通过。

## 构建与 Worker

[`build-apply.yml`](../../.github/workflows/build-apply.yml)、[`build-community.yml`](../../.github/workflows/build-community.yml)、[`build-landing.yml`](../../.github/workflows/build-landing.yml)、[`build-workspace.yml`](../../.github/workflows/build-workspace.yml)在自己的 runner 安装冻结锁文件依赖，以 checkout 的短 SHA 设置 `VITE_GIT_COMMIT_SHA`，调用现有 `build:prod:<app>`。同一 job 随后直接执行 `cf deploy --prebuilt --dry-run`，消费该次产物，不再调用会重新 build 的部署脚本。Apply、Community、Workspace 使用 `--mode production`；Landing 沿用其现有默认模式。运行时、依赖、环境和产物都处于同一个 job，没有跨 SHA 或构建模式的缓存命中判断。

Apply 的图标许可证、Workspace 的生产 Auth 端点测试、Community 的合同检查与真实开发 SSR fixture 检查保留。SSR 与性能专用 Bundle 构建仍是各自独立路径；它们的输入与模式不同，没有并入这次生产产物复用。每个构建输出 `ci-builds-receipt-<app>`，记录 `build` 与 `worker-dry-run`。Press 保留自己的完整构建测试，只输出 `build` 收据。

生产部署 Workflow 保留各自 push/手动确认与凭据边界。当前复用只发生在验证 job 内；生产发布仍按既有脚本重新构建，不消费 PR 产物。Build job 可单独重跑，它自行准备并重建产物，不依赖另一轮 run 的构建 artifact。

## Vitest 与浏览器

[`frontend-vitest.yml`](../../.github/workflows/frontend-vitest.yml)用 [`frontend-vitest-matrix.mjs`](frontend-vitest-matrix.mjs)按成功 dev 历史总成本决定 1–2 片，按双 worker 总执行成本折算并保留每片 120 秒执行预算；缺历史使用一片保守执行。每片独立枚举完整原生清单，以 [`frontend-vitest-report.mjs`](frontend-vitest-report.mjs)平衡文件成本并核销当前实际片数。受信 Planner 对独立新增/修改测试签发精确列表，对应用 `src` 生产源码使用双侧静态消费者超集；共享 Core、配置及证据不足仍全量。未知模块、动态入口和文件读取的全部测试消费者始终必跑。原生枚举先确认每个目标存在，分片核销拒绝漏跑、重复和失败。TestGraph 保留全量路径旁路报告，不自行授权免检。`ci-vitest-receipt`同时携带统一身份、计划和完整核销报告。

[`frontend-impact.mjs`](frontend-impact.mjs)对 Git 未跟踪的 GraphQL 生成物建立有限生成节点：仅支持经摘要审阅的 `codegen.ts` client preset，输出白名单为 shared/monitor 的 `index.ts`、`gql.ts`、`graphql.ts` 及 `enums.ts`。Planner 不执行 PR 配置，也不读取工作区生成物；它从 base/execution Git 对象读取 SDL、显式文档及 SDK glob 实际清单、生成配置、包清单、冻结锁文件和格式配置，把输出连接到这些正式输入。双侧输入摘要必须相同；配置未知、工具链不符、输入缺失或变化、输出已入 Git 都回退全量。只消解这些可证明的输出导入，其余未知消费者继续必跑。收据的 `generatedModules` 记录合同摘要、输入摘要、输入及输出清单，生成合同更新需要同时更新白名单审阅和防回退测试。应用源码自身若属于 codegen 文档输入，也不能套用普通局部选测。

[`e2e-scenarios.yml`](../../.github/workflows/e2e-scenarios.yml)保持 `--full-e2e` 与每片双 worker。layout 一次生成完整场景计划和成本分片并上传同 run 产物，每片只消费这份计划。容量比较 2、3、4 片，在 240 秒领域模型预算内选 runner 总成本最低的方案；没有达标候选则选最短尾部。每片准备成本默认假设 60 秒，计划明确记录估计和所有候选，不能当作线上承诺。Monitor/Inbox 固定首片，BS2 固定第 2 片，BS3 固定第 3 片；两片时 BS3 与 BS2 在第 2 片串行，模型计入合并的额外阶段成本。历史只是容量观测：缺失、损坏或不是双 worker 时，使用仓库保存的 R25–28 成功双 worker 原生报告文件耗时中位数和 R25–27 固定阶段成本；新的文件取历史中位数，仍全部加入分片。历史来源与降级写入分片计划。模型按两 worker、文件内串行、Monitor 项目优先和原生文件顺序估算片尾，不按文件数量或测试数量均分。每片先生成未分片的 Playwright 原生 inventory，汇总比对所有清单、分配与实际场景键，要求每个场景恰好成功一次，拒绝漏跑、重复、错片、重试与缺报告。[Registry](../../scenarios/registry)中已审阅的 About、Doc、Changelog、Kanban、Post 游客读取通过 `checks.e2e.runtime`声明 Community 服务、home 数据和测试/共享准备源码摘要。声明随原有场景计划传播，分片再独立核验来源摘要和依赖闭包。Community 传递依赖 Auth/Phoenix，home Seed 也要求这三项服务。闭包归组还须通过历史成本比较：最长片与总成本均不劣才采用，避免廉价游客文件独占 runner 挤占全栈容量。完整场景按容量模型选择环境数量；需要的场景集合形成有利闭包时才省去 Workspace 与该片 Inbox/Search 准备。任一未知/歧义场景、源码摘要变化、生产依赖路径变化、缺少可信变更计划均回退全部四服务与原始数据前置。新增写入、角色或跨应用动作前须重新审阅声明和来源证据，不能仅更新摘要放行。每片仍保留独立数据库和基础迁移，home 数据由原生 Seed 实际准备，运行收据记录服务、前置数据及准备成功事实；没有共享可写数据库。

`browser-timing-history`由成功的实际分片报告聚合文件耗时，下一轮只用于调度。手动单片、SSR 与 Load 不消费分片归属。原独立关键浏览器 Workflow `e2e.yml`保留 Workspace、Landing 与 Auth P0 的执行；按 `targets.e2e` 精确执行，空计划的独立运行保留三个入口，额外生成 `ci-e2e-receipt`；全栈输出 `ci-browser-receipt`。完整覆盖的唯一依据是本次原生清单与报告，历史数量不是覆盖基线。

## 增量状态和同轮编译

所有应用继承 `core/tsconfig.app.json` 的 incremental。`typecheck.mjs` 使用 Bun check `--incremental`，移除了强制重检；quality 保存每目标的 `*.bun-check.tsbuildinfo`（文件头为 `bun check`，不是 TypeScript tsc 的 JSON 状态），缓存键包含 Bun、锁文件和全部 tsconfig，恢复后仍由编译器核对源码与依赖。Vite 生产打包独立执行，不能把类型检查缓存当成构建产物。本地以独立 fixture 核验 cold 创建状态、warm 状态 SHA 不变、依赖类型变化使检查失败且状态 SHA 更新、修复后恢复成功。

生成资源按实际入口区分：Widget 只有 Landing 的 `prepare:widget` 生产一次，其他三个应用构建不调用它；Wallpaper 指定应用参数时只验证并复制 canonical 素材，不执行图片编码；应用构建使用 `sync-iconhub --clean` 清理当前应用旧分发目录，React Icons 的 Vite 插件只转换模块引用，不重新生成完整目录或执行 SVGO。完整 IconHub 生成器另以内容摘要复用不可变缓存。这些不同应用的目的目录复制不作为相同输入重复计算，生产构建与 prebuilt Worker dry-run 仍只构建一次。

Browser 的 `shared-compiled` 输入消费统一入口唯一 producer 的 `backend-compiled-dev`。独立运行由本域调用同一个 dev producer。归档只含 dev 编译与依赖；消费者仍执行 run、execution、非未来 producer attempt 的清单验证和 Mix 增量检查。每片保持独立数据库，没有共享可写业务库。

前端测试删减的逐项依据及现有场景对照见[测试覆盖取舍](FRONTEND_TEST_COVERAGE.md)。纯静态断言可删除；真实权限、身份、失败恢复、异步加载、算法和协议边界不得因表面上有同名 E2E 而删除。

## 验收和独立重跑

质量 Workflow 支持 dev/main push 和 `workflow_dispatch`；原类型检查独有的 tsconfig、package.json 路径均已被质量入口覆盖。Vitest 保留 push、merge queue、夜间与手动入口。Build 与关键 E2E 保留原 push/手动入口，PR 统一由 reusable workflow 调用。统一入口的 PR、merge queue 和手动验证使用成本决策的 2–4 片双 worker，独立手动对照与夜间 SSR/Load 保留原单片语义，产物按 e2e/ssr/load 分别命名。GitHub 的失败 job 或整轮重跑继续使用原生机制；失败 job 独立重跑允许复用同一 run、相同提交与文件计划的旧成功片，拒绝其他 run、未来 attempt、计划漂移和旧失败片。每片保留自身 attempt，汇总绑定当前 attempt。

统一集成后运行：

```bash
node --test scripts/ci/frontend-quality.test.mjs scripts/ci/frontend-runtime.test.mjs scripts/ci/frontend-vitest-report.test.mjs scripts/ci/fullstack-workers.test.mjs
```

再与整仓 CI 合同测试、Workflow YAML/actionlint、文档检查一起验收。实际四应用构建/dry-run、浏览器角色/恢复、原生清单核销与最终关键路径必须在同一集成版本的 CI 观察；本指南描述当前工作树实现，不宣称这些运行已经通过。
