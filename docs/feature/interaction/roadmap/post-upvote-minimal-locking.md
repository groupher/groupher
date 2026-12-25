# Post 点赞与撤赞的热点锁审计和最小持锁施工方案

> 状态：superseded
>
> 后续施工以[Interaction 异步统计与批量消费施工方案](async-reaction-stats.md)为准。本文保留审计数据与归因方法，以下同步计数目标和 B 批次不再执行。

[现行合同](../README.md) · [演进索引](README.md) · [前序 SQL 方案](interaction-sql.md) · [后端 SQL 验收](../../../infra/tooling/backend-sql-performance.md) · [场景验收](../../../infra/tooling/acceptance/scenarios.md)

**目标是缩短同一篇 Post 的串行写入时间，减少后台重复争用，限制等待者占用连接。** 保留事实、计数、Bitmap、版本、指标快照、Receipt 和可靠交付意图的原子性。第一阶段保持 GraphQL、缓存和重放合同不变。

## 适用版本与结论

2026-12-18 审计的是前序施工分支 `dude/interaction-sql-optimization` 的 `b5735d348`。编写本文时 `dev` 位于 `27025a975`，尚未包含该版本。以下“现状”均指施工版。执行前先核对目标版本的实际调用链和压测入口。本文 B0～B8 独立编号，均未实施。范围仅限普通 Post 点赞、撤赞及直接关联的后台交付，不能外推到 Comment、Emotion 或 Collect。

前序优化使稳定点赞的事务前、事务内、提交后业务 SQL 从 16 / 10 / 5 变为 3 / 10 / 2。减少的 16 条全部在事务外。热点计数返回后仍有四次独立写入，等待这些写入的时间也会影响同篇文章的其他写入。另有两个后台路径重新锁定同一行。

### 正式持续窗口

真实 GraphQL Endpoint，本地按不同用户向同一篇已预热文章写入，分散组为 64 篇。并发 24，每轮 2 秒，顺序为候选 1、基准 1、候选 2、基准 2。吞吐只计窗口内已确认的变更。dispatch p95 包含已发送且在排空阶段完成的请求，单独报告 checkout。两轮均值为各窗口指标的算术平均，未合并请求重算分位数。

| 单热点指标         | 基准 1 / 2      | 候选 1 / 2      | 均值变化                    |
| ------------------ | --------------- | --------------- | --------------------------- |
| 变更/s             | 244.5 / 256.5   | 237.5 / 177.5   | 250.5 → 207.5，下降 17.2%   |
| dispatch p95（ms） | 262.36 / 186.17 | 355.41 / 489.77 | 224.27 → 422.59，上升 88.4% |
| checkout p95（ms） | 40.32 / 38.02   | 39.67 / 71.20   | 39.17 → 55.44，上升 41.5%   |

分散组吞吐从 253 / 228.5 提升到 344.5 / 454 变更/s。浏览器单次点赞 mutation 为 34 → 18 SQL，撤赞为 32 → 16。浏览器、压测 dispatch 和含事务控制语句的原生采样分别计数。正式窗口短且波动大，已观察到热点退化，尚不能解释新旧版差异的全部原因。

### 独立归因窗口

并发 24 的有限突发每组 128 次，采集开销与正式窗口不同。以下单位为 ms，各段 p95 不可相加。

| p95                   |  单热点 |   分散 |
| --------------------- | ------: | -----: |
| 总耗时（含 checkout） | 1019.71 | 125.50 |
| checkout              |  267.65 |  27.59 |
| 事务前 SQL            |  176.91 |  39.78 |
| 事务内 SQL            |  686.15 |  48.36 |
| 计数 SQL              |  650.06 |   5.48 |
| 计数返回至提交完成    |   27.16 |  25.15 |
| 提交后 SQL            |   12.39 |  11.14 |

