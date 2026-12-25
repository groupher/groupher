# P4.2 C2 Stats 四目标集合发布定向验证

> 状态：historical


状态：隔离候选，定向正确性与有限待办对照通过。**建议提交 Distributed 正式验证申请供 Review，尚未取得持续负载与可见性验收。** 本轮正式性能窗口新增 0，Preview 无实现变更。原 [P4.2 修正版](../p4-2-revision/README.md) 的性能结论保持，C1 与既有观测冻结版本见 [上一轮报告](../p4-2-publication/README.md)。设计基于 [C2 设计评审](../p4-2-publication/C2-multi-target-stats-design.md)。

## 1. 版本边界

原 checkout `/Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher`，分支 `dude/interaction-async-a0`，HEAD `27025a9753034cdaa73a4b31097c2248b8844998`。旧 P4.2 revision 40 项冻结文件 hash 全部一致，C1 15 项 manifest 文件 hash 全部一致。已登记隔离库 `groupher_groupher_d6af7f10_d6af7f107ce11860_test`，测试入口和 Runtime 双重检查目标，使用当前 checkout 的既有依赖缓存和编译目录。前台池20、BackgroundRepo 池2、Oban 1/2/1、唯一键、领取上限25、扫描/触发条件和原预算均沿用前版。容量采集只调用 Stats 入口，不启动 Oban 或 Preview Worker；功能恢复用例启动原资源配置的后台，Dispatcher 和 Preview 仍调用原 C1 Worker。Analysis 未启动或测量。冻结实现和证据无修改。

新增候选路径 `scripts/experiments/interaction-a0/p4-2-c2/` 三个模块及 `backend/api/test/performance/interaction_a0/p4_2_c2/stats_test.exs` 独立定向测试。C2 的正常满批为 4，尾批自然不足4。候选 Scanner 仅将 stats role 的 job 指向 C2 Worker，其他角色原 C1 Worker identity 保持。没有新增正式控制器。

## 2. 实现及正确性

- 复用 C1 全局最老合格 Todo 目标查询（最多25），按原顺序切成4目标一批。每批锁按 article_id 排序获取 ConsumerProgress 和 publication fence。Progress 锁后资格检查，fence.deleted 与 Article 存在性检查；其他单目标发布和维修遵循 progress → fence 的顺序或只获取 fence。
- 正常集合事务使用 Ecto values join 和有界 lateral 子查询，每目标最早500条 Todo 并加 Todo 行锁。一个锁后语句集合读取当前 Fact，返回实际 (article, user) 集合。集合 Bitmap/Count/revision 更新从同一个新 bitmap 表达式计算 Count，独立 fence revision 递增。实际 RETURNING identity、revision、Todo ID 及 generation 检查预期集合，发现差异整批回滚。初始化 Stats 行仅在不存在时执行。缺投影且 fence revision 非零时使用完整 Fact 重建；无待办且不需重建时保留原 ConsumerProgress 成功语义，无发布凭证增量。
- 整批失败按原领取顺序二分，至多有限拆分到单目标。孤立失败走冻结 C1 Publisher + ConsumerProgress 原路径，失败计数、50/100/200ms退避及迟到 generation 保护沿用原有逻辑。删除仍永久失败，其他目标继续。事务总 timeout 5s 是本实验集合事务边界，正式预算没有调整；长锁等待的实际驱动取消/退避行为尚无压力证据。

### 定向正确性结果

1. 使用真实完整 Plug GraphQL 8 次有效互动，4 篇 Post，C1 派发。正常集合、尾批、加撤净零、同目标新 Todo、两个同目标事务交错、重放空领取、缺行重建、单坏目标注入提交前回滚、二分和单目标失败登记均通过。
2. 第一笔集合事务已选中旧 Todo 并持锁时，前台提交新的变化并由 C1 派发，第二笔同目标 Stats 被锁阻塞。释放后两个事务分别确认不同的实际 Todo，revision 连续推进。没有用最大 ID 确认未来待办。
3. 人工删除一篇已有 revision 的实验 Stats 行，正常后台从权威 Fact 集合重建。解除失败注入并停止输入后真实 Scanner/Oban 自动恢复，全部目标精确对账。旧 generation 的迟到失败登记返回 stale_generation，累计失败不增加。
4. 有限预置 501 条待办的健康目标首次仅确认500条，第二次确认最后1条，revision=2；同批另一目标 fence.deleted=true，二分到单目标永久失败且无 Stats 复活，501 条该删除目标待办保留。健康目标不受影响。此处为合成的有限边界 fixture，使用交替动作及最终权威 Fact，非持续输入。
5. 两侧各26个有限待办目标，首次领取25个按实际最老Todo顺序，下一次领取剩余第26个。最终每篇 Fact 精确成员、Bitmap、Count、revision、发布凭证连续性、Todo 和进度对账通过。持续补充写入下的公平性仍沿用既有修正版证据，候选长期公平性待正式验证。

