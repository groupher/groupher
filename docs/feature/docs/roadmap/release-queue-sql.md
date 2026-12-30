# Doc 发布全链路 SQL 重构

> 2026-12-18，设计待实施。当前合同见 [Docs](../README.md)。本文覆盖从 Dash 点击发布到公开读回、命令重放及后台交付。

后续实施批次与验收统一见 [Docs 架构重构方案](architecture-refactor.md)。本文保留单篇 GraphQL 样本及原始优化建议。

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

按[场景验收指南](../../../infra/tooling/acceptance/scenarios.md)准备隔离测试库，运行 `pnpm scenario:run doc.publish --check sql`。当前[单文档用例](../../../../backend/api/test/performance/docs/release_test.exs)核对首次、重放、唯一封存记录和游客读回。[发布副作用测试](../../../../backend/api/test/groupher_server/cms/doc_tree/release_effects_test.exs)覆盖发布与回滚。[SQL 预算](../../../../scenarios/budgets/sql.json)对首次和重放分别比较目标分支。10、50 篇及浏览器整次点击采样待补。
