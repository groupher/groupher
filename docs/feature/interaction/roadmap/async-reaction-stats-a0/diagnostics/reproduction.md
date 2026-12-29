# 复现与证据索引

## 环境与版本

主 worktree：`/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher`，分支 `dude/interaction-async-a0`，HEAD `27025a9753034cdaa73a4b31097c2248b8844998`。

G0-sql：`/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher`，HEAD `b5735d3480f34c03f8edbb059f00a01a2c96c2e1`。未新建或切换 checkout，未操作共享 Dev Hub/开发库。各 checkout 的独立 test 数据库归属见[evidence/preflight.json](evidence/preflight.json)。

冻结源码为 [runtime-freeze-v2](evidence/runtime-freeze-v2.json) 的 13 个文件，两侧一致。新代码位于 `scripts/experiments/interaction-a0/diagnostics/` 和 `backend/api/test/performance/interaction_a0/diagnostics/`。每次详细诊断有源码快照，正式窗口 manifest 记录全部运行源码及 GraphQL 文档哈希；HEAD 不能单独代表未提交实验版本。

## 正式窗口

只完成六组 × c24 × 64 目标分散 × 三轮，共 18 窗。每窗 fresh 独立数据库、32000 intents、64 预热、30 秒有效输入，前台池 20、后台池 2、notifier 1。固定 legacy Bearer 真实认证校验和 GraphQL 选集，以 Plug 执行，无真实网络监听。每用户请求事实与 Receipt 对账，保留窗口后尾部和失败结果。闭环并发不是固定到达率实验。

控制器和历史范围调整：`.playwright/interaction-a0/diagnostics/cohort-v2/`。原始结果目录由[矩阵证据](evidence/paired-matrix-current.json)各行 directory 指定；A/A-query 在 G0-sql checkout，其余在主 checkout。文件包括 manifest.json、report.ndjson、summary.json、runner.log 和数据库重建日志。不要覆盖现有 label。

历史运行入口为 `run-window.py`（单窗）与 `run-paired.py`（登记矩阵），实际参数以各 manifest 和 cohort 冻结 runner 为准。本次收尾只离线验证，**不会重新启动控制器或数据库实验**。未来复现需新的独立 label、相同冻结源码及独占测试时段，数据库生命周期仅通过公开 Dev Hub test 入口。

## 离线核验命令

```sh
python3 scripts/experiments/interaction-a0/diagnostics/summarize-paired.py --require-complete
python3 scripts/experiments/interaction-a0/diagnostics/analyze-timeline.py
python3 scripts/experiments/interaction-a0/diagnostics/verify-closeout.py
```

两命令只重新生成派生结果，不运行数据库实验。独立收尾核验另外逐请求重算 18 窗吞吐和 p50/p95/p99，核对 486 份旧矩阵文件、89 份原有产物和起始源码/报告哈希，结果见[independent-closeout-verification](evidence/independent-closeout-verification.json)。

## 详细审计索引

- SQL：d12-sql-audit-g1-r1、d12-sql-audit-g0sql-r1、d12-sql-audit-fused-r2；标准化 SQL、调用栈及分类见 [sql-ledger](evidence/sql-ledger.json)。
- 时间线：d12-timeline-g1-r1、d12-timeline-g0sql-r1；480 请求、14 组，58 计划见 [sql-plans](evidence/sql-plans.json)。
- 锁：d12-locks-g1-r3、d12-locks-g0sql-r1；测试源码及测量限制见[事务和锁](D2-transaction-and-locks.md)。
- 正确性：d12-correctness-r1、d12-read-contract-g1-r1、d12-candidate-isolation-r2，原始日志和哈希见[正确性核验](evidence/candidate-correctness-verification.json)。
- 失败保留：fused-r1 编译失败、bulk pilot 首轮预热快照错误、locks-g1-r1/r2 测试假设/解码错误、candidate-isolation-r1 可重试冲突，及五个正式后台超时窗口，均未删除或替换。

旧实验 16000 intents 与新 32000、窗口外 bulk 校验不同，可能改变缓存、表规模、计划和维护任务。新数据不能直接替代原 162 窗，也不能回推历史缓存根因。正常压力未启用详细调用追踪，详细归因测量有采样扰动，二者分开解释。


## 文档与静态检查限制

收尾的文档覆盖、Markdown 链接及标准状态检查通过。`pnpm docs:check` 的后续 ArticleBinding 命名门禁在 `locks_test.exs:108` 将 PostgreSQL 系统视图 `pg_locks.relation` 字段误判为旧关系术语，组合命令退出 1。本轮未改动已验收实验代码或扩大门禁修复范围；剩余 resolver、业务返回形状及 Command 身份检查单独执行。此问题不改变实验结果或证据哈希。

剩余三项检查已单独通过：resolver 边界（98 文件、0 finding）、business-return-shape、command-identity。`git diff --check` 通过。