故障成本单列：4目标注入逐层回滚、拆分和孤立登记共101条 SQL，query_time 24.955ms，queue_time 0.067ms，墙钟40.219ms。501待办和删除目标二分路径41条 SQL，query_time135.651ms、queue_time0.094ms、墙钟296.621ms，包含健康单目标500条领取及删除失败登记。两者为各一次确定性测试，均排除在正常容量样本之外。未以 fallback 替代正常4目标样本。

## 3. 定向容量对照协议和结果

容量测试使用两个等价独立 fixture，每侧27篇，其中预置1次先前事件并完成发布，使各目标已有 Stats/fence/progress。之后每篇预置24条独立源事件（18个actor、12个净新增成员及6个加撤对），实际 Fact 含先前1个成员，最终13人。这里使用确定性 Ecto fixture 写入隔离表，事件通过真实 C1 Dispatcher 派发；用于消费者容量对照，前台真实性由上述 GraphQL 功能用例独立保证。每侧27篇中先结清1篇额外预热目标，26篇按最老顺序领取25篇。实测固定六个满4目标批次及一个自然尾批1目标，每对交替先运行旧路径/新路径控制顺序偏差，不运行持续生产者。最后第26篇单独结清作公平验证，不计入25篇容量。旧路径是 C1 原单目标 Publisher + ConsumerProgress + 同一 Coverage，候选只替换 Stats 集合发布。

所有正常容量样本一次完整运行通过，正常批次无退化回退。以下单位均毫秒，SD 为6个满批样本的样本标准差。连接占用仅以可信区间/代理呈现。下界从 BEGIN telemetry 返回至事务内准备覆盖凭证（尚未提交），上界为外层事务调用至返回减 BEGIN pool queue_time；不以 query_time 之和替代占用，也不把连接排队计入持有。上界仍包含部分进程/采集开销。精确 checkout/checkin 时间缺测。

| 满4目标指标（n=6） | 原逐目标 | C2 |
|---|---:|---:|
| 事务/批 | 4 | 1 |
| SQL/批 | 68 | 15 |
| SQL/篇 | 17 | 3.75 |
| 墙钟均值 ± SD | 10.942 ± 1.306 | 5.321 ± 0.353 |
| 墙钟范围 | 8.976–12.295 | 4.739–5.634 |
| query_time 均值 ± SD | 9.384 ± 0.835 | 3.578 ± 0.326 |
| queue_time 均值 ± SD | 0.043 ± 0.012 | 0.006 ± 0.001 |
| 连接占用下界均值 ± SD | 8.651 ± 1.144 | 4.878 ± 0.391 |
| 连接占用上界均值 ± SD | 10.877 ± 1.300 | 5.309 ± 0.353 |

满批 SQL 减少77.94%，墙钟均值减少51.37%，query_time 减少61.87%。每篇均摊墙钟 2.735 → 1.330ms，连接占用区间 2.163–2.719 → 1.219–1.327ms。单目标尾批固定集合开销更高，墙钟1.969 → 3.143ms，应纳入完整 job 估算。

| 25篇共6满批加1尾批 | 原逐目标 | C2 |
|---|---:|---:|
| 事务 | 25 | 7 |
| SQL（不含领取/Oban） | 425 | 105 |
| SQL/篇 | 17 | 4.20 |
| 墙钟合计 | 67.618 | 35.068 |
| query_time 合计 | 58.009 | 23.444 |
| queue_time 合计 | 0.284 | 0.048 |
| 连接占用区间 | 53.285–67.199 | 32.132–34.977 |
| 单独领取 SQL | 1 | 1 |
| 单独领取墙钟 | 4.408 | 0.937 |

领取是相同 SQL，应视为一次独立样本（执行顺序固定、冷启动噪声明显），不能宣称 C2 领取优化。实际容量测试没有 Oban 执行，历史 Stats Oban UPDATE 每 job 平均 query_time2.761ms、queue_time11.243ms，作为后续模型假设，正式资源竞争需另测。

### SQL 分类与受影响行

代表一个满批（4目标×24待办）。六组实际 SQL 次数一致，详见原始 log 和离线 `capacity-summary.json`。

