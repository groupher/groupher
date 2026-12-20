# 复现与证据

本轮在已登记的 A0 和 G0-sql checkout 下执行。正式运行使用单独的 round2-20261220-01 标签，旧实验源码、冻结预算和证据不覆盖。完整源码快照和冻结合同见主 checkout 的 .playwright/interaction-a0/core-architecture/round2-20261220-01/。

P0 定向合同使用各自 checkout 的隔离 test 数据库，运行环境为 MIX_ENV=test、TEST_REF_ISOLATED=1，A0_GROUP 分别为 g4 和 g0-sql，SCENARIO_GRAPHQL_DIR 指向各自的 .playwright/interaction-a0/graphql，D12_CORRECTNESS_REPORT 指向独立新文件。

    mix test test/performance/interaction_a0/core_architecture/contract_test.exs --include performance

P0 小样本使用 core-architecture/run-window.py 的 --pilot、--checkout queries、--verify-bulk。A 使用 --group g4 --variant fact_fused，S 使用 --group g0-sql --variant original。原始结果位置及哈希见 [P0 证据](evidence/p0-validation.json)。

正式矩阵冻结及执行入口（需新标签、已完成 P0 证据和独占实验时段）：

    python3 scripts/experiments/interaction-a0/core-architecture/run-matrix.py --tag round2-20261220-01 --freeze
    python3 scripts/experiments/interaction-a0/core-architecture/run-matrix.py --tag round2-20261220-01

以上为本轮历史执行命令，现有标签禁止覆盖或重新运行。controller 按冻结顺序单窗运行，记录实际开始标志和每窗状态。

只读离线重算：

    python3 scripts/experiments/interaction-a0/core-architecture/summarize.py .playwright/interaction-a0/core-architecture/round2-20261220-01

逐窗 manifest、GraphQL 文档、测试源码、数据库操作日志、runner.log、report.ndjson、原始 attempt 数据均位于各 checkout 的 .playwright/interaction-a0/core-architecture/core-round2-20261220-01-XX-场景-组/。

本轮结果限定为当前两组的应用内 GraphQL 性能。实际发布时间到用户可见时间没有可靠逐事件样本，相关百分位列为缺测，不能以待办年龄或排空时间代替。

完整离线复核使用 scripts/experiments/interaction-a0/p1-closeout/recompute.py，输出 evidence/p1-offline-closeout.json，旧 summary.json 保留。该脚本不调用数据库或运行窗口。
