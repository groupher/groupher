# A0.1 基准身份及环境准备

状态：基准身份、环境与共同方法已确认；热点、分散及普通读叠加各54窗，合计162窗全部闭合；原始摘要重算一致。下文保留按执行时间形成的历史记录，其中“尚待”“正在”等只表示该小节当时状态；当前统一方法与覆盖以本节、末节及[交付核验](completion-audit.md)为准。

| 项目 | 实际值 |
| --- | --- |
| worktree | `/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher` |
| 分支 | `dude/interaction-async-a0` |
| G0-dev | `27025a9753034cdaa73a4b31097c2248b8844998` |
| G0-sql | `b5735d3480f34c03f8edbb059f00a01a2c96c2e1` |
| 祖先关系 | G0-dev 是 G0-sql 的祖先，merge-base 等于 G0-dev |
| CPU / 内存 | Apple M1 Pro / 17179869184 bytes |
| PostgreSQL | Homebrew 14.23，aarch64 |
| BEAM / Elixir | OTP 29，erts 17.1.1 / Elixir 1.20.5 |
| Node / pnpm | 24.12.0 / 12.0.0 |
| 原工作树 | 只读，保留未提交及无关改动 |
| 共享 Dev Hub | 不切换、不启动或停止其产品服务 |

当前正式方法为真实 GraphQL、现行身份/Gate/Receipt、普通前台连接池20、隔离后台池2及独立Oban notifier；每窗64次预热、16,000份用户意图供给、30秒正式输入，并发4/12/24，热点/64篇分散/热点叠加普通读取，每个单元六组、三轮交错。准备、预热、后台排空与逐请求对账均不算进30秒前台输入窗口。G0使用各自完整原版后台；G1无可靠事件，G2仅停写后受控消费，G3/G4使用隔离真实消费器。P4只改变分散目标准备顺序，源码差异与原始快照见末节。

拒绝、错误、未知结果、供给耗尽及不足30秒均不能成为有效前台窗口。已核验的前台窗口可以伴随后台预算失败，失败必须保留、排空时间为null；“窗口已记录”不等于架构通过。缺失指标、原版后台超限及成本边界另见[六组报告](05-comparison.md)。

本任务的数据库实验串行执行，文档/静态边界检查及小型证据汇总有并行执行；机器上的既有服务保持运行。因此本报告不宣称独占主机，也没有逐窗归属这些工作及其他服务的CPU/I/O。小幅组间差异须结合三轮波动和采集范围解释，不能当作纯CPU或单一锁的因果分摊。

五份必读方案已与原工作树逐字校验；SHA-256 见预检记录。该 worktree 已存在且 HEAD 等于基准，复用现有目录；创建尝试因分支已存在而退出，未覆盖已有文件。

## 版本差异与归因限制

[完整差异统计](evidence/historical-diff.stat)包括后台读取、GraphQL 结果、前端缓存恢复、监测和负载工具。不能把历史版本的吞吐差值全归因于 SQL 条数。`vote_load_test.exs` 在 G0-sql 存在，G0-dev 缺少该负载文件。统一工具需只叠加测试设施，不能将候选业务实现带入 G0-dev。

## 依赖准备

与原工作树逐字比较 `mix.lock`、`mix.exs`、`pnpm-lock.yaml`、`pnpm-workspace.yaml`、根 `package.json`，全部一致。用 APFS clone 复制 `backend/api/deps` 与 `_build/test`，没有符号链接到原工作树可写目录。复制构建缓存不代表应用已重新编译。pnpm 使用目标自有 workspace 链接及离线 store，安装最终结果另行登记。

## 实测前尚待冻结

必须登记独立测试库及其归属，核实 PostgreSQL、连接池和 Oban 参数，运行一次真实 GraphQL 后事实及 Receipt 读回，再建立基线。正式实验按主方案并发 4/12/24、热点/64 篇分散/热点加读取、至少三组交错窗口。预热及采样与详细归因分开。预算在实测基线后、候选实验前冻结。未测量指标保持缺失，不能填零。

