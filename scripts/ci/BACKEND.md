# 后端 CI 能力与覆盖核销

状态：`in-progress`。当前工作树已实现，等待统一集成检查与一次 CI 验收。

[backend-tests.yml](../../.github/workflows/backend-tests.yml) 的 PR 调用由统一验证入口负责；dev/main push、手动调用仍执行完整后端范围。`ci-plan` 和 `ci-plan-id` 连接外层计划身份，空输入仍执行全量。依赖预热不再阻塞 Validate、Seed/Workspace、MCP、Search。

## 原生范围与环境

[backend-plan.mjs](backend-plan.mjs) 按 Mix 的三个原生 `test_paths` 和当前 `test_load_filters` 枚举完整测试输入，保留 `interaction_a0` 互斥实验快照的原生排除。配置漂移、空清单直接失败。各片在目标 Elixir 版本用 `Mix.Project` / `Mix.Utils.extract_files` 重新读取真实加载合同，与计划逐文件比对。三个 `test_helper.exs` 仍由原生 `mix test` 加载，开发 Seed 的两个 helper 都复用主 helper。TestGraph 的宏、动态调用与历史 Batch 漏选尚无完整证明，因此当前后端不启用影响选测，修改过的测试始终包含在全量清单。

规划最多八个能力片。按已完成主干执行的逐文件累计用例耗时估算 JavaScript 与 DB 配额，再在各能力内以 LPT 分配文件；首次启动使用 [R25–R27 历史种子](backend-history.json) 的逐文件累计用例耗时中位数，元数据保留各轮 run/SHA；缺失记录时明确采用源码长度回退。四个已观察热点尽量分配不同片，避免盲目合并尾部。缓存只影响调度，不影响清单、断言或通过状态。首次 CI 不应把源码长度估算报告为实测历史。

跨语言能力保守包含 Production Seed、开发 Seed、进程调用、动态加载测试脚本及显式 JS 工具链引用。共享 helper 或应用源码中出现外部运行时调用时，全部片扩大为 JS 能力。其余片不安装 pnpm workspace。所有片当前仍需 PostgreSQL：`test_helper.exs` 无条件启动 Repo/Sandbox，未把这些测试虚报为无 DB 的纯 BEAM。

MCP 工具测试、构建和生成合同独立执行一次；Phoenix 导出合同使用 Validate 已准备的应用。Search cutover 保留专用数据库、原有两项真实断言。Seed 并发和 Workspace 浏览器访问保留各自独立数据库。每个原生片使用 `groupher_ci_<能力>_<编号>`，不共享可写库。

## 执行与证据

[backend-execute.mjs](backend-execute.mjs) 将原生文件清单传给 Mix，保留 `--exclude skip_ci --max-cases 8 --max-failures 1`，不调整原超时、不改 100/99/1 数据规模、dispatch 或恢复行为。文件分片代替 Mix 的固定哈希分片；Assets/AsyncPublication 与 MixedInteraction/Press 的分配由同一成本入口负责。

每片上传 `backend-events.jsonl` 中的实际声明来源、模块、测试名、状态、逐例耗时和事件时间，以及 `backend-execution.json` 的开始/结束与原生退出码。失败或取消时仍尝试上传已产生的证据。`backend-phases.jsonl` 记录 JS 安装、缓存恢复、应用编译、PostgreSQL 镜像/启动/就绪；GitHub 的工具链安装和缓存 step 耗时仍以原生 job step 记录为准。`backend-business.jsonl` 记录 AsyncPublication 的真实 100 目标夹具、命令、dispatch、99 项失败隔离与 1 项恢复，Assets 的 101 目标夹具与 usages，MixedInteraction 的夹具/投影/逐 intent 消费，Press 的夹具，以及四个文件的每项测试边界。异常仍按原 stack 抛出，ExUnit 原生报告负责断言详情；业务计时不替代断言。

[backend-reconcile.mjs](backend-reconcile.mjs) 独立核对计划提交、片身份、全量文件、完整 suite、用例身份、失败、缺失与重复。公开编译 tracer 证明每个请求文件实际加载，独立 ExUnit formatter 用 `module_finished` 采集执行声明，跳过/排除项用其对应公开回调补齐。声明集合与实际结果集合严格一致；外部脚本定义或运行时生成的合法测试保留其真实来源，不假定 formatter 的文件名等于请求文件。没有第二次 Mix 运行，也不调用私有模块接口。缺文件、错提交、缺片、测试失败或任何独立能力失败均不能签收。输出 `ci-backend-receipt`，历史成本只在成功的 dev/main push 发布。逐文件耗时为用例时间之和，并发时不能当作墙钟。同 run、同计划、同提交的独立成功分片可跨 attempt 复用；核销每片最高 attempt，不能用旧成功覆盖新失败。

## SQL 同机比较与迁移模板

[scenario-performance.yml](../../.github/workflows/scenario-performance.yml) 仍在同一 runner 对 baseline/candidate 实测，两侧独立编译、独立数据库，SQL shadow 缓存不参与正式门禁或时间基线。

[backend-sql-template.mjs](backend-sql-template.mjs) 仅在 baseline 刚完成迁移、尚未开始任何测量时比较双方 `priv/lib/config/scripts`、Mix 锁与配置、工具链和 PostgreSQL 输入。完全匹配才在同一容器用原生 `createdb --template` 克隆到候选独立数据库。候选仍执行原生 create/migrate 确认迁移状态；输入不匹配则独立迁移；真实复制、权限或连接错误直接阻止测量，避免掩盖数据库问题。没有跨运行复用、写库共享、业务 fixture 共享，也不复用已测量过的库。Validate 的全新迁移检查独立保留。

## 统一验证入口

最终集成版本一次执行以下检查，由主会话协调，不分轮试推：

```sh
node --test scripts/ci/backend-architecture.test.mjs scripts/ci/backend-native.test.mjs scripts/ci/prepare-backend.test.mjs scripts/testgraph/ci.test.mjs scripts/testgraph/backend-probe.test.mjs scripts/scenarios/sql-ci.test.mjs
```

还需 workflow YAML/actionlint、实际原生 manifest 与成本回放，以及一次完整 CI 的分片覆盖、失败恢复、SQL 两侧测量和发布 TLS 互通验证。单次 CI 不足以证明长期稳定达标或未执行范围的净收益。
