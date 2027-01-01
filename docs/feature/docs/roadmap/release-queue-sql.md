# Doc 发布全链路 SQL 重构

> 2026-12-18，设计待实施。当前合同见 [Docs](../README.md)。本文覆盖从 Dash 点击发布到公开读回、命令重放及后台交付。

后续实施批次与验收统一见 [Docs 架构重构方案](architecture-refactor.md)。本文保留历史单篇 GraphQL 样本、1/10/50 篇采样入口及原始优化建议。

## 一篇文档为什么执行 276 条 SQL

[PR #646 的 CI 样本](https://github.com/groupher/groupher/actions/runs/50087235238)来自提交 `2a05cbe71`。站点所有者发布一篇队列草稿，包含目录变更。首次请求有 225 次 SELECT、23 次 INSERT、16 次 UPDATE、12 次 DELETE，另有 BEGIN、COMMIT。265 条在事务内。同一命令重放共 14 条。查询累计约 80.2 ms，单次样本不能代表生产 p95。

[Dash 发布按钮](../../../../frontend/core/unit/DsbThread/CMS/Docs/ActionSnackbar/Publish/usePublishQueue.ts)检查队列、审批和编辑状态，由 executeCommand 携带 commandId 和 queueRevision 发起 [ReleaseDocsQueue](../../../../frontend/core/unit/DsbThread/schema/docs.ts)，只取 releaseId 和 queueRevision。成功后刷新队列、侧栏和未修改的草稿，失败后刷新队列。上述追加请求、夹具准备、独立游客读回和后台任务均在 276 条之外。浏览器验收要分别记录这些窗口。

[Resolver](../../../../backend/api/lib/groupher_server_web/resolvers/cms/docs.ex) 进入 CMS.release_docs_queue。[ReleaseQueue](../../../../backend/api/lib/groupher_server/cms/doc_tree/commands/release_queue.ex) 负责回执、站点 Gate 和事务，调用 [QueueRelease.run](../../../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue_release.ex)。下表以原始 SQL 记录顺序对照源码划分，序号包含事务边界，第 6 和 272 条为事务控制。阶段归属由执行顺序推断，同指纹不保证参数相同。

| 记录序号 | 阶段                                        | SQL | SELECT |
| -------- | ------------------------------------------- | --: | -----: |
| 1–5      | 身份与社区                                  |   5 |      4 |
| 7–91     | 回执、队列、授权、审批计划、快照和编号      |  85 |     77 |
| 92–137   | 切换公开版本、对齐默认工作副本              |  46 |     44 |
| 138–161  | 统计、生命周期、提及、审核和活动            |  24 |     12 |
| 162–200  | 公开树、Ticket 可见性、计数、Release 和事件 |  39 |     24 |
| 201–269  | 核对发布结果、消费队列和清理工作副本        |  69 |     58 |
| 270–271  | 回执确认与 Observer Logs                    |   2 |      0 |
| 273–278  | 返回前的权限与已封存 Release 检查           |   6 |      6 |

## 重复读取从哪里产生

1. [Dequeue.load_locked](../../../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue/dequeue.ex) 批量锁定文章、绑定、队列成员、工作副本和来源快照。返回的 row 只保留 article、member、copy。后续 authorize_docs 重读文章，select_publications 逐篇再查 Binding 和公开头。授权还覆盖目录变更波及的文章，只应补取集合差集。
2. [SelectPublic](../../../../backend/api/lib/groupher_server/cms/doc_tree/publish/select_public.ex) 与 [AlignDefault](../../../../backend/api/lib/groupher_server/cms/doc_tree/publish/align_default.ex) 各自检查队列、读取操作者，再调用 [Save.lock_member](../../../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue/save.ex)。独立入口的准备工作在组合事务里重复执行。
3. [ContentState.load](../../../../backend/api/lib/groupher_server/cms/doc_tree/publish/content_state.ex) 每次验证文章类型，再读专属字段、标签、封面、附件和正文。默认稿、队列稿、来源快照、已发布快照有不同版本语义。应按内容所属类型、ID 和版本复用，按文章 ID 合并会破坏三方比较。
4. select_publications 把已选对象压缩为 ID，enqueue_release_events 又批量获取 Article、Snapshot 和 Binding。[Consume.release](../../../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue/consume.ex) 再次调用 Dequeue.load_locked，核对公开版本并清理工作副本。首轮观察到同一文章查询指纹 23 次、正文 17 次、队列 8 次。需要用阶段标记和请求内匿名对象标识核对实际重读次数。

## 实施顺序

| 批次         | 交付和边界                                                                                                                             | 验收                                                                                                     |
| ------------ | -------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| 0 取证       | 补 1、10、50 篇固定夹具，分别采首次、重放、审批通过、混合目录变更。关联浏览器请求、事务和 Outbox                                       | 逐阶段记录 SQL、行数、查询和排队时间、锁等待、持锁时长和请求 p95。区分每站点固定开销与逐篇增长           |
| 1 资源传递   | 沿用 ReleaseQueue 事务。扩展已锁定成员，携带绑定、默认稿、来源快照和权限所需身份。发布后向事件阶段传更新后的文章、已编号绑定与已选快照 | 取消逐篇 Binding 回查及事件组装重读。覆盖新增、更新、删除和纯目录发布                                    |
| 2 发布与对齐 | 将独立入口的资源准备与已锁定资源上的业务操作拆开。统一锁顺序，公开头在实际切换时按预期版本检查。复用已选快照及内容，写入后传递新版本   | 保留站点及逐文档权限、审批来源、生命周期和版本冲突。旧 revision、并发修改、跨站点绑定错配直接失败并回滚  |
| 3 消费与清理 | 传递已封存 Release、树变更、发布结果及对齐后的最新副本。核对完整成员集合和公开指针，按批次读取缺项                                     | 保留未合并修改和冲突副本。失败注入覆盖公开树、Release、Outbox、清理及回执，任何一步失败都不能部分发布    |
| 4 验收与预算 | 用相同工具链重测各规模，独立核对游客目录与正文、Ticket 可见性、提及、计数、审核和通知。重放按回执恢复并重新核对读取权限                | 同一命令只产生一份 Release，后台重试无重复效果，停写后能追平。收集多轮稳定结果后再设置绝对上限和规模增量 |

每批独立比较并可单独回退。事务内复用只覆盖同一站点、同一授权范围和同一版本。写入条件不成立即返回现有冲突错误。保留公开头、目录、生命周期、Release、可靠事件意图与回执的原子性。事务外重放不得依赖上一次请求的内存对象。

## 可执行验收

按[场景验收指南](../../../infra/tooling/acceptance/scenarios.md)使用当前 checkout 经 Dev Hub 核验并迁移的托管测试库，或 CI 专用隔离库，在仓库根目录运行 `pnpm scenario:run doc.publish --check sql`。普通本地库会被采样保护拒绝。查看命令输出目录的 `sql/sql.ndjson` 和 `sql/report.json`。

[场景用例](../../../../backend/api/test/performance/docs/release_test.exs)和[样本清单](../../../../scenarios/sql-samples.json)保留单篇，并依次覆盖 1、10、50 篇。各规模独立创建站点及默认 collection，先保存正文，再一次整队入队。站点所有者通过当前 `ReleaseDocsQueue` GraphQL 合同携带 `collectionId` 首次发布含目录变更的草稿，再用同一 `commandId` 和原始 `queueRevision` 重放。核对返回值相同、唯一封存记录、全部公开标题和最后一篇的游客正文。游客目录查询同样显式指定该 collection。

### 报告口径与可比性

- 每组输出首次、重放两条样本，维度为 `identity: owner`、`size: 1/10/50`、`attempt: first/replay`，共六条。首次和重放的 SQL、SELECT、查询耗时、排队耗时和请求窗口 `elapsedUs` 由现有采样器记录。
- 首次样本额外记录 `pre-tx-sql`、`tx-sql`、`tx-select`、`post-tx-sql`。`tx-sql` 包含 BEGIN、COMMIT；通用 `sql-count` 不含事务控制。用例核对只有一对事务边界。
- 10、50 篇按相邻规模差分报告 `tx-from-size`、`tx-sql-per-page` 和 `tx-fixed-estimate`。截距只是估算，不是空队列实测，也不是预算。
- 游客目录和最后一篇详情独立采样，次数记录为 `guest-tree-sql`、`guest-doc-sql`，请求耗时记录为 `guest-tree-us`、`guest-doc-us`。夹具准备、独立断言、游客读回、浏览器刷新及后台交付均不计入首次 Mutation 窗口。
- 沿用[单篇观察策略](../../../../scenarios/budgets/sql.json)，不增加严格预算或多篇数值上限。新增规模在缺少可比目标样本时标为不可比。比较必须固定数据库、工具链、夹具、执行顺序和采样窗口；场景用例摘要或 GraphQL 文档变化时，以报告的可比性判定为准。

### 本地三轮采样

基于 `61456c955` 和本批未提交改动（场景 revision `740f6d68127d`），采用 PostgreSQL 14.23 独立测试库、Elixir 1.20.5、OTP 29 和 Bun 1.5.0。三轮均按 1、10、50 篇顺序执行。下表的 SQL 次数三轮一致，耗时为请求窗口中位数。

| 篇数 | 首次 sql-count | 首次 tx-sql | 重放 sql-count | 首次耗时 ms | 重放耗时 ms |
| ---: | -------------: | ----------: | -------------: | ----------: | ----------: |
|    1 |            214 |         203 |             16 |     296.198 |       9.530 |
|   10 |            214 |         203 |             16 |     130.024 |       4.343 |
|   50 |            220 |         209 |             16 |     574.169 |       9.805 |

单篇排在每轮首位，可能包含冷启动开销。多篇样本沿用 `42a3f8cac` 的分段思路，使用现行集合合同。旧版 GraphQL 参数、夹具与本轮不同，不与历史数据直接相减。以上数据只供本地观察，不能推断生产 p95。

[发布副作用测试](../../../../backend/api/test/groupher_server/cms/doc_tree/release_effects_test.exs)另行覆盖发布与回滚。浏览器整次点击、审批通过及其他混合目录变更仍按各自验收入口取证。