- 热点计数返回至提交的 p50 / 均值 / p99 为 5.40 / 10.90 / 43.15 ms。最慢请求共 1657.33 ms，checkout 1.93 ms，计数 SQL 1397.03 ms，计数返回至提交 4.70 ms。按客户端时间戳，计数 SQL 期间另有 126 次提交完成。需验证排队顺序、重试和调度，不能由此断定数据库饥饿。
- 另一个持续采样窗口中，335 条锁等待观测里有 331 条位于计数写入，其中 transactionid 314 条、tuple 17 条。平均约 20 个数据库连接中有 11.82 个等待计数写。分散对照未观察到锁等待。采样会重复看到同一等待者，98.8% 代表观测占比，不能解释为请求比例或耗时比例。
- 部分阻塞者的最后语句为 MetricEvent、Outbox 或 Receipt，状态为 idle in transaction / ClientRead。需要区分应用准备、往返、数据库执行和提交成本。后台贡献尚无同窗口 job 与阻塞 PID 的完整关联。

### 如何复核

在包含前序提交的仓库读取历史记录，无需切换分支。

```sh
git show b5735d348:docs/feature/interaction/roadmap/interaction-sql-implementation.md
git show b5735d348:backend/api/test/performance/posts/vote_load_test.exs
```

前序正式压测记录见该报告 R3，原生 SQL 采样版本为 `b9d26ba6c`。本地临时证据包括 `/tmp/interaction-review-r3-*.ndjson`、`/tmp/interaction-hotspot-detail-c24.ndjson`、`/tmp/interaction-hotspot-live-4-c24.pg.ndjson` 及同名请求报告、施工工作树 `.playwright/scenarios/runs/85f48476eb20-1797587636137/sql/report.json`。临时文件可能过期，缺失时按 B0 重采。保留脱敏的逐条 SQL、时间戳、版本、配置和原始窗口标识。

## 前台逐节点审计

从 [GraphQL resolver](../../../../backend/api/lib/groupher_server_web/resolvers/cms/interactions.ex) 进入 Post 命令。下表按施工版成功路径排序。普通 SELECT 无显式行锁，DML 还会取得表级 ROW EXCLUSIVE 和约束检查需要的锁。表内重点列影响并发的行与唯一键。事务内已取得的行锁通常到最外层 COMMIT 或 ROLLBACK 才释放。

| 顺序与边界               | SQL 形状与正常次数                                                                          | 并发保护及依赖                                                         | 处置                                                                      |
| ------------------------ | ------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| 事务前，身份与 FrontDesk | users、communities、articles 各 SELECT 1 次                                                 | 定位身份和目标，无最终写授权                                           | 保留，构造参数可提前                                                      |
| BEGIN，Receipt Runner    | BEGIN，SELECT set_config 1 次                                                               | statement_timeout 和 lock_timeout 初始均 4 秒                          | 保留                                                                      |
| Receipt claim            | INSERT command_receipts ON CONFLICT DO NOTHING 1 次                                         | initiator_type、initiator_key、command_id 唯一键协调                   | 同事务保留。冲突时 SELECT FOR UPDATE 校验意图、过期与恢复                 |
| 新命令                   | SELECT set_config 1 次                                                                      | statement_timeout 改为 30 秒，lock_timeout 仍为 4 秒                   | 超时不作为提速手段                                                        |
| Gate + 事实              | INSERT article_upvotes SELECT … ON CONFLICT DO NOTHING RETURNING 或 DELETE … RETURNING 1 次 | Binding FOR KEY SHARE，点赞按用户和文章唯一键协调，撤赞锁目标事实行    | 保留 Gate 条件与事实同语句。仅 Binding 显式加锁，Lifecycle 按语句快照判断 |
| 指标上下文               | SELECT article_bindings JOIN 文章、作者 LEFT JOIN participant 1 次                          | 获取绑定、作者、参与者身份                                             | 已在计数前                                                                |
| 新参与者                 | 缺失时 SELECT、INSERT article_participants 各 1 次，冲突可补读                              | article_id、user_id 唯一键                                             | 已在计数前，独立评估重复读取                                              |
| **热点起点**             | INSERT post_reaction_infos ON CONFLICT DO UPDATE 或 UPDATE … RETURNING 1 次                 | 同文章行互斥，非键更新通常相当于 NO KEY UPDATE，首次建行还有唯一键协调 | 保留 count、Bitmap、revision、snapshot 时间原子更新，首建额外 UPDATE 校时 |
| MetricEvent              | INSERT analysis_metric_events ON CONFLICT DO NOTHING 1 次                                   | operation_id、metric 去重，依赖 total_after、revision、occurred_at     | 与计数合并，禁止事后读最新值替代                                          |
| Outbox                   | INSERT outbox_events … RETURNING 1 次，冲突时复核                                           | event、资源和 dedupe_key 去重，Post 通过 wakeup_pending 延迟调度       | 可移到计数前，仍在同一事务                                                |
| Confirmation 与 Receipt  | 编解码、校验，UPDATE command_receipts 1 次                                                  | 只依赖目标、操作和事实结果                                             | 可提前，未提交不得对外确认                                                |
| CommandEvent             | 有请求元数据时 INSERT log_events 1 次，事务内使用 savepoint 模式                            | Observer 记录 committed，存在 dropped 分支                             | 先核对可靠性再移出                                                        |
| **热点结束**             | COMMIT 1 次                                                                                 | 释放事务锁，事实和交付意图一起可见                                     | 失败整体回滚                                                              |
| 提交后，CommandResult    | 以 article_bindings、article_stats 为根各 SELECT 1 次                                       | 公共路径与统计、私人状态按各自版本返回                                 | 保留提交后读取与错误恢复                                                  |