| 语句 | 原次数 | C2次数 | 原/C2返回或影响行 |
|---|---:|---:|---:|
| BEGIN、COMMIT | 8 | 2 | - |
| progress INSERT 确保 | 4 | 1 | 0/0 |
| progress SELECT FOR UPDATE | 4 | 1 | 4/4 |
| fence INSERT 确保 | 4 | 1 | 0/0 |
| fence SELECT FOR UPDATE | 4 | 1 | 4/4 |
| Article SELECT | 4 | 1 | 4/4 |
| Stats 存在性 SELECT | 4 | 1 | 4/4 |
| Todo + Event SELECT | 4 | 1 | 96/96 |
| Fact SELECT | 4 | 1 | 48/48 |
| Stats 确保 INSERT | 4 | 0 | 0/0 |
| Bitmap/Count UPDATE | 8 | 1 | 8/4 |
| fence UPDATE | 4 | 1 | 4/4 |
| publication INSERT | 4 | 1 | 4/4 |
| Todo 确认 UPDATE | 4 | 1 | 96/96 |
| progress UPDATE | 4 | 1 | 4/4 |
| 合计 | 68 | 15 | |

代表性 SQL 是 `VALUES (uuid...), INNER JOIN LATERAL (SELECT ... ORDER BY id LIMIT 500 FOR UPDATE)`，每目标独立领取；`UPDATE a0_boundary_stats ... FROM (SELECT article_id, revision, CASE WHEN rebuild ... END AS bitmap FROM ... JOIN VALUES ...)`，用同一 bitmap 表达式计算 `rb64_cardinality`，RETURNING article_id。实际 SQL 原样记录于容量日志，不含参数。PostgreSQL 是否将表达式求值一次、真实执行计划及 WAL 差额未测。

## 4. 观测与容量

C1 Coverage 保持冻结。C2 成功集合事务在外层 commit 后存一条 stats_batch 记录，其中按目标保存 article_id、revision 及实际确认的 source event ID 集合。离线展开为同一 commit 区间、同一 sequence 的多条目标凭证，再复用 C1 关联逻辑。回滚后没有成功覆盖记录。确定性测试逆序输入观测记录，8/8 个真实固定请求均具备 Stats 和 Preview 精确覆盖，未知、丢失、重复、目标错配、异常顺序为0。另对离线证据注入错误目标，确认将其标记为错配和未解析；Preview 仅作为既有覆盖对账，不计量其性能。错误拆批记录及成本由定向报告保存，原 C1 采集器只对已有 payload 的失败事务保存 attempt；事务在准备凭证之前失败或直接抛异常时，本候选可从 consume 返回结果或 Oban 错误及未完成待办核对，但 ETS 中缺少完整失败尝试时间线，该类异常不能当成功覆盖。无逐事件附加 SQL 或同步写盘。

按实际记录粒度估计原分散窗195个 Stats job，每个最多7条满批/尾批记录，上限1365 而非4850个 per-target 记录。加 C1 Dispatcher 不超过692、Preview 7207、固定样本1163，总约10427（不含失败），25,000上限余量14573。模型按每 job 25目标、Preview 41/s、Dispatcher 692、固定样本1163 推算300秒：

| Stats 篇/s | Stats批记录 | 合计 | 剩余 |
|---|---:|---:|---:|
| 61 | 5124 | 19279 | 5721 |
| 76 | 6384 | 20539 | 4461 |
| 102 | 8568 | 22723 | 2277 |

这依赖满 job、Preview 和派发工作量假设；大量尾批、小 job、失败拆分及吞吐增长可能超出。仍保持25,000上限及 dropped 显式计数，未来窗口开始前必须按实际冻结供给评审容量，丢样不得判通过。批内记录最多4×500个事件主键，记录数充足不代表总内存消耗已测；持续资源占用仍缺测。

### 25篇 job 容量模型

理想参照61篇/s 要求 Worker 每0.410秒处理25篇，76/102篇/s 分别0.329/0.245秒。0.42 connection-seconds/s 的条件示例，对满4篇约27.5ms/批，按25篇分7批约24.6ms/批。实测6满+1尾的占用上界合计34.977ms（加权4.997ms/批），墙钟35.068ms。加本轮新领取0.937ms，以及历史 Oban job UPDATE query_time2.761ms / queue_time11.243ms 作墙钟代理，模型约50.009ms/job。以领取墙钟减队列时间与历史 Oban query_time作为附加占用代理，总连接上界约38.67ms/job。

