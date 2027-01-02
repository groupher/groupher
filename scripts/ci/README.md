# CI 验证编排

PR 的唯一执行入口是 [`pr-verification.yml`](../../.github/workflows/pr-verification.yml)。领域工作流通过 `workflow_call` 接入，保留各自的 `push`、手动、夜间及发布边界。PR 调用不传部署密钥，不修改分支保护。`merge_group` 与入口手动重跑使用全量范围。

## 可信计划

入口从事件固定的 base SHA 提取 [`pr-plan.mjs`](pr-plan.mjs)，按累计 `merge-base(base, head) → head` 计算变更，记录重命名两侧、删除、head、实际合成提交及 tree。领域拿到 `ci-plan` 与 `ci-plan-id`，空输入表示原生全量。共享工具链、工作流与未知路径回退全量。已登记的应用与公共源按领域闭包选择：后端运行时不重复验证不消费其源码的前端构建；前端运行时不触发API发布镜像。独立应用只构建本应用，Core公共源覆盖四个前端应用，Press单独构建。API镜像只按Docker实际COPY（含`backend/api/scripts/production_seed.sh`）与Dockerfile/.dockerignore输入选择。Docker COPY边界与已审计快照不一致时，基线策略自动撤销免检并全量执行，直到受信策略更新。Core公共源因后端凭据测试直接消费生成GraphQL操作，仍保留后端跨语言验证。文档、原生独立测试及明确工具目录保留各自领域；后端与 Vitest 的领域内部仍保留全量原生文件，不把 TestGraph 候选当成减免证据。

首次上线时 base 没有新版 planner，入口固定全域执行，并检查没有任何免检。策略随 PR 修改时也全量。新策略只有进入受信基线后才能授权后续 PR 的免检。GraphQL 文档与生成类型检查始终保留；SDL 生成和预算 replay 在完整契约输入或未知输入下执行。GraphQL 的三个执行能力独立准备，不设置全局重型 Prepare 屏障。

执行前计划上传为 `ci-plan`。独立核销再次从相同受信基线计算计划，逐字核对，不能使用候选收据重新解释计划。策略缺失、身份漂移、缺失/重复执行收据、失败、取消与未经证明的 skip 都失败；只有基线策略的 `proven-unrelated-input` 可以不涉及。原生文件/场景覆盖由各领域内部核销，统一核销再验证该领域实际执行的命令、文件/分片收据及版本身份。

## 调度及产物

计划之后每个领域直接启动；长链不等候静态检查。reusable 的并发 group 使用静态领域前缀，避免 `github.workflow` 在调用时指向同一 caller 导致跨领域取消。GitHub 不保证 matrix 声明顺序就是全局优先级，历史调度模拟不能当作线上保证。

前端每应用一次准备执行 lint、format 与 type-check，逐命令记录结果且不短路；React Doctor 独立诊断。Worker 合同按目标复用准备。四应用的同输入生产构建与 Worker dry-run 在同 runner 复用产物；不同 baseline/candidate、SSR 或测量构建继续隔离。后端按能力组织原生文件并按历史成本分片；MCP 保留独立一次执行，干净迁移检查及独立数据库保留。

统一核销上传 `ci-coverage-receipt`，领域使用唯一 `ci-<domain>-receipt[-target]`。顶层保留五个准确必需名称：`Validate source documentation`、`Build community`、`Frontend Vitest result`、`Browser or load summary`、`Performance summary`。它们要求统一核销成功，因此其他领域失败也不会被五项绿灯遮蔽。reusable 内部的同名检查带 caller 前缀，不依赖其名称匹配保护。三个外部评审结果与发布权限仍由原有配置决定。

领域实现与原生收据详见[前端指南](FRONTEND.md)和[后端指南](BACKEND.md)。普通独立任务只可复用同 run、同计划、同执行身份且未被新失败替代的成功收据；性能比较保持同 attempt。

## 本地与线上验收

```sh
node --test scripts/ci/pr-plan.test.mjs scripts/ci/graphql-contract.test.mjs
node scripts/ci/pr-plan.mjs create . BASE_SHA HEAD_SHA EXECUTION_SHA /tmp/ci-plan.json BASE_SHA full
```

领域脚本测试、工作流静态检查与文档检查在整体集成后统一进行。历史回放说明启动延迟、准备/缓存冷热和 runner 秒假设。首次完整 CI 才能验证真实平台可执行性与耗时；不能据此声称没有遗漏所有未来变化、每项优化的独立因果或连续稳定达标。现行 SQL 基线继续同机实测，摘要 shadow 不能充当时间基线。
