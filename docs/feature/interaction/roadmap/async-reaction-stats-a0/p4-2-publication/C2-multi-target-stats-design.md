# C2 设计评审：有界多目标 Stats 集合发布

状态：planned。本文件只描述候选方案，尚无 C2 代码、迁移、开关或试验。适用范围为 A0 G4 优化后的 Post 点赞和撤赞。

## 基线及目标

[P4.2 修正版报告](../p4-2-revision/README.md)的 Distributed 窗口为 64 篇、c24、300 秒。输入期 Stats 发布约 15.92 篇/s，Preview 23.75 篇/s。含尾部排空 Stats 4,850 次发布（逐目标 final 减 baseline 后 73–78 次），195 个 job，平均 24.87 篇/job。正常单篇发布 17 条 SQL，job 另有领取及 Oban 更新各一条。Stats 82,840 条 SQL，累计 query_time 187.18 秒，queue_time 82.37 秒；Preview 65,441 条、168.93 秒、86.97 秒。Dispatcher 112.12 秒 query_time，Scanner/Oban 75.09 秒。证据来自冻结正式目录，C1 定向验证另行记录。

现有一 job 领取最多 25 篇并逐篇执行，Stats 唯一任务身份限制相同 scope 的并行执行。现有 Article、ConsumerProgress、发布 fence、Todo、Bitmap 和 Count 的权威职责保持。目标为降低每个有效发布分摊的固定事务和 SQL 往返，提高公平轮转频率。

## 推荐分批方式

保持 Worker 领取上限 25，按已存在的全局最老 Todo ID 及 article_id 排序决定候选资格，再把前序候选划成最多 4 或 8 篇的小批。推荐首轮固定 4 篇，原因是锁范围与回滚范围最多为现有单目标的四倍，且固定 SQL 可分摊。8 篇是设计中的后续候选，仅在 4 篇的 SQL 与持锁证据显示仍需改善时评审。最后不足批量自然处理。每篇最多 500 个 Todo，总上限随批量线性增加，不能因某个热点占满整批而排除其他候选。

候选资格与锁顺序分开。最老待办决定谁进入本批。批内统一按 article_id 排序锁 ConsumerProgress，再按 article_id 排序锁 publication fence。修复、重建、删除路径如果同时取得两个锁，遵循相同层次。旧单目标发布和修复只涉及一个目标；审计其锁顺序后才允许集合发布共存。按最老 Todo ID 重新排序所有合格目标进行下一批领取，避免低 ID 在持续流量下反复获胜。无需调整 Oban 唯一性、队列或连接池。

## 事务与数据流

```mermaid
flowchart TD
  A[最老待办领取最多25篇] --> B[取前4篇并按article_id排序]
  B --> C[BEGIN：批量确保及锁进度]
  C --> D[按资格过滤并确保/锁发布fence]
  D --> E[批量核实Article与Stats存在性]
  E --> F[逐目标上限500，精确锁定Todo及源事件身份]
  F --> G[锁后集合读取当前Fact]
  G --> H[集合计算Bitmap、Count和新revision]
  H --> I[原子更新Stats、fence、发布凭证、Todo和进度]
  I --> J[COMMIT并输出精确覆盖证据]
  J --> K[重新领取最老待办]
```

单目标的独立确认集仍由实际被选中及锁定的 Todo 决定。没有 Todo 且无需重建的目标允许只推进原有成功进度语义。删除、进度失效、失败或未到重试期的目标跳过，按照冻结合同处理原因。每个目标的 revision 独立递增，绝不以批次号代替领域版本。

### 集合操作伪代码（评审说明）

以下表述为集合关系与操作意图，无可执行 SQL 或 C2 实现。

1. `candidate_targets := oldest eligible target ids LIMIT 4`，保留资格顺序。锁定集合前按 article_id 排序。
2. `ensure progress for distinct candidates ON CONFLICT DO NOTHING`，再 `progress FOR UPDATE ORDER BY article_id`，仅保留未失败且已到重试时间的目标。
3. `ensure publication_fence for eligible ON CONFLICT DO NOTHING`，再 `fence FOR UPDATE ORDER BY article_id`。按 fence.deleted 与批量 Article 存在性核对删除。缺失 Article 走原有领域失败。
4. 按目标关联现有 Stats 行；若 fence.revision > 0 且 Stats 缺行，则标记 rebuild。实际需要的新行通过一条集合 INSERT 确保。
5. 对每个目标以 lateral 有界子查询（或按目标分组的 row_number）选最早未完成 Todo，最多 500，随后稳定锁定实际 Todo，并关联源 actor_id、event_id。必须检查 PostgreSQL 的锁定与排序计划，在锁后重新验证资格。用实际返回的 Todo ID 集生成确认集合，禁止 `id <= max` 范围确认。若某目标存在更早未提交事件，它在后续派发后仍是未完成 Todo。
6. 使用 `selected distinct (article_id, actor_id)` 与 Fact 表关联，锁取得后在新语句中读取。对 rebuild 目标集合读取全部成员，普通目标仅读取所选 actor 当前关系。其余目标的 Fact 数据不需要读取。不存在的 actor 表示删除，计算 active/removed 集合。
7. `new_bitmap = (old_bitmap - removed_bitmap) | active_bitmap`。rebuild 使用完整 active bitmap。通过集合关系提供 target、delta bitmap 和 revision，计算一次新 Bitmap，再从该表达式计算 Count，原子写入同一行。核对 revision 预期值。此处可合并单目标路径的两次 UPDATE，同时减少单目标重复确保 Stats 行的成本。
8. 集合更新 fence revision、INSERT 发布凭证（每目标一条）、按实际 Todo ID 更新 done，更新每个成功目标的进度 generation。更新返回行数与期望集合精确相等，否则回滚。发布凭证仍以 article_id、revision 唯一，并将提交后采集的 covered event IDs 与此凭证关联。
9. 事务提交后返回每个目标结果。前台在任何步骤不写 Stats 或额外消费者数据。