目前没有吞吐、分位数、WAL、锁时长、积压或排空数据。历史方案里的数字仅属历史证据。

## 本轮准备结果

pnpm 离线安装成功（1607 包、无下载），postinstall GraphQL 生成完成；Git 未产生前端差异。`mix deps` 全部显示 ok。已通过 `pnpm devhub env register` 登记 secondary，并用 `pnpm devhub db create --target test` 创建 `groupher_groupher_d6af7f10_d6af7f107ce11860_test`。未创建开发库。迁移命令已成功完成，目标仍为上述 test 库；正常编译了目标 checkout 的 1557 个 Elixir 文件。

从 G0-sql 原样复用 `backend/api/test/performance/posts/vote_load_test.exs`，仅为实验测试入口；不改生产业务代码。GraphQL 文档通过 `pnpm --filter @groupher/local-dev-hub exec tsx <绝对路径>/scripts/scenarios/graphql.mjs <绝对路径>/.playwright/interaction-a0/graphql` 导出。诊断采样能力尚需验证，不能认定两版已经可比。

小样本运行入口：`scripts/experiments/interaction-a0/smoke.sh`。该脚本限制 worktree、使用 Mix 归属守卫，报告写入 `.playwright/interaction-a0/`；不属于正式性能窗口。脚本已通过 `bash -n`。

小样本结果：9 passed，0 failures，11.7 秒，seed 588290。实际执行全部六种 load_mode 和三个归因/对账测试；ExUnit 的 include 为并集，脚本已移除误导性的 hotspot only 参数，明确执行整份小样本。该结果仅验证 G0-dev 上复用负载入口可运行，不代表长窗吞吐、后台追平或六组可比性通过。

## 正式窗口工具准备

新增 `INTERACTION_LOAD_CASES` 白名单选择热点/分散等场景，`INTERACTION_LOAD_FORMAL=1` 显式跳过三项工具自测和持锁诊断。小样本 selector 检查结果：1 passed、3 skipped，5.3 秒。负载业务调用、身份、Gate、Receipt 和事实对账路径保持前序工具实现。

重复运行入口为 `python3 scripts/experiments/interaction-a0/run-baseline.py --case hotspot --concurrency 4 --label <唯一窗口名>`。工具限制两个确切 checkout 与 SHA、要求至少 30 秒窗口、读取已登记的 test 目标、保存工具哈希、PostgreSQL 设置、固定参数和完整原始报告。每个 label 必须为新目录，禁止覆盖旧证据。默认 12000 条夹具、64 次预热、64 篇分散目标；请求供给提前耗尽会使窗口无效，不能把短窗结果当作 30 秒样本。

`MIX_ENV=test` 应用明确跳过 Oban 和 Dispatcher。因此当前第一批为后台暂停基线，不代表全后台运行性能；真实后台窗口需另行启动隔离队列并采集积压与排空。连接池为原测试配置的 20；BEAM 保持 OTP29 默认调度器配置，未设额外 ERL_FLAGS。

临时 G0-sql checkout：`/Users/xieyiming/.codex/worktrees/interaction-a0-g0-sql/groupher`，detached HEAD `b5735d3480f34c03f8edbb059f00a01a2c96c2e1`，已关联会话并登记 secondary（worktreeId `54368905349615a7`）。与 A0 checkout 比较锁文件及相关清单一致，APFS clone 了自有 deps 和 test build，pnpm 离线安装成功。仅复制统一负载工具及请求文档，不修改原 SQL 施工 worktree；尚未创建该临时 checkout 的测试库或跑正式窗口。

首个 G0-dev 窗口 `g0-dev-hotspot-c4-r1` 已发起。运行结果待进程结束及事实对账后判定；运行中的 manifest 不算有效基线。

## 首个长窗口结果（report-only）

