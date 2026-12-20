# P4.2 发布链路候选：C1 与精确覆盖观测

> 状态：historical


状态：隔离候选，未进行正式性能验收。保留 [P4.2 修正版](../p4-2-revision/README.md) 的冻结结论和全部证据。C2 只有[详细设计](C2-multi-target-stats-design.md)。

## 目的和版本

基准 HEAD `27025a9753034cdaa73a4b31097c2248b8844998`，`dude/interaction-async-a0`，原 A0 checkout。核对 P4.2 revision 冻结合同中的 40 项源码哈希全部一致。候选在 `scripts/experiments/interaction-a0/p4-2-publication/`，定向测试在 `backend/api/test/performance/interaction_a0/p4_2_publication/`。复用登记的 `groupher_groupher_d6af7f10_d6af7f107ce11860_test`，测试前遇到非归属库会停止。没有修改任何生产实现、正式 schema、历史冻结文件或调度资源。本轮不加载旧持续跑控制器，也不运行整个持续测试文件。C2 实施数与正式性能窗口数均为零。

## C1

Dispatcher 保留源事件领取 `FOR UPDATE SKIP LOCKED`、Stats Todo 批量写入及源事件确认的原子事务。对实际领取的目标去重并稳定排序后，调用一个多行 `Repo.insert_all`，`ON CONFLICT` 每个目标将 requested 加一，从已结清状态转为待办时更新 oldest_at，其他情况下保留 oldest_at。已有 applied、members、revision 保持。返回 article_id/requested 作为交接覆盖凭证。空批不操作 Preview 表。逐目标的初始时间取同一个批次时刻，源事件发生时间和预览待办年龄语义沿用既有定义。

历史分散窗的 38,347 次 UPSERT、85.69 秒累计 query_time 与 692 个 Dispatcher job 来自冻结原始报告。假设每个 job 都有实际事件，集合写入数量预计最多 692；空批会进一步减少。这个换算只评价往返规模，不能作为累计时间节省估计。

## 覆盖观测合同

- 请求入口以原每 lane 从索引0开始每100次一条的规则，在调用前记录 monotonic 时间及稳定 commandId。请求返回记录真实成功标志。定向测试使用明确的样本索引，不产生持续流量。源事件 SQL 结束后的时刻作为前台事务提交下界，对应成功 COMMIT telemetry 的回调为上界。真实提交点在此区间内。
- 派发记录本批实际领取的数值源主键和目标、实际 UPSERT 返回的 generation，成功事务返回后发布至 ETS；事后通过 receipts 的 operation_ref 对应事件 UUID。记录领取结束及提交区间、scope、job 和序列号。
- Stats 单目标 Publisher 沿用冻结路径，读取 Todo 时额外带出实际 event_id（源行主键），将实际确认集及 revision 放入本地候选凭证。仅外层 ConsumerProgress 成功事务且观察到成功 COMMIT 才入成功记录。回滚记录单列失败，不能覆盖任何事件。
- Preview 单目标 Publisher 使用持锁读取的 requested，凭证包含本次真实覆盖的 applied generation、revision、changed。离线按目标选最小且不低于派发 generation 的成功凭证，能够关联同批多事件、多代合并、revision 未变化；以 generation 排序消除回调到达顺序影响。Stats 按实际事件集合进行关联，检测重复确认。
- 收集器为有界 ETS，默认最多 25,000 条批次/样本记录。达到上限显式累计 dropped。批次本身有原领取上限，每条发布数据可包含一批实际事件主键，无逐事件额外 SQL、同步写盘或后台任务信号。离线再建立事件及 generation 映射。缺失 commit、未知身份、缺覆盖、重复及反序均需保留；出现丢失时不可判时效通过。

计时统一使用当前 BEAM 的 monotonic 微秒。业务 UTC 与探针观测时间不用于推定精确提交点。前台提交区间 `[F_l,F_u]`、出版提交区间 `[P_l,P_u]` 得到保守覆盖延迟区间 `[max(0,P_l-F_u),P_u-F_l]`；同时保留请求开始及返回至发布区间。查询 Telemetry 的 query_time/queue_time、BEGIN 返回、事务前调用、job 进入、目标领取完成、目标轮转到达与提交回调分别记录。提交回调可滞后，估计的 COMMIT SQL 开始时间仅诊断使用。正在运行的 job 等待时间、数据库精确锁取得/释放及事务内连接持有的精确时间缺测。手工定向步骤的 job 字段为空，后台自动发布则记录具体 job_id。

本次证据覆盖隔离实验投影在事务提交后的可读性。最终直接读取 Fact、Stats、Preview 和实际前五名成员结果进行对账；未验证生产 GraphQL 头像从该实验表读取或客户端用户可见的完整时间。

## 复现边界

仅在该隔离 checkout 的 backend/api 目录运行一次独立定向入口。确认管理目标后，测试自动准备并恢复 Repo，专用 scope 及明确 fixture ID 约束后台任务。历史实验残留不清理。所有原始尝试如实保留在 `.playwright/interaction-a0/p4-2-publication-focused-20261220-01/`。

