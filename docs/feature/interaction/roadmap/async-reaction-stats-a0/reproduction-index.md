# A0 复现与原始证据索引

本索引说明既有实验如何复核，不是要求重复全部实验。A0.5的162窗已全部结束；负面结果不能通过删除旧文件、改预算或单独重跑至绿来替换。所有路径相对对应 checkout，除非明确写出绝对路径。

## 环境与源码

| 角色 | checkout | 基准 SHA | 独立测试库 |
| --- | --- | --- | --- |
| G1～G4 及原型 | `/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher` | `27025a9753034cdaa73a4b31097c2248b8844998` | `groupher_groupher_d6af7f10_d6af7f107ce11860_test` |
| G0-dev | `/Users/xieyiming/.codex/worktrees/interaction-a0-g0-dev-control/groupher` | `27025a9753034cdaa73a4b31097c2248b8844998` | `groupher_groupher_01e98d91_01e98d91ce362608_test` |
| G0-sql 完整版本 | `/Users/xieyiming/.codex/worktrees/interaction-a0-g0-cost/groupher` | `b5735d3480f34c03f8edbb059f00a01a2c96c2e1` | `groupher_groupher_5a6fd8e4_5a6fd8e49b266d17_test` |

原工作树及共享 Dev Hub 未切换。实验代码只由显式性能测试加载；没有接入生产路径。旧 `interaction-a0-g0-sql` checkout 的退役样本不并入正式矩阵。基准差异及环境配置见 [01-baseline](01-baseline.md)。

复核顺序：先读 `evidence/*result.json` 的范围和限制，再读其 `artifacts` / `log`，最后用 `sources`、`source_manifest` 及对应快照核对实际执行版本。当前源码是实验逐步修正后的版本，不代表早期每个结果都由它运行。`.playwright/interaction-a0/` 存放大型本地原始采样，不直接塞入 Markdown，也不提交数据库或依赖。

## 正式矩阵的版本边界

| 样本 | 状态与原始目录 | 复核方式 |
| --- | --- | --- |
| P3 热点 | 主 checkout `.playwright/interaction-a0/comparison-matrix-p3/` | `state.json` 登记 54 个热点窗口及原准备失败；`sources.json` 与 `source-snapshots/` 固定当时源码 |
| P4 分散、热点叠加读取 | 主 checkout `.playwright/interaction-a0/comparison-matrix-p4/` | 108窗已记录，状态为complete_with_negative_results；`state.json` 保留执行记录；每窗在该分组 checkout 的 `.playwright/interaction-a0/<label>/` |
| P3→P4 | [加载策略变化](evidence/load-profile-p4-transition.json) | 只改模板和预热的逐目标结清及报告标签；6 个运行时/协议文件保持相同，预算不变；不能把准备失败算作计时窗口 |

每窗保存 `manifest.json`、采样、日志及 `summary.json`（以实际目录为准）。有效业务变化、前台结果与后台验收分别判断；`negative_background_result` 可保留有效前台观测，但不意味着后台通过。G1 没有可靠来源，后台排空无定义。

`run-comparison-matrix-p4.py` 是本次执行记录，使用固定目录、固定 P3 前置状态和哈希，并以 `mkdir(exist_ok=False)` 拒绝覆盖；它不是通用断点续跑器。再次直接执行会拒绝现有目录。新复现实验须另登记新标签/输出目录、保持同一组比较参数，并留存新的控制器快照，不删除旧证据。正在运行时不要修改冻结源码。

## 专项证据与入口

所有脚本位于 `scripts/experiments/interaction-a0/`；测试位于 `backend/api/test/performance/interaction_a0/`。