**分支不能混算。** 零行变更要复核目标状态与 Gate 拒绝原因。确认 UNCHANGED 时完成 Receipt 和日志，跳过计数、指标及交付。相同命令重放读取原确认并记录 recovered，跳过业务写入，重新读取当前结果。提交后读取失败仍可用原 ID 恢复。回滚日志在原事务外处理。

### 各节点距提交的实测时间

由原生样本的 completedNative 相减，单位 ms，每列一个请求。数值为该节点 SQL 完成至 COMMIT 完成的剩余时间，区间嵌套，不能相加。它漏掉语句内部获锁至返回的部分，也包含提交响应传输，不能作为精确持锁时长。计数 SQL 本身也包含等待。

| 完成节点              | 首次点赞 | 稳定点赞 | 撤赞 |
| --------------------- | -------: | -------: | ---: |
| Receipt claim         |    14.12 |    31.26 | 5.42 |
| 事实写入与 Binding 锁 |     9.49 |    26.42 | 2.80 |
| Metric Context        |     8.80 |    25.64 | 2.44 |
| Participant INSERT    |     7.88 |        — |    — |
| 计数                  |     4.41 |    24.34 | 1.92 |
| 首建补写时间          |     3.98 |        — |    — |
| MetricEvent           |     2.59 |     2.92 | 1.41 |
| Outbox                |     1.43 |     1.60 | 0.71 |
| Receipt finalize      |     1.09 |     0.79 | 0.45 |
| CommandEvent          |     0.15 |     0.18 | 0.13 |

稳定样本的 MetricEvent 单条 query 时间为 19.17 ms。合并往返仍要支付实际写入成本，B4 需要另查该语句长尾。

## 后台事务与共享锁

| 节点                             | 事务、SQL 和锁                                                                                                                           | 与前台的关系                                                            |
| -------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| Outbox 调度和认领                | 已提交事件由调度器唤醒 Oban，按 event_id 认领，事件行 FOR UPDATE，另记租约与完成状态                                                     | 前台只等待可靠意图落库。认领、入队、执行、重试分开计数                  |
| Preview 请求 checkpoint          | 条件 UPDATE 事件的 preview_requested_at，SELECT ReactionInfo FOR UPDATE，查询 Batch。缺失时调度 job、写 Batch 并登记缓存失效，同事务提交 | 每个首次处理的事件都可能再锁计数行。250 ms 合并刷新仍保留逐事件申请成本 |
| Ticket 与 Achievement checkpoint | 另一事务条件 UPDATE projections_applied_at，写 Ticket intent，点赞时增加作者成就，撤赞跳过                                               | 前一事务已释放计数锁。作者行竞争另计                                    |
| 通知与后续交付                   | 点赞复核公开上下文，按作者和操作者处理通知与订阅，撤赞跳过点赞通知，随后搜索同步、缓存清理和交付确认                                     | 保留去重、失败重试和不可见目标处理                                      |
| Preview 刷新                     | 事务内查 Batch，依次锁 ReactionInfo、Batch FOR UPDATE，查成员，变化时更新列表和 preview revision，删除 Batch 并登记失效                  | 第二处共享行竞争。恢复和重新生成也需遵守协调协议                        |