`g0-dev-hotspot-c4-r1` 已完成，test exit 0，1 passed、3 skipped；测试共 225.7 秒，包含准备、预热、30 秒采样、排空及逐请求对账。采样开始于 `2026-12-18T15:39:09.231031Z`。临时 SQL checkout 的依赖安装在该采样期前完成；采样期间未编译或运行第二个实验。

| 指标 | 本轮值 |
| --- | ---: |
| 窗口内确认有效变化 | 4005 |
| 有效变化/s | 133.5 |
| 已发送（含排空） | 4009 |
| 窗口后完成 | 4 |
| 未解析/超时/客户端退出 | 0 / 0 / 0 |
| 供给提前耗尽 | 否 |
| total p50/p95/p99，ms | 16.052 / 74.273 / 432.509 |
| dispatch p50/p95/p99，ms | 15.463 / 72.996 / 412.981 |
| checkout p50/p95/p99，ms | 0.088 / 0.259 / 0.415 |

分位数为全部已发送且完成的 4009 次请求，包括排空，采用 nearest-rank；不能相加各阶段分位数。旧报告 `time_unknown=4` 对应窗口后对账确认的变更，不等于未解析（unresolved=0）。

[结构化摘要](evidence/g0-dev-hotspot-c4-r1.json)与[原始证据索引](evidence/g0-dev-hotspot-c4-r1-index.json)已保存。当前没有同轮 G0-sql 或 G1～G4，不作收益归因，不冻结候选通过线。后台暂停，不报告后台自动排空或整体数据库成本。

统一摘要命令：`python3 scripts/experiments/interaction-a0/summarize-baseline.py <运行目录> --output <摘要路径>`。该工具校验 runner exit、至少 30 秒、请求数量、供给未耗尽及无未解析结果，输出 source/tool SHA 和分位数；它不判定性能预算或全架构通过。已在首轮原始数据上运行成功。

G0-sql 临时 checkout 的独立 test 库已通过 Dev Hub 创建，正在运行迁移与本地重新编译；未启动产品服务，也未切换共享运行目录。其新库名称由目标 checkout 的登记文件决定，不复用 G0-dev 数据库。

## 第一对历史基准（后台暂停、单热点、并发 4）

| 版本 | 有效变化/s | total p50/p95/p99 ms | 未解析 |
| --- | ---: | --- | ---: |
| G0-dev | 133.50 | 16.052 / 74.273 / 432.509 | 0 |
| G0-sql | 162.97 | 12.761 / 53.927 / 358.905 | 0 |

G0-sql 窗口内确认 4889 次有效变化，全部发送 4892 次，1 passed、3 skipped，含准备与对账共 238.2 秒。该单对吞吐差值为 22.1%，但不是三组稳定结论；两个版本包含 SQL 之外的变化，不能归因于 SQL 条数，也不与前期并发 24 的两秒窗口直接比较。SQL 版独立库迁移与本地重编译已成功，采样时没有并行运行第二个本任务实验。

证据：[SQL 版摘要](evidence/g0-sql-hotspot-c4-r1.json)、[原始索引](evidence/g0-sql-hotspot-c4-r1-index.json)。两个版本使用同一负载工具哈希 `41ebac43c0f6cfcacd96d2f060b0ca27b350890ac93cb5ba271516ee151e7408`。

## 热点并发 4 的三轮交错已完成

| 轮次 | G0-dev 变化/s | G0-sql 变化/s | dev total p95 ms | sql total p95 ms |
| --- | ---: | ---: | ---: | ---: |
| 1 | 133.50 | 162.97 | 74.273 | 53.927 |
| 2（版本顺序反转） | 140.97 | 162.13 | 71.656 | 63.090 |
| 3 | 159.87 | 219.93 | 59.908 | 43.429 |

六个窗口均为 30 秒、并发 4、同工具与请求、后台暂停，无未解析请求。[结构化三对结果](evidence/historical-hotspot-c4-three-pairs.json)已归档。三对均观察到 SQL 版吞吐较高，但后轮两个版本都出现明显提升，提示主机/缓存等时间变化仍影响绝对值。当前不将这些值外推到并发 12/24、后台开启或新架构，也不将差异全归因于 SQL。