| 专项 | 结果入口 | 原始证据/执行入口 |
| --- | --- | --- |
| Fact、Receipt、事件、并发 | [物理 Fact](evidence/physical-fact-concurrency-result.json)、[计数](evidence/physical-fact-concurrency-counts.json) | `boundary_test.exs`；结果中的 `.log`、测试 hash 和真实请求记录 |
| 发布锁、缺行修复 | [发布锁](evidence/real-publication-lock.json)、[缺行](evidence/real-stats-loss-repair.json) | `publication_lock_test.exs` / `boundary_test.exs`；以前者 JSON 的源码快照为准 |
| 七档批量与集合大小 | [Stats 成本](evidence/stats-cost-result.json) | `stats_cost_test.exs`、`stats-cost.exs`；原始矩阵及计划见结果引用 |
| Outbox 协议 | [自主 Flush](evidence/outbox-auto-flush.json)、[计划](evidence/outbox-auto-plans.json) | `outbox_test.exs`、`outbox.exs`；模拟消费者不代替真实 Stats/Preview |
| 实际公平调度 | [小样本](evidence/fairness-domain-small-result.json)、[百万负面结果与恢复](evidence/fairness-domain-million-result.json) | `run-fairness.py --backlog 1000 --label <新标签>`；百万需同时 `--backlog 1000000 --million`，不作为默认规模 |
| 领取追加、Worker 崩溃 | [实际恢复](evidence/domain-recovery-result.json) | `domain_recovery_test.exs`，原始 `domain-recovery-r1.*` |
| 持久失败、定向重投 | [失败进度](evidence/consumer-progress-result.json)、[100 目标](evidence/domain-hundred-result.json) | `domain_failure_test.exs`；原始 `domain-failure-r5.*`、`domain-hundred-r1.*` |
| 清理与重投交错 | [在线清理](evidence/retirement-result.json) | `retirement_test.exs`、`retirement.exs`；实际锁阻塞及各顺序样本 |
| 低频末次发布 | [独立可见性观测](evidence/publication-visibility-result.json) | 原始采样按结果文件索引，区间上界不等同 `published_at` 的提交时刻 |
| 当前完整千次成本 | [当前进度守卫成本](evidence/whole-cost-progress-result.json) | `run-progress-cost.py`、`run-full-cost.py`、`full_cost_test.exs`；三种分布各一轮，不冒充正式三轮矩阵 |
| 300 秒持续加撤 | [修正后样本](evidence/sustainable-corrected-result.json) | `run-sustainable.py`、`sustainable_test.exs`、`sustainable-readback.exs`；原始 `sustainable-r3.*`；r2 邮箱失真不再用于容量结论 |
| 一小时逻辑恢复 | [恢复超预算](evidence/outage-recovery-result.json) | `run-outage.py`、`outage_recovery_test.exs`；原始 `outage-r2.*`；仅 73 次真实变更，其余为传输压力夹具 |
| Analysis 代次与恢复 | [自动恢复](evidence/analysis-auto-result.json)、[持续输入](evidence/analysis-small-continuous-result.json)、[冲突退避](evidence/analysis-backoff-result.json) | `analysis_test.exs`、`analysis_load_test.exs`、`analysis.exs`；默认小夹具与旧大夹具分别记录 |
| Analysis 真实来源、在线重建 | [来源与截止边界](evidence/analysis-real-source-cutoff-result.json) | `analysis_source_test.exs`、`analysis-source.exs`；原始 `analysis-source-r2.*` |
| 长期查询与物理归档 | [归档逻辑](evidence/analysis-archive-result.json)、[物理成本](evidence/analysis-storage-result.json) | `analysis_storage_test.exs`、`analysis-storage.exs`；相同结构迁表的空间增加不冒充压缩收益 |

## 重跑协调与保护

数据库实验在同一机器上串行运行，避免连接池、CPU、磁盘及测试库重置互相干扰。文档审计与读取小型已完成证据可以并发。只有确认正式控制器已在窗口边界停稳，或已终止且无残留测试进程，才运行另一个数据库实验；仅看到状态文件或超时不能判定进程已停止。