施工版源码以 `backend/api/lib/groupher_server/` 为根。核对 `cms/command/receipt/{runner,store}.ex`、`cms/gate/access/query.ex`、`cms/interactions/{reactions/upvote,projection/sync,effects,post_upvote_delivery}.ex`、`analysis/metric_event/persist.ex`、`cms/outbox/workflow/interaction.ex`、`cms/interactions/member_previews/{workflow,projection}.ex` 和 `observer/logs/persist.ex`。预览原有恢复语义见[并发写入与成员预览](../../../migrations/reaction-locks-and-member-previews.md)。

## 目标顺序

```text
事务外      身份、目标定位、静态校验
BEGIN       超时设置 → Receipt claim → Gate 与事实写入
锁前        确定 outcome → 上下文与 Participant → Confirmation 校验与 finalize
            → Outbox 可靠意图 → 准备 MetricEvent 静态字段
热点区间    Counter RETURNING → 同语句写 MetricEvent → COMMIT
提交后      按日志合同记录 CommandEvent → 公共与私人快照 → GraphQL 返回
异步        Outbox 交付 → 独立预览协调、Ticket、成就、通知、搜索和缓存
```

这里的“锁前”特指取得文章计数行锁之前。提前写入会延长部分独立记录的事务内存续时间，必须检查同命令、同用户及清理任务的反向锁顺序。目标顺序适用于稳定 CHANGED 路径，前提是 B2～B4 的合同验证通过。首建校时、重放、拒绝和失败分支单独验收。

## 分批施工与验收

建议顺序为 B0 → B1 → B2 → B3 → B4 → B5 → B6 → B7。各批独立保留前后窗口，只叠加已验证有效的改动。依赖列明硬前提，B3 合同未决时仍可测 B4。B8 暂缓。

### B0　补齐基准与归因

- **范围**　沿用前序 vote_load_test、SQL capture 和 PostgreSQL 采样。按 request_id、commandId、operation_ref、连接 PID、事务、event_id、job ID 与 attempt 关联。补齐入队、checkout、BEGIN、各 SQL、锁等待开始与结束、COMMIT、返回和后台追平时间。缺少精确获锁时刻时报告采样区间与代理值。
- **依赖**　确认前序基准和候选 SHA、补丁、隔离库、字段集、预热及队列配置。先核对脚本确实运行目标源码。
- **预期收益**　分离计数等待、持锁工作、连接排队、后台竞争和应用调度成本，不计性能收益。
- **验收**　按下文矩阵交付两版同口径窗口、逐条 SQL 指纹与次数、慢请求时间线、阻塞链和后台对账表。列出未归因比例与缺失字段。对比队列启停和独立轻量探针，明确哪些差异仍无法解释。无法归因的阶段不得宣称已优化。

### B1　把 Outbox 和静态准备移到计数前

- **范围**　调整 Post 专用 record_post_upvote 顺序。在事实确认 CHANGED 且作者、社区、操作者和 operation_ref 已确定后，校验并写入 Outbox，预构造指标静态字段。保留 deferred wakeup。
- **依赖**　B0。确认 payload、去重和消费顺序不依赖计数结果或插入时间。复核重试、清理与反向锁顺序。
- **预期收益**　稳定路径计数返回后的独立业务 SQL 从 4 降到 3，移出事件构造、校验和一次往返。总写入数不变。
- **验收**　逐条记录证明事件先于计数且提交前不可消费。注入计数、指标失败，事实、Receipt、Outbox 全部回滚。成功只生成一份交付意图，重复操作无新增。比较持锁代理值与同命令等待。

### B2　提前完成 Receipt 确认

- **范围**　先在 Post 专用流程分离事实结果与后续投影。仅由 target_id、target_type、operation、outcome 构造并验证 Confirmation，提前 finalize，后续步骤仍由同一最外层事务控制。不得提前向客户端返回成功。
- **依赖**　B0 的命令对账与故障注入。先确认 Runner 的编码、解码、版本、execution_result 及失败回滚语义。若修改共享 Pipeline，枚举所有受影响命令并逐一回归。
- **预期收益**　再移出一次 Receipt UPDATE 及编解码。叠加 B1 后计数返回后剩 2 次独立业务写入。
- **验收**　同 ID 并发、不同意图冲突、过期、UNCHANGED、交错重放均符合原合同。finalize 后强制投影失败，无成功回执泄漏。提交后结果读取失败可恢复原 outcome 和当前快照。记录 Receipt 自身锁等待与死锁情况。