锁后 Fact 读取是必要约束。READ COMMITTED 下即使并发新事件已改 Fact，也只能确认本批真实选中的 Todo；尚未领取的 Todo 继续待处理，后续根据当前 Fact 再修正。投影可能先反映后发生的当前状态，可靠消费进度保留逐事件覆盖语义。

### 成本模型

每批有 BEGIN/COMMIT 两条，progress 确保、锁及更新三条，fence 确保、锁及更新三条，Article/Stats 存在性及必要的 Stats 初始化约三条，Todo 领取与确认两条，Fact 读取一条，合并 Bitmap/Count 更新一条，发布凭证插入一条，合计约 16 条 SQL/批。目标选择和 Oban 更新另计。实际需根据 Ecto 可表达性、锁定计划、结果校验及分块确定。普通目标剩余往返预计接近零，数据量与目标及所选事件数线性增长。异常目标的单目标回退成本约 17 条 SQL；重建可能读取大量成员，需要单独隔离。避免依赖额外 DB schema 或持久状态。

## 并发、失败与隔离

- 稳定锁序降低多目标死锁概率，不能消除来自其他路径的锁争用。锁在 COMMIT/ROLLBACK 后释放。避免在锁内调用外部服务、观察器或同步文件写入。
- 单个锁等待可能阻塞其余目标。首版采用小批、局部有界超时与退避。不得把超时直接标为全批永久失败。若锁不能安全取得或一批需要重建、删除、出现失败，则回滚整个集合写入，按二分拆批重试，拆到单个目标再沿现有 ConsumerProgress 失败登记。批次失败最多有限拆分，成功目标从最老队列继续推进。不得无限立即重试，也不提前确认未成功提交的目标。
- 同目标并行仍通过 progress 与 publication fence 互斥，领取属于提示，锁后验证才决定资格。进度 generation 防止迟到失败记录覆盖较新成功。
- 删除需要保留 fence.deleted 和 Article 存在性检查，不能复活已删除 Stats。Stats 缺行已有 revision 的恢复必须重建权威集合，代价大的目标单独走重建路径。
- 对一个失败目标不能把其余目标的 commit 记录为成功。批次回滚不产生发布凭证、Todo 完成或进度推进，重试按新快照及实际选中集合执行。

## 容量预算，连接不扩容

推算假设均匀流量和周期发布。64 篇每篇约 6 个变化/s，无额外延迟时 Stats p95 1 秒要求周期至多约 1.05 秒，即约 61 篇/s；Preview p95 1.5 秒要求约 41 篇/s。预留 200–400ms 派发与抖动时 Stats 约需 76–102 篇/s。该模型不能替代分位证据。

BackgroundRepo 2 个连接，每秒仅有 2 connection-seconds。以历史累计 query_time 作为查询占用代理（含通信与可能的锁等待，各角色重叠），300 秒分散窗 Stats 约 0.624、Preview 0.563、Dispatcher 0.374、Scanner/Oban 0.250 connection-seconds/s，总约 1.81。实际事务持有连接时间还包含语句间计算，未测得。目标 41 篇/s 若 Preview 单次查询成本保持 23.44ms，将消耗约 0.96 connection-seconds/s。若 Dispatcher 和 Scanner 维持历史代理占用 0.62，留给 Stats 仅约 0.42，几乎无余量。C1 若实测降低 Dispatcher 成本，可释放更多容量；不能把历史 85.69s 全额算成节省。

| Stats 批大小 | 61篇/s 所需批/s | 假设仅0.42连接预算的每批占用上限 | 假设0.70连接预算的每批占用上限 |
| --- | ---: | ---: | ---: |
| 4 | 15.25 | 27.5ms | 45.9ms |
| 8 | 7.625 | 55.1ms | 91.8ms |

上述上限包含数据库连接真实占用、事务内计算和等待。按 76 篇/s 及 4 篇批，0.42 / 19 ≈ 22.1ms；102 篇/s 时约 16.5ms。0.70 预算仅为假设场景，必须由 C1 和实际 Preview/Dispatcher/Scanner 资源证据支持。单一 Stats Worker 还需要满足每批墙钟耗时能够达到目标批速，不能只看查询占用。

若集合 4 篇事务实际占用仍超过约 28ms 且剩余后台连接预算约0.42，则该批量不足以达成理想 61 篇/s。即使统计发布速度提高，Preview 自己的瓶颈、到达分布、最老待办与分位预算仍须分别验证。增加批量有可能延长持锁、加重重建或回滚成本，不能作为默认补救。备选单目标减少 SQL 的方式风险较低但容量上限较小；按目标并行的方式需要重新评估共享池竞争，留待独立决策。

## 后续经授权的最小验收顺序

先做非计时小样本，检查真实 SQL 数及集合结果、超过25个目标的公平领取、同目标并发、锁顺序、净零、多批覆盖、删除/缺行重建、单坏目标回滚和拆批退避。核对不漏记、不重复、失败消费者独立恢复。记录实际 SQL、事务/连接占用、锁等待及精确覆盖观测。仅当这些均可信且有充分容量空间时，申请正式 Distributed 工作点；因共享发布路径影响热点，候选验收需要 Hotspot 回归。所有预算保持原值，Stats p95/p99 1/2 秒，Preview 1.5/3 秒，最老5秒，停写10秒，以及原增长、公平、正确性和资源条件。数据不足为未验证。若语义冲突、锁序无法控制、资源预算不足、实质性前台退化或观测无法准确归因，停止并交付证据，不扩池或调整阈值。