`run-sustainable.py`、`run-progress-cost.py`、`run-outage.py` 等补测协调器仍绑定 P3 的状态/源码哈希。P4 改变加载策略后，不可直接把这些脚本当作当前可用调度器。历史固定标签也会触发拒绝覆盖。需要复现时应先复制相应历史源码快照，在新标签和明确独占边界下登记新执行；不能绕过检查或在矩阵运行中手工 reset 数据库。

测试采用 `MIX_ENV=test TEST_REF_ISOLATED=1`，按各入口显式开关及 `SCENARIO_GRAPHQL_DIR` 准备请求。数据库重建只用对应 checkout 的 `pnpm devhub db drop/create/migrate --target test` 公共入口，且必须先核对自有测试库归属；不得操作开发库、生产库或共享运行目录。执行命令、环境变量和超时以本轮保留的控制器/源码快照为准，不能仅复制后续版本的命令来声称复现了旧轮。

复核无需先跑新负载：可以从每轮 JSON、日志末尾、源码 manifest 和已有执行计划开始。WAL、精确连接占用或全服务器 CPU 等未能归属的指标保留 `null` 与原因，不能填零。

关键专项结果的原始文件路径集中在 [artifact-path-index.json](evidence/artifact-path-index.json)，覆盖26个结果内显式声明的89个本地文件；它不代替各结果内的其他语义证据或正式矩阵索引。结束后89个文件含大型文件均已逐个核验SHA，见[最终完整性核验](evidence/artifact-integrity-final.json)。

已在不访问数据库、不覆盖原目录的条件下重算全部162个原始窗口；复核命令：

```sh
python3 scripts/experiments/interaction-a0/verify-matrix-raw.py
```

该入口先要求完整矩阵，再调用已有汇总器将每窗原始采样重算到临时目录，与既有摘要作完整语义比较；吞吐另外由窗口内确认变化数/窗口时长重算。结果写入 `evidence/matrix-raw-validation.json`，并记录原始report、manifest和摘要哈希。未结束时会拒绝批量读取；实际结束后的[正向核验](evidence/matrix-raw-validation.json)已通过全部162窗。一致性通过不表示架构预算通过。

## 当前版本的直接复现命令

以下入口用于**本次完整矩阵结束后的新实验**，不依赖已退役的P3补测协调器。只读前置检查 `check-replay-boundary.py` 要求：P3/P4预定窗口齐全、实际实验进程已退出、无边界预约、三个checkout的SHA/自有测试库/共同源码仍匹配、预算v1未变。检查只读，不暂停进程、不访问数据库。已验证运行时拒绝启动；结束后的正向检查也已通过，见[边界核验](evidence/replay-boundary-validation.json)。这不是原型性能预算通过证明。

每个代码块使用独立子shell及 `set -e`，前置检查失败即停止；不能只跳过检查执行后面的数据库命令。每次生成全新标签，不修改、删除或覆盖既有原始证据。这里不要求再跑百万或72万夹具。

### 单个30秒窗口

```sh
(
  set -e
  cd /Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher
  python3 scripts/experiments/interaction-a0/check-replay-boundary.py
  A0_REPLAY_TAG="review-$(date -u +%Y%m%d%H%M%S)-g4-hotspot"
  python3 scripts/experiments/interaction-a0/run-comparison.py \
    --group g4 --case hotspot --concurrency 4 --requests 16000 \
    --window-ms 30000 --fixture prior_state --label "$A0_REPLAY_TAG"
  python3 scripts/experiments/interaction-a0/summarize-baseline.py \
    ".playwright/interaction-a0/$A0_REPLAY_TAG" \
    --output ".playwright/interaction-a0/$A0_REPLAY_TAG/summary.json"
)
```

运行器自动保存源码、请求哈希、环境、数据库重建日志与原始采样。若负面退出，代码块停止并保留现场；先检查manifest是否已记录有效前台，再按其状态单独使用 `summarize-baseline.py --include-negative`，不能忽略任意非零退出。G0须在上表对应checkout运行该checkout的同名脚本；其他case/concurrency也必须共同保持参数并重新配对，单个重跑不是原三轮替代项。