### B3　明确 CommandEvent 可靠性并缩短日志占锁

- **范围**　核对 Runner、CommandEvents、Observer、对账消费者。允许丢失的观测日志可在最外层提交成功后、HTTP 返回前同步记录。若要求可靠对账，先证明能用持久化依据恢复每次请求的日志，否则保留原事务内记录。不得用无保障的异步任务替代。
- **依赖**　B0。明确 committed、recovered、rolled_back、unknown 的归属、耗时定义、丢失容忍度及重复记录处理。Receipt 本身无法重建每次重放的请求信息。
- **预期收益**　允许迁移时移出一次日志写入和 savepoint 相关工作。叠加 B1、B2 后只剩 MetricEvent。提交后同步记录仍计入请求耗时。
- **验收**　测试提交失败、提交后进程中断、日志库异常和重放。不得出现回滚却记成功、日志失败触发二次业务写入。按约定验证恢复或 dropped 观测及命令矩阵。无法满足可靠性时记录保留原因，撤销本批收益预期。

### B4　合并计数与指标写入

- **范围**　通过数据修改 CTE 将计数 UPSERT 或撤赞 UPDATE 的 RETURNING 传给 MetricEvent INSERT，返回足够信息区分计数零行、指标去重和写入失败。保留用户 Bitmap、递增版本、非负计数与数据库快照时间。首次建行先保留独立校时分支，避免在同一语句二次更新同一行。
- **依赖**　B0 的计数与指标分段证据，B1 的静态参数准备。核对 Analysis 校验、去重键和错误映射。先查指标自身慢写，区分往返、索引、约束和存储等待。
- **预期收益**　稳定路径消除计数与指标之间一次应用往返。B1～B3 全部生效时，热点内由 5 次独立业务 SQL 降到 1 次，再提交。实际数据库仍写两张表。
- **验收**　逐 revision 对账 total_after、fact_id、operation_id、occurred_at 和 Bitmap。覆盖首建并发、竞争事务回滚后跨小时、撤赞归零、投影缺失、指标冲突与失败回滚。分别报告首建与稳定路径，比较执行计划、计数语句总耗时、阻塞者占用与提交间隔，防止仅把时间移入合并语句。

### B5　解除 Preview 请求对计数行的依赖

- **范围**　先评估复用 MemberPreviewBatch 和 Outbox checkpoint。以目标、反应类型唯一键原子登记待刷新版本，合并已有批次。请求登记与 preview_requested_at 同事务。申请时不再锁 ReactionInfo。
- **依赖**　B0 的实际 job 和锁归因。先定义请求版本、已发布版本和唯一待办的关系。当前刷新会删除 Batch，必须先使刷新端能识别新请求并条件清理，再撤掉申请锁。若无法独立保持正确性，与 B6 同次切换。
- **预期收益**　普通每事件预览申请对计数行的显式加锁从 1 次降到 0。批次写竞争和实际 job 数另测。
- **验收**　覆盖重复、乱序、刷新中新增申请、并发建批、调度失败、任务丢失和恢复扫描。请求不会被旧批次删除，不产生无界重复 job。以实际执行数、每批合并量、待办年龄和停写后追平验证。

### B6　独立发布 MemberPreview

- **范围**　将成员查询与比较移出共享计数行锁。优先复用现有批次协调，在短事务校验 generation，条件发布列表与 preview revision，原子处理待办和失效意图。若仍需更新同一物理行，单列最终 UPDATE 的锁成本。只有证据支持时才拆独立预览存储。
- **依赖**　B5 的并发协议。核对生成、恢复、资料刷新、列表及直读消费者。若变更存储，先列出迁移、首次生成、停写排空、读写切换和恢复步骤。
- **预期收益**　移除查成员、比较、清理批次期间的计数行锁。独立存储后才可宣称预览发布完全不接触计数行。
- **验收**　旧结果不能覆盖新结果，刷新期间变更必须再调度。无变化不虚增版本。对账前五成员顺序、pending、版本、缓存失效、跨社区和私人隔离。真实队列下记录前台阻塞、最老待办、重试和自动追平时间，禁止手动同步代替。