保守地维持历史 Dispatcher query_time112.125s/300s 与 Scanner/Oban background query_time75.091s/300s，且令 Preview 达到理想41次/s、单次历史 query_time23.44ms，其他角色占用查询代理共约1.585 connection-seconds/s。未计入 C1 可能释放的连接资源，也未将历史查询用时全部认定为真实持有时间。

| 参照 Stats 篇/s | 所需 Worker 周期 ms | 模型 Stats 最低直接占用下界 | 含领取/Oban 占用上界代理 | 2连接扣其他角色后余量代理 |
|---|---:|---:|---:|---:|
| 61 | 409.84 | 0.078 | 0.094 | 0.321 |
| 76 | 328.95 | 0.098 | 0.118 | 0.297 |
| 102 | 245.10 | 0.131 | 0.158 | 0.257 |

数值单位为 connection-seconds/s，其他角色占用及附加 Oban 数据来自历史不同竞争状态，只用于敏感性评估。如果正常 25篇 job 占用上界在共同负载下升至约172ms，61篇/s 在0.42连接预算下就没有剩余余量；76/102篇/s 对应约138/103ms。历史分散 Stats 的实际 query/queue 明显高于隔离 fixture，即使原单目标的本次低竞争样本也会推算出大幅容量余量。因此本轮证据证明正常集合 SQL 的服务成本有实质下降，连接是否被 Preview/Dispatcher 争用、锁等候、排队与前台吞吐在共同负载中的变化仍需要正式验证。不能由模型给出发布 p95/p99 或容量上限。

## 5. 结论与停止

正确性用例最终1/1通过（15.3s）；容量、上限及删除用例1/1通过（18.6s），容量正常批次没有重跑。首次正确性失败因提前删除投影后 GraphQL 公开状态读取拒绝成功确认，调整为先提交真实请求再注入缺行；另一次旧行号选择再次运行了正确性用例，证据保留，未运行容量。之后只为同目标第二事务、迟到失败及明确使用原 C1 非Stats Worker 补做 correctness-03，再补充离线目标错配检测并运行 correctness-04。容量测试使用的 `Stats` 与观测模块正常路径保持一致，最终测试文件仅在另一个正确性用例增加断言，容量代码块未变更。C2 离线关联增加目标错配检测，不参与容量计时。完整容量执行前文件快照未另行保存，保留原始执行日志与最终 SHA256，容量实验核心 SQL 与结果可独立核对。

建议在用户审核后申请一次原口径 Distributed 验证，以真实共同负载检查容量、前后台影响、公平性、积压、精确覆盖及观测容量。保留各原预算，不新增 Preview 阈值或更改资源。正式验证尚未启动。旧 P4.2 结论保持，不进入后续阶段。

## 复现命令及证据

从原隔离 checkout `backend/api` 执行独立定向入口。最终源文件行号分别为51和209：

```bash
MIX_ENV=test TEST_REF_ISOLATED=1 A0_C2_FOCUSED=1 \
  SCENARIO_GRAPHQL_DIR="$PWD/../../.playwright/interaction-a0/graphql" \
  mix test test/performance/interaction_a0/p4_2_c2/stats_test.exs:51 --include performance

MIX_ENV=test TEST_REF_ISOLATED=1 A0_C2_FOCUSED=1 \
  SCENARIO_GRAPHQL_DIR="$PWD/../../.playwright/interaction-a0/graphql" \
  mix test test/performance/interaction_a0/p4_2_c2/stats_test.exs:209 --include performance
```

原始目录 `.playwright/interaction-a0/p4-2-c2-focused-20261220-01/`：`correctness-01.log`、`correctness-02.log`、`capacity-01.log`（误选旧行号，实际正确性）、`capacity-02.log`（唯一容量对照）、`correctness-03.log`（双事务及迟到失败验收）、`correctness-04.log`（最终功能与离线目标错配验收）、`capacity-summary.json`（由原始 SQL/计时日志离线计算，可用 `python3 scripts/experiments/interaction-a0/p4-2-c2/summarize-capacity.py .playwright/interaction-a0/p4-2-c2-focused-20261220-01/capacity-02.log` 从 checkout 根目录复算，输出只读）、`manifest.json`（源码、证据与版本哈希）。测试进程结束，Repo 按 Runtime 恢复，专用 Oban/Scanner 随功能测试退出。隔离 test 库保留夹具、未消费的删除目标和容量侧 Preview 待办；均受各自目标范围隔离。历史数据未清理，未触碰共享服务。