历史矩阵继续并发 12；六组共用执行器小样本单独排队，在窗口边界执行，不污染正在运行的采样。

## 供给耗尽与重新配对

原历史矩阵完成 25 个有效窗口后，G0-sql 的 distributed/c12/r1 因 12000 条夹具在 30 秒前全部用尽而失败，runner exit 2。此为负载供给不足，不是生产功能回归；原始报告与失败日志保留，见 [无效窗口记录](evidence/invalid-g0-sql-distributed-c12-r1.json)。该数字不得进入有效吞吐比较。

已结束矩阵进程核验为终态后，启动 `resume-baseline-supply.py`，对 distributed/c12 和 c24 两版均使用固定 36000 条供给，仍为 64 次预热、64 篇目标、30 秒窗口、同并发、三轮交错。新 label 带 s36000，不覆盖旧目录；旧 dev distributed/c12/r1 虽为有效窗口，也只保留为不同供给的补充诊断，不与新供给 SQL 版配对。增加供给不修改通过标准；若新供给仍耗尽，同样判为无效并保留现场。

已完成旧窗口摘要见 [12000 供给记录](evidence/historical-profile12000-completed.json)。历史基线仍未全部完成；重配对进程沿用同一窗口边界暂停机制，避免与后续测试并行采样。

## 历史配置归档与统一执行器接续

旧原始 Endpoint / Sandbox 配置的历史矩阵保留 29 个有效窗口，另保留 1 个有效但未配对窗口及供给耗尽的 invalid 现场。其余 7 个未启动窗口已在明确的窗口边界取消，控制器实际进程已结束，状态为 `superseded_at_boundary`，不记为 36/36 完成。原配置在后台暂停、连接和入口上与 P2 不同，继续重复它不能直接回答当前六组完整运行的收益。

后续必需并发、分布、普通读取及暂停恢复场景仍由同一执行器下的完整 G0-dev/G0-sql 与 G1～G4 覆盖；没有删除 A0 要求，也没有把历史窗口混充 P2 正式样本。取消的是重复采样配置，A0.1 的全场景闭合仍需后续证据。

## P3热点保留与P4分散准备修正

P3已完成54个热点有效前台窗口：六组×并发4/12/24×三轮，其中15个原版后台观察失败照实保留。首个distributed/c4/G0-dev尝试在正式计时前因后台未排空失败，没有前台测量行，不计有效窗口。只读保留状态显示该次准备留下72个含deadlock_detected错误的Job；每篇prior_state模板会先真实加撤，再执行预热，多目标并发准备已触发原版通知链问题。

P4仅修正准备策略：distributed的64篇身份模板逐目标结清，64次真实GraphQL预热也逐项结清，六组使用同一算法；热点/普通读原有通用预热函数不变。正式30秒发生器、有效变化判定、身份/Gate/字段、16000供给、64目标、Root20/Bg2和候选业务协议均不变。旧54热点窗及失败现场不覆盖，剩余108个distributed/hot_read窗口另用p4标签和共同源码，仍三轮交错。

[变化范围、函数体比对及源码快照](evidence/load-profile-p4-transition.json)证明六个运行时/协议文件未变，测量/读探针/确认函数体未变；仅加载测试与runner增加准备逻辑/标签。新版本首个分散G0-dev正式窗口已通过：64模板、64预热均为零待办后进入计时，原始trace、摘要与日志保存。它不是修复生产通知代码，正式压力下的原版失败仍按负面记录。

运行器为 `python3 scripts/experiments/interaction-a0/run-comparison-matrix-p4.py`，拒绝覆盖已有目录。P3完整源码另存于 `comparison-matrix-p3/source-snapshots`；P4保存独立source-snapshots和sources.json。不同加载版本不在同一个case/concurrency/三轮配对单元混算。