### B7　单文章有界准入与公平性

- **范围**　在获取文章身份后、长期占用连接前，对同文章写事务比较并发上限 1、2、4、8 和无限制。测量等待顺序、取消、超时、队列上限、异常释放和多实例行为。数据库继续保证正确性。
- **依赖**　B0，先在已保留的锁优化版本复测。仅在连接挤占或长尾仍明显时实施。现有测试在 dispatch 前 checkout，需补充能在占用连接前排队的真实入口测量，保留原对照。
- **预期收益**　减少等待热点锁的连接，保护无关请求，降低极慢请求发生率。准入本身不增加计数行服务容量。
- **验收**　总耗时从进入队列算起，报告 p95、p99、最大等待、后到先完成次数、拒绝率、超时率、有效吞吐与独立探针。不可通过丢弃请求或移出计时窗口达标。验证不同文章互不串行，重放和未决恢复语义不变。

### B8　暂缓变更计数一致性

- **范围**　只在现有强一致方案仍达不到已确认容量目标时，另案比较分片计数、异步聚合和读取代价。本轮不实施。
- **依赖**　B0～B7 中适用批次的复测与瓶颈证据，产品明确允许的计数、私人状态、版本及指标一致性边界。
- **预期收益**　可能突破单行串行容量，代价包括合并读取、版本排序和修复成本。暂不承诺数字。
- **验收**　另案需提供相同负载对照、正确性模型、滞后上界、故障恢复、迁移和回退方案。未达到启动条件时记录暂缓，不阻塞前述交付。

## 统一验收与保留条件

1. **冻结版本和场景。** 记录 SHA、补丁、数据库与连接池、请求字段、测试适配器、预热和供给。使用 `pnpm scenario:run post.upvote post.undo-upvote --check sql` 对照首建、稳定、新参与者、重复、撤赞和重放。核对场景登记与原始返回。补齐事务中准入变化、解绑、同用户交错、同 ID 重试和故障注入。
2. **分开性能与诊断。** 正式窗口按并发 4、12、24，对照单文章、64 篇分散及热点叠加普通读取。固定预热与监测开销，建议每窗口至少 30 秒、至少 3 对交错轮次，先校准供给。独立诊断再开逐条 SQL 与锁采样。记录已接收、已发送、排空、未发送、拒绝、失败、未决和实际 CHANGED，报告每轮数据与波动。
3. **检验后台。** 独立比较队列正常与暂停，列清实际启用的 worker。跟踪每个 job 的 attempt、SQL、锁、批次和失败。停写后自然追平，实读核对事实、计数、Bitmap、revision、Receipt、指标、Outbox、预览与副作用。浏览器按相同字段与布局比较完整点击，单列轮询和 Ticket Feedback。
4. **按批决策。** 正确性失败立即停止叠加，回退该批候选并复核。性能无稳定收益时记录保留成本和理由。每批交付前后 SQL、锁区间、同一慢请求时间线、吞吐与尾延迟、后台成本和覆盖缺口。变更表结构须先演练切换与恢复。全部目标先按 report-only 报告，可比性确认后再讨论严格预算。

### 建议目标，尚未验证

| 热点并发 24                        | 历史候选 | 前台 B1～B4 | 完整方案 |
| ---------------------------------- | -------: | ----------: | -------: |
| 有效变更/s                         |    207.5 |        ≥260 |     ≥320 |
| dispatch p95（ms）                 |   422.59 |        ≤280 |     ≤180 |
| checkout p95（ms）                 |    55.44 |         ≤40 |      ≤20 |
| 计数返回至提交 p95（独立诊断，ms） |    27.16 |         ≤15 |      ≤10 |

B4 后计数返回点已经变化，必须同时对比完整串行区间、阻塞采样和端到端延迟。B7 后另计准入等待。分散吞吐与独立探针不得出现可复现的退化，事实不一致和无法恢复的未决命令均为零。若实际串行服务时间缩短 20%，仅在其他资源充足时理论容量才可能提高 25%。不能用 SQL 条数或返回至提交的代理值直接换算收益。
