# 前端 CI 模块

本模块负责应用静态质量、共享 Vitest、生产构建与 Worker dry-run、关键浏览器测试和全栈浏览器分片。PR 是否涉及某领域由统一验证计划决定；进入领域后，没有缩减覆盖证明的范围仍完整执行。公共输入为 `ci-plan` 和 `ci-plan-id`，空输入不表示免检。总体编排和独立核销由统一 PR 入口负责，发布与定时任务保留独立边界。

## 质量与命令收据

[`frontend-linter.yml`](../../.github/workflows/frontend-linter.yml)承担 Core、Workspace、Community、Apply、Landing、Inspire Me 六个目标的质量检查，替代独立 `frontend-typecheck.yml`。每个目标安装一次依赖，由 [`frontend-quality.mjs`](frontend-quality.mjs)执行三项原生 workspace 命令：`lint`、`format:check`、`type-check`。失败不短路，其余命令仍执行；任何非零退出均使目标失败。React Doctor 独立运行并保留诊断、annotation 和 JSON，不写 PR 评论。

[`worker-contract.yml`](../../.github/workflows/worker-contract.yml)以相同执行器分别检查 Route Contract 与 Edge Router；每目标安装一次依赖并执行 `lint`、`type-check`、`test`。此处复用准备，不复用测试结果。

收据包含计划 ID、事件 execution、PR head、实际 checkout revision、run/attempt、目标、原命令名称、退出码和耗时。质量产物名为 `ci-frontend-receipt-<target>`，合同产物为 `ci-route-receipt-<target>`。收据缺失不会被当作通过。

## 构建与 Worker

[`build-apply.yml`](../../.github/workflows/build-apply.yml)、[`build-community.yml`](../../.github/workflows/build-community.yml)、[`build-landing.yml`](../../.github/workflows/build-landing.yml)、[`build-workspace.yml`](../../.github/workflows/build-workspace.yml)在自己的 runner 安装冻结锁文件依赖，以 checkout 的短 SHA 设置 `VITE_GIT_COMMIT_SHA`，调用现有 `build:prod:<app>`。同一 job 随后直接执行 `cf deploy --prebuilt --dry-run`，消费该次产物，不再调用会重新 build 的部署脚本。Apply、Community、Workspace 使用 `--mode production`；Landing 沿用其现有默认模式。运行时、依赖、环境和产物都处于同一个 job，没有跨 SHA 或构建模式的缓存命中判断。

Apply 的图标许可证、Workspace 的生产 Auth 端点测试、Community 的合同检查与真实开发 SSR fixture 检查保留。SSR 与性能专用 Bundle 构建仍是各自独立路径；它们的输入与模式不同，没有并入这次生产产物复用。每个构建输出 `ci-builds-receipt-<app>`，记录 `build` 与 `worker-dry-run`。Press 保留自己的完整构建测试，只输出 `build` 收据。

生产部署 Workflow 保留各自 push/手动确认与凭据边界。当前复用只发生在验证 job 内；生产发布仍按既有脚本重新构建，不消费 PR 产物。Build job 可单独重跑，它自行准备并重建产物，不依赖另一轮 run 的构建 artifact。

## Vitest 与浏览器

[`frontend-vitest.yml`](../../.github/workflows/frontend-vitest.yml)用 [`frontend-vitest-matrix.mjs`](frontend-vitest-matrix.mjs)按成功 dev 历史总成本决定 1–8 片，缺历史则使用仓库实测基线或保守四片。每片独立枚举完整原生清单，以 [`frontend-vitest-report.mjs`](frontend-vitest-report.mjs)平衡文件成本并核销当前实际片数。候选选测与 TestGraph 仍是旁路报告；不能代替全量文件执行。`ci-vitest-receipt`同时携带统一身份、计划和完整核销报告。