### 当前G4的三种千次成本

```sh
(
  set -e
  cd /Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher
  python3 scripts/experiments/interaction-a0/check-replay-boundary.py
  A0_REPLAY_TAG="review-$(date -u +%Y%m%d%H%M%S)"
  for A0_REPLAY_CASE in hotspot distributed mixed
  do
    python3 scripts/experiments/interaction-a0/run-full-cost.py \
      --group g4 --case "$A0_REPLAY_CASE" --requests 1000 --concurrency 4 \
      --label "$A0_REPLAY_TAG-cost-$A0_REPLAY_CASE"
  done
)
```

此底层入口支持新标签，自动重建归属test库和保存源码/请求/runner快照，不使用 `run-progress-cost.py` 的旧状态。若运行器非零退出，顺序循环停止，失败报告保留；不能继续后两种并声称三种均完成。`complete_with_domain_retries` / `complete_with_background_errors` 只表示观察已完成，仍须报告失败或重试，不能算作预算通过。

### 300秒持续加撤及独立读回

```sh
(
  set -e
  cd /Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher
  python3 scripts/experiments/interaction-a0/check-replay-boundary.py
  A0_REPLAY_TAG="review-$(date -u +%Y%m%d%H%M%S)-sustainable"
  export A0_REPLAY_DIR="$PWD/.playwright/interaction-a0/$A0_REPLAY_TAG"
  mkdir "$A0_REPLAY_DIR"
  python3 - <<'PY'
import hashlib, json, os
from pathlib import Path
root = Path.cwd()
output = Path(os.environ['A0_REPLAY_DIR']) / 'sources'
manifest = []
for item in json.loads((root / '.playwright/interaction-a0/sustainable-r3-sources.json').read_text()):
    source = root / item['path']
    content = source.read_bytes()
    if hashlib.sha256(content).hexdigest() != item['sha256']:
        raise SystemExit('r3源代码变化；需另登记新版本，拒绝混称原r3复现。')
    target = output / item['path']
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(content)
    manifest.append({'path': item['path'], 'sha256': item['sha256']})
requests = json.loads((root / '.playwright/interaction-a0/p4-g4-distributed-c4-r1/manifest.json').read_text())['request_documents']
for name, digest in requests.items():
    path = '.playwright/interaction-a0/graphql/' + name
    content = (root / path).read_bytes()
    if hashlib.sha256(content).hexdigest() != digest:
        raise SystemExit('请求选集变化，拒绝混用。')
    target = output / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(content)
    manifest.append({'path': path, 'sha256': digest})
(output.parent / 'sources.json').write_text(json.dumps(manifest, indent=2) + '\n')
PY
  export SCENARIO_GRAPHQL_DIR="$PWD/.playwright/interaction-a0/graphql"
  export A0_SUSTAINABLE_REPORT="$A0_REPLAY_DIR/result.json"
  pnpm devhub db drop --target test
  pnpm devhub db create --target test
  pnpm devhub db migrate --target test
  cd backend/api
  MIX_ENV=test TEST_REF_ISOLATED=1 A0_SUSTAINABLE=1 \
    mix test test/performance/interaction_a0/sustainable_test.exs --include performance \
    > "$A0_REPLAY_DIR/runner.log" 2>&1
  MIX_ENV=test TEST_REF_ISOLATED=1 \
    mix run ../../scripts/experiments/interaction-a0/sustainable-readback.exs \
    > "$A0_REPLAY_DIR/readback.log" 2>&1
)
```

该测试固定24账号、300秒、前台20/后台2、当前消息回收方式，不依赖 `run-sustainable.py` 的P3边界等待；独立读回读取新报告指定的目标。原r3所有证据仍留在原路径。若上述r3源码校验失败，应报告版本变化并建立新的方法记录，不能删掉校验或把新结果覆盖原r3。两份GraphQL文档也校验并复制到新证据目录。
