# 复验复现与证据索引

HEAD 27025a9753034cdaa73a4b31097c2248b8844998，原 A0 隔离 checkout，分支 dude/interaction-async-a0。使用该 checkout 已登记 test 数据库 groupher_groupher_d6af7f10_d6af7f107ce11860_test，未重建或清理旧实验数据库。新版本队列及目标 scope 与旧未完成工作隔离。

新增实验代码在 scripts/experiments/interaction-a0/p4-2-revision/，测试在 backend/api/test/performance/interaction_a0/p4_2_revision/。冻结合同、源码快照与实际运行全部保存在 .playwright/interaction-a0/p4-2-revision-formal-20261220-01/。以下为历史命令，禁止在既有标签重复正式计时：

    python3 scripts/experiments/interaction-a0/p4-2-revision/run.py --label p4-2-revision-formal-20261220-01 --freeze --preflight p4-2-revision-preflight-dist-02 --hot-preflight p4-2-revision-preflight-hot-02
    python3 scripts/experiments/interaction-a0/p4-2-revision/run.py --label p4-2-revision-formal-20261220-01 --preflight p4-2-revision-preflight-dist-02 --hot-preflight p4-2-revision-preflight-hot-02

控制器使用 MIX_ENV=test TEST_REF_ISOLATED=1 A0_P42=1 A0_P42_MODE=formal A0_P42_TARGETS=1 或 64 A0_COST=1、唯一 A0_P42R_SCOPE，以及完整 GraphQL 文档目录和证据输出目录。调用 mix test test/performance/interaction_a0/p4_2_revision/sustained_test.exs --include performance。两正式用例均 1 passed，conflict 定向用例在正式环境跳过。包含夹具、300 秒输入、自动排空和事后全量读回分别耗时 429.5 和 427.3 秒。

离线核算命令不会启动测试：

    python3 scripts/experiments/interaction-a0/p4-2-revision/summarize.py .playwright/interaction-a0/p4-2-revision-formal-20261220-01

预检使用 A0_P42_MODE=preflight，各自独立队列 scope 和证据目录。首个分散预检保留环境变量 API 的失败日志，后续分散和热点均 2/2 通过。最后热点预检补充原确认重放、无变化操作、前台事务回滚及旧 scope 的只读核对。正式计时仅在冻结之后开始。

- [冻结合同](evidence/frozen-contract.json)
- [控制器最终状态](evidence/state.json)
- [离线完整汇总](evidence/offline-summary.json)
- [热点原始测试日志](evidence/01-hotspot.log)、[分散原始测试日志](evidence/02-distributed.log)
- [热点批量 SQL](evidence/hotspot-preflight-warm-cost.json)、[分散批量 SQL](evidence/distributed-preflight-warm-cost.json)
- [分散公平领取及陈旧快照](evidence/distributed-preflight-fault-rollback.json)、[热点冲突与前台合同](evidence/hotspot-preflight-conflict.json)
- [原始文件与冻结源码 SHA256](evidence/manifest.json)

两窗口原始请求 lane 文件、baseline、formal-start、samples、visibility、reconciled 及 report 都在该正式目录的 01-hotspot、02-distributed 下。非计时预检保留各自独立目录。旧 P4.2 及前序所有冻结文件不修改。

实际新增正式窗口 2 个，无第三窗或额外压力试跑。
