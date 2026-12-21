# 复现与原始证据

原 A0 worktree /Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher，HEAD 27025a9753034cdaa73a4b31097c2248b8844998，分支 dude/interaction-async-a0。已核对专属实验 test 库 groupher_groupher_d6af7f10_d6af7f107ce11860_test，复用已有依赖和缓存，两正式窗口串行，未重建数据库。原始结果和实验数据保留，控制器退出且测试监督树已结束。

P4.2 隔离实验新增文件在 scripts/experiments/interaction-a0/p4-2/ 及 backend/api/test/performance/interaction_a0/p4_2/。P0/P1/P3/P4.1 相关冻结文件按完整哈希核对。

历史执行命令如下，现有标签不允许覆盖及重试：

    python3 scripts/experiments/interaction-a0/p4-2/run.py --label p4-2-formal-20261220-01 --freeze --preflight p4-2-preflight-20261220-06
    python3 scripts/experiments/interaction-a0/p4-2/run.py --label p4-2-formal-20261220-01 --preflight p4-2-preflight-20261220-06

实际控制器使用 MIX_ENV=test TEST_REF_ISOLATED=1 A0_P42=1 A0_P42_MODE=formal A0_P42_TARGETS=1 或 64 A0_COST=1，SCENARIO_GRAPHQL_DIR 和 A0_P42_REPORT 指向独立的原工作区文件目录，由 mix test test/performance/interaction_a0/p4_2/sustained_test.exs --include performance 运行。预检仅 A0_P42_MODE=preflight，有限请求，无正式开始标志。

离线完整窗重算及部分窗重算：

    python3 scripts/experiments/interaction-a0/p4-2/summarize.py .playwright/interaction-a0/p4-2-formal-20261220-01
    python3 scripts/experiments/interaction-a0/p4-2-closeout/partial-summary.py .playwright/interaction-a0/p4-2-formal-20261220-01/02-distributed

第二窗缺少 report.json，控制器结束后用项目 test 运行入口执行 scripts/experiments/interaction-a0/p4-2-closeout/partial-readback.exs，MIX_ENV=test TEST_REF_ISOLATED=1 A0_P42_PARTIAL 指向 02-distributed 原始目录。该脚本检查 target 归属并仅从数据库读取，不启动任何实验消费者或写入进度，不计入正式窗口成本或恢复时间。

原始日志及请求、采样、可见性和完整窗 reconciliation 大型数据保存在 .playwright/interaction-a0/p4-2-formal-20261220-01/{01-hotspot,02-distributed}/。第二窗 partial-events.ndjson、partial-readback.json 为停止后的只读证据。预检 p4-2-preflight-20261220-01 至 -06 各有独立日志，包括三个早期无计时实现失败，不与正式样本混算。

完整文件索引、SHA256 及预检结果见 [manifest](evidence/manifest.json)。本轮两次正式开始标志存在，未启动第三窗，P4.3、P5 或 A1 未执行。