[`e2e-scenarios.yml`](../../.github/workflows/e2e-scenarios.yml)保持 `--full-e2e`、四个独立 runner 与每片双 worker。每片消费同一个历史输入，依据当前 `.live.spec.ts` 文件清单生成确定的成本分配；Monitor/Inbox 固定首片，BS2 与 BS3 保留第 2/3 片的角色隔离和恢复验证。历史只是容量观测：缺失、损坏或不是双 worker 时，使用仓库保存的 R25–28 成功双 worker 原生报告文件耗时中位数和 R25–27 固定阶段成本；新的文件取历史中位数，仍全部加入分片。历史来源与降级写入分片计划。模型按两 worker、文件内串行、Monitor 项目优先和原生文件顺序估算片尾，不按文件数量或测试数量均分。每片先生成未分片的 Playwright 原生 inventory，汇总比对所有清单、分配与实际场景键，要求每个场景恰好成功一次，拒绝漏跑、重复、错片、重试与缺报告。[Registry](../../scenarios/registry)中已审阅的 About、Doc、Changelog、Kanban、Post 游客读取通过 `checks.e2e.runtime`声明 Community 服务、home 数据和测试/共享准备源码摘要。声明随原有场景计划传播，分片再独立核验来源摘要和依赖闭包。Community 传递依赖 Auth/Phoenix，home Seed 也要求这三项服务。闭包归组还须通过历史成本比较：最长片与总成本均不劣才采用，避免廉价游客文件独占 runner 挤占全栈容量。当前完整 41 场景的历史模型拒绝将五游客文件独立成片，因此完整场景仍使用四个全栈环境；需要的场景集合形成有利闭包时才省去 Workspace 与该片 Inbox/Search 准备。任一未知/歧义场景、源码摘要变化、生产依赖路径变化、缺少可信变更计划均回退全部四服务与原始数据前置。新增写入、角色或跨应用动作前须重新审阅声明和来源证据，不能仅更新摘要放行。每片仍保留独立数据库和基础迁移，home 数据由原生 Seed 实际准备，运行收据记录服务、前置数据及准备成功事实；没有共享可写数据库。

`browser-timing-history`由成功的四片报告聚合文件耗时，下一轮只用于调度。手动单片、SSR 与 Load 不消费分片归属。原独立关键浏览器 Workflow `e2e.yml`保留 Workspace、Landing 与 Auth P0 的执行；领域选中后全部执行三项目标，避免内部路径过滤再次缩减可信计划的必跑范围，额外生成 `ci-e2e-receipt`；全栈输出 `ci-browser-receipt`。完整覆盖的唯一依据是本次原生清单与报告，历史数量不是覆盖基线。

## 验收和独立重跑

质量 Workflow 支持 dev/main push 和 `workflow_dispatch`；原类型检查独有的 tsconfig、package.json 路径均已被质量入口覆盖。Vitest 保留 push、merge queue、夜间与手动入口。Build 与关键 E2E 保留原 push/手动入口，PR 统一由 reusable workflow 调用。统一入口的 PR、merge queue 和手动验证均使用四片双 worker，独立手动对照与夜间 SSR/Load 保留原单片语义，产物按 e2e/ssr/load 分别命名。GitHub 的失败 job 或整轮重跑继续使用原生机制；失败 job 独立重跑允许复用同一 run、相同提交与文件计划的旧成功片，拒绝其他 run、未来 attempt、计划漂移和旧失败片。每片保留自身 attempt，汇总绑定当前 attempt。

统一集成后运行：

```bash
node --test scripts/ci/frontend-quality.test.mjs scripts/ci/frontend-runtime.test.mjs scripts/ci/frontend-vitest-report.test.mjs scripts/ci/fullstack-workers.test.mjs
```

再与整仓 CI 合同测试、Workflow YAML/actionlint、文档检查一起验收。实际四应用构建/dry-run、浏览器角色/恢复、原生清单核销与最终关键路径必须在同一集成版本的 CI 观察；本指南描述当前工作树实现，不宣称这些运行已经通过。
