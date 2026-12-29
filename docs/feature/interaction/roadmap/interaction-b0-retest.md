# Interaction B0 原始负载复测

2026-12-26，MEH-11 在本地隔离环境复测 [跨计划 B0](../../../migrations/interaction-search-eventhub.md#b0-复测)。固定输入、混合热点和两组短停机通过。开放输入持续积压，正常追平失败，实际重启后结清并通过对账。该记录保留隐式订阅和原索引成本，供 E0.A 与 Subs S1.1 使用。B2 需在同一新基线上单独比较清理前后，生产容量与发布验收待定。

## 版本与测量边界

固定 `e8d375fb03a5929ff3dbd486542618bd6b483332`，工作树干净。每次报告的 checkout 与 candidate SHA 一致。[S2Revision](../../../../backend/api/test/performance/support/s2_revision.exs)检查相对 `d8ad32702` 的 14 个生产差异文件，编译 HEAD 源码并核对已加载 BEAM 的 MD5。逐份复核 14 个模块的源码 SHA256。历史 [S2 记录](interaction-s2-consumption.md)保留原始窗口，固定、开放、热点候选为 `2386abfff7d7aa86dc4ae343f5e9eaf0c726e762`，停机记录为 `987075057617b20208370a6d7b9d2f5782b5b8ab`。

[原生负载](../../../../backend/api/test/performance/interaction_a8/runtime_load_test.exs)通过 GraphQL 写入，Oban 调度实际消费者，缓存清除由本地 Plug 返回成功。每窗重建专属 dev 库，test 启动池 2，负载在 dev 前台 12、后台 2。dev/test 各 909 项迁移，待执行及未知版本均为 0。每窗一组，seed 0，24 名操作者、64 篇 Post，分散窗口用全员，混合热点用 12 人，停机用 4 人。无独立预热窗口，系统和数据库缓存冷热未控制。

`e69a450b5` 修正分散窗口计时。固定 lane 跳过过期时隙，截止后不再等待下一时隙。单调时钟覆盖完整窗口及在途写入，排空从写入结束起算，读探针和锁观察收尾不延迟起点。历史吞吐分母和排空耗时仅供参考。混合热点仍在读探针和哨兵结束后计排空。

## 实测结果

| 窗口      | 实测时长 |  确认 | 有效变化/s | 峰值待办 |       正常排空 | ExUnit |
| --------- | -------: | ----: | ---------: | -------: | -------------: | ------ |
| 固定 50/s | 300.078s | 14997 |     49.977 |      424 |          416ms | 3/3    |
| 开放      | 300.293s | 83738 |    278.854 |    54845 | 30.218s 未结清 | 2/3    |
| 混合热点  |  30.536s |  5938 |    194.459 |      589 |          677ms | 3/3    |

三窗发起数均等于确认数，写读错误、死锁和最终计数差异均为 0。固定计划 15000，漏发 3，排空在 10s 预算内。开放唯一失败为正常追平断言。保留原库后重启独立 VM，停发新流量，启动时剩余 5066 条 Notification。7.876s 后待办清零，来源仍为 83738，Analysis 缺失和计数差异均为 0，恢复 3/3。重启时的剩余量受进程切换期间消费影响，不能与停写时积压直接相减。

| 窗口 | 请求 p95 / p99      | 读 p95 / p99        | 读样本及间隔     | 前台 SQL | 后台 SQL |
| ---- | ------------------- | ------------------- | ---------------- | -------: | -------: |
| 固定 | 236.234 / 358.339ms | 253.546 / 410.187ms | 927，258～1394ms |   260020 |   532281 |
| 开放 | 280.375 / 388.883ms | 419.884 / 477.204ms | 547，319～1439ms |  1352366 |   165481 |
| 热点 | 186.292 / 350.105ms | 354.874 / 724.793ms | 69，300～711ms   |   254625 |    40786 |

| 窗口 | 前台每次确认 SQL / query / queue | 后台每次确认 SQL / query / queue | 采样 Lock / LWLock |
| ---- | -------------------------------- | -------------------------------- | ------------------ |
| 固定 | 17.338 / 41.999ms / 8.400ms      | 35.492 / 14.940ms / 9.464ms      | 7 / 23             |
| 开放 | 16.150 / 33.742ms / 44.080ms     | 1.976 / 6.158ms / 11.265ms       | 69 / 238           |
| 热点 | 42.881 / 49.623ms / 6.757ms      | 6.869 / 7.929ms / 13.985ms       | 未采集             |

SQL 来自应用遥测，query 和 queue 是各连接累计查询和等待时间，含观测开销。开放窗口未完成全部消费，单位后台成本不代表完整交付。锁为活跃连接采样，固定 1773 次、开放 1635 次，不能推算等待总时长。未采集 WAL 字节、逐语句执行计划和完整锁等待。

## 积压与可见性

读探针每轮结束后等待 250ms，每十次采样角色。按时间排序后以首个读样本为起点分分钟，固定末端待办为 9、53、9、16、34，开放为 13770、21314、33496、42878、54639。固定 93 次年龄观测，最老 Todo 1.530s。开放 55 次，最老 Todo 195.970s、Progress 295.970s。采样峰值只覆盖观测时刻。

| 窗口 | 角色采样跨度 | Analysis Todo 输入 / 完成每秒 | Notification Todo 输入 / 完成每秒 | Cache 代次请求 / 应用每秒 |
| ---- | -----------: | ----------------------------: | --------------------------------: | ------------------------: |
| 固定 |     297.722s |               50.070 / 50.013 |                   25.796 / 25.796 |         141.515 / 141.363 |
| 开放 |     295.591s |             280.059 / 213.247 |                  140.366 / 58.865 |         245.769 / 151.835 |
| 热点 |      25.963s |             121.211 / 117.822 |                  100.913 / 96.291 |           99.064 / 97.523 |

热点覆盖 Post、评论、表情、收藏与撤销，Ticket 事实和发布均为 6。7 次角色采样，未启用持续模式的普通年龄观测。30 个低频哨兵无删失，Stats p95/p99 上界 816.055/889.722ms，Preview 805.283/827.942ms，均在 1s/2s 预算内。历史 24 个哨兵，Stats 1102/1252ms，Preview 1139/1206ms。首次可见采样只给出上界，本次短窗未复现历史 p95 缺口。

## 短停机

每组计划停机 5s，每人每秒一次，均确认 20 次。恢复报告含 10s 可见性探针，均在 30s 内完成。两组待办清零，写入错误、探针错误、死锁、最终差异和 Analysis 缺失均为 0。

| 暂停对象   | 实际暂停 | 恢复报告 | 哨兵 | 恢复前台 / 后台 SQL | ExUnit |
| ---------- | -------: | -------: | ---: | ------------------: | ------ |
| Dispatcher |   5.996s |  10.901s |   13 |          944 / 3704 | 3/3    |
| Analysis   |   6.285s |  10.510s |   12 |          914 / 3638 | 3/3    |

Dispatcher 恢复前有 20 条待派发来源。Analysis 恢复前 12 条来源待确认，历史状态从 `partial` 到 `complete`，值为 2，早到事件已确认。长停机、真实外部服务和生产恢复待验。

## 可比性

8 核、16 GiB 主机，其他项目构建和测试已停止，仍有系统安全检查和备份活动。固定窗口 CPU 空闲 13.64%～26.37%，开放 0.32%～0.85%，热点一次观测为 0%。交换写入计数稳定。固定历史实际 49.757/s，后台每次确认 32.70 条 SQL、query 19.78ms、queue 13.87ms。当前输入接近，合并比例和资源条件有差异。开放历史 172.445/s，本轮高 61.7%，持续积压方向一致，不能据此确定相同输入下的容量边界。热点历史 118.82/s，实际工作量和样本数均有变化。单窗结果仅适用于本次观测。

## 复现

在已登记且停止运行的专属 secondary 从仓库根目录执行。先核对干净的固定 SHA、依赖、dev/test 归属和迁移以及至少 3 GiB 可用空间。每窗会删除、重建并迁移该树 dev 库，须确认允许清空。共享库禁止运行。逐窗检查报告及状态，错误或差异时保留现场。只有正常排空失败且实际重启恢复和对账通过才继续。

```sh
git rev-parse HEAD
git status --short
pnpm devhub status
pnpm devhub db status --target dev
pnpm devhub db status --target test
df -h .
bash backend/api/test/performance/interaction_s2/run_matrix.sh probe candidate 50 300 2
bash backend/api/test/performance/interaction_s2/run_matrix.sh probe candidate open 300 2
```

[矩阵脚本](../../../../backend/api/test/performance/interaction_s2/run_matrix.sh)在失败时以 `INTERACTION_A8_RESUME=1 INTERACTION_A8_RECOVER_ONLY=1` 对原库重启。保留原窗口和恢复报告。下面的 Bash 函数只加载固定版本的初始化和 `run_case`，避免 `fairness` 先执行历史版本。每次单独调用并复核结果。

```bash
b0_case() (
  set -euo pipefail
  [[ $(git rev-parse HEAD) == e8d375fb03a5929ff3dbd486542618bd6b483332 ]]
  [[ -z $(git status --porcelain) ]]
  matrix=backend/api/test/performance/interaction_s2/run_matrix.sh
  head_file=$(mktemp)
  trap 'rm -f "$head_file"' EXIT
  sed '/^case "${1:-}" in/,$d' "$matrix" > "$head_file"
  grep -q '^run_case() {' "$head_file"
  source "$head_file"
  case "$1" in
    hotspot) run_case fairness-candidate candidate 12 30 hotspot '' 1 ;;
    dispatcher)
      export INTERACTION_A8_DOWNTIME_SECONDS=5
      run_case dispatcher-candidate candidate 4 5 distributed '' 1 ;;
    analysis)
      export INTERACTION_A8_ANALYSIS_DOWNTIME_SECONDS=5
      run_case analysis-candidate candidate 4 5 distributed '' 1 ;;
    *) exit 2 ;;
  esac
)
b0_case hotspot
b0_case dispatcher
b0_case analysis
```

角色速率用 `python3 backend/api/test/performance/interaction_s2/summarize_role_series.py <窗口报告.json>` 计算。原始日志、状态和 JSON 位于本地 `.playwright/interaction-s2/`，独立归档 `b0-e8d375fb0.tar.gz` 的 SHA256 为 `f19a7ead5105ce333527070c7abc4be00c98bcdb72c96fcf0a262ec6f48b9778`。下表给出原始窗口索引，开放目录另含 `-recovery.json`。

| 窗口       | 原始目录                      | 状态             |
| ---------- | ----------------------------- | ---------------- |
| 固定       | `run-20261226T031846Z-YFJsIk` | passed           |
| 开放       | `run-20261226T032520Z-nHORlG` | failed-recovered |
| 热点       | `run-20261226T033305Z-OTlIy5` | passed           |
| Dispatcher | `run-20261226T033458Z-Ci3p46` | passed           |
| Analysis   | `run-20261226T033639Z-4gQjVn` | passed           |