```bash
MIX_ENV=test TEST_REF_ISOLATED=1 A0_PUBLICATION_FOCUSED=1 \
  SCENARIO_GRAPHQL_DIR="$PWD/../../.playwright/interaction-a0/graphql" \
  mix test test/performance/interaction_a0/p4_2_publication/publication_test.exs --include performance
```

后续若用户授权新正式窗口，须由新的独立候选控制器在原 lane 调用处使用 Coverage.request、候选 Scanner，冻结明确的样本数和证据容量，正式结束后一次离线关联原始样本。当前仅交付非计时入口，不创建可启动正式窗口的控制器。原冻结阈值继续有效，Stats p95/p99 1/2 秒，Preview 1.5/3 秒，最老待办5秒，停写10秒，原增长、公平、正确性及资源条件保持。

## 定向结果

最终尝试 06，1/1 通过，ExUnit 22.5 秒（包含夹具、确定性交错、自动排空和事后对账）。尝试 01 因事务 telemetry 记录使用小写命令未建立覆盖关联而失败。尝试 03 因测试用 Elixir 通用结构体顺序比较 DateTime 跨秒而失败，改用 DateTime.compare 后通过。尝试 02、04、05 均通过，各次原始日志逐一保留。最终版本再次通过，40 项旧冻结源码哈希无变化。

| 相同输入，4 个有效变化、3 个目标 | 冻结旧路径 | C1 |
| --- | ---: | ---: |
| Preview UPSERT SQL | 3 | 1 |
| 受影响目标行 | 3 | 3 |
| 派发事务 SQL 总数 | 8 | 6 |
| UPSERT 累计 query_time | 2,228 µs | 435 µs |
| 派发事务累计 queue_time | 16 µs | 14 µs |
| 初始请求 generation | 每目标 1 | 每目标 1 |

SQL 代表形态为三组 `INSERT ... VALUES (...)` 变为单个 `INSERT ... VALUES (...), (...), (...) ON CONFLICT (article_id) DO UPDATE SET requested = requested + 1, oldest_at = CASE ... END RETURNING article_id, requested`。实际 Ecto 生成语句、计时和行数见最终日志；事务内 UPSERT 无单独 queue_time 样本，连接等待发生在事务领取阶段。小样本查询耗时受执行顺序和缓存影响，数值不推断正式负载收益。

最终候选成功派发 4 个非空批次，每个批次仅推进一次集合 UPSERT。空批 0 条，单目标 1 条。覆盖共 8 个实际变化，旧对照另有 4 个实际变化，明确使用独立 scope 和夹具。注入派发、Stats、Preview 提交前回滚各一次，三条失败观察记录均未混入成功覆盖，随后自动恢复。持 Preview 行锁时并发派发等待，释放后新增 generation 没有覆盖已确认的成员或 revision。最后两次加撤净零共同映射 generation 4，首次覆盖 applied=4，而 members 与 revision 均未变化（revision 2）。逆转证据回调顺序关联得到相同确认结果。

| 观测与对账 | 候选 |
| --- | ---: |
| 固定成功请求样本 | 8 |
| Stats / Preview 成功精确覆盖 | 8 / 8 |
| 未覆盖 / 未解析 / 丢失 / 重复 / 异常顺序 | 0 / 0 / 0 / 0 / 0 |
| Stats 正常发布 | 3 次，每次 17 条 SQL |
| Preview 正常发布 | 5 次，每次 9 条 SQL |
| 故障回滚记录 | 3 |
| 最终目标成员数 | 0、1、1 |
| 最终 Stats Todo、Preview generation | 全部确认 |

最终样本中，Stats 提交区间推得覆盖下界/上界范围约 805–1,308ms，Preview 约 7–1,287ms。人为保持锁、注入回滚、在最终停止输入后才启动自动消费者等步骤影响这些时间。它们只用来证明关联和计时逻辑。示例：最后一对净零变化映射同一派发批次19，两条事件分别覆盖于 Stats revision 1（job 9076）和 Preview applied 4（job 9077）。对应请求至 Stats 的提交延迟区间约 804.651–807.008ms、830.858–832.807ms，至 Preview 约 813.745–816.248ms、839.952–842.047ms。另有因持锁测试而上界显著宽于下界的样本，保留原始区间。

最终冻结观测中，已保留行的 query callback 内部计时累计 800µs，ETS 插入与容量判断累计 115µs（同时含对照请求记录和失败记录）。这是部分采集本身的开销，不包含所有映射构造、Telemetry 分派、后台进程调度及内存分配；未做持续负载的采样开关对照，实际资源影响仍需正式验收。现有 Publisher 对照和候选实测 SQL 数一致，Stats 每目标17、Preview每目标9，采集未增加逐事件 SQL。

源码、定向测试、实际原始日志 SHA256 及历史冻结核对结果见原始目录的 `manifest.json`。测试进程结束，Repo 按 Runtime 恢复，专用 Oban 和 Scanner 随测试退出。隔离 test 库保留定向夹具与各次失败证据，旧对照及中途失败夹具不会进入其他 scope；未删除历史数据。未启动 Analysis（此次只核对发布链路），不将本轮结果视为三消费者持续负载验收。没有新增正式性能窗口，C2 无代码实施。
