# Article、Comment 与 Reaction 的并发写入和头像预览

> 本地实施与验收记录。批次 2 的预览、恢复及缓存验收通过后，批次 3 切换准入锁和计数读写。生产切换另需排空在途 writer、执行迁移和初次生成。

## 1. 用户应该看到什么

甲在写 Post 草稿，乙在同一篇已发布 Post 下评论，丙给 Post 点赞。丙的票属于稳定的 Article ID。作者把公开版本从 V3 换到 V4，这一票仍然有效。评论停在审核或 outbox 时，丙应能先提交；如果管理员已先隐藏了目标，Gate 应按新的状态判断丙的请求。两位编辑同时从草稿 revision 7 保存，只有一人能推进到 8。[草稿保存](../../backend/api/lib/groupher_server/cms/articles/working_copy/store.ex) · [公开版本切换](../../backend/api/lib/groupher_server/cms/articles/publication.ex)

甲点赞、乙点赞、甲撤赞，最终有 1 票，乙处于已点赞状态。“最近点赞的人”可以稍后一次更新为乙。每次刷新页面都读已存头像。前端继续对本人的按钮和票数做乐观更新，命令确认、明确失败回滚和重试沿用现有协议。[前端点赞操作](../../frontend/core/query/mutation/article/upvote.ts) · [当前 Interaction 合同](../feature/interaction/README.md)

## 2. 为什么要改

Ticket 反馈压测暴露了来源 Post 的写入排队。用户提交互动时，Gate 取得文章级锁，随后才写互动事实和统计；新评论还在 Article 行上分配楼层和编号。旧链路大部分评论审核、摘要与 outbox 工作都发生在持锁期间。同一篇文章的其他用户会承担这段等待。[Gate 准入](../../backend/api/lib/groupher_server/cms/gate/access/query.ex) · [评论编号](../../backend/api/lib/groupher_server/cms/comments/numbering.ex) · [Ticket 验收记录](../feature/tickets/roadmap/source-feedback.md#6-实施批次与验收)

在 checkout 专属 PostgreSQL 测试库中，20 个账号轮流点赞、撤赞、评论同一篇 Post，夹具包含 10,000 个参与账号和 20 张关联 Ticket。以下取完整链路、60 秒固定到达速率的两个历史窗口，按实际发起到命令返回筛选超过 1 秒的请求。各列中位数只针对该窗口的慢请求。

| 合计速率 |  超过 1 秒 | 命令总耗时 | 锁相关 SQL | 取得 Article 行锁至提交 |
| -------- | ---------: | ---------: | ---------: | ----------------------: |
| 10 次/秒 |   32 / 600 |   1,932 ms |   1,670 ms |                   51 ms |
| 20 次/秒 | 39 / 1,200 |   1,088 ms |     997 ms |                   49 ms |

71 条慢请求中，70 条的锁相关 SQL 占本次延迟过半。历史计时合并了行锁和 advisory lock，其中一部分与持锁区间重叠，两列不能相加。单客户端或分散到不同 Post 的完整链路样本中，另有 7 条慢评论，其时间过半花在拿锁之后。因此要同时检查排队和队首事务。

- **已定位并修复的查询。** 评论事务按 comment ID 更新旧审核记录，两条 UPDATE 各扫描约 3.1 万行。增加索引后，两条 SQL 合计 p95 从 47.75 降至 3.07 ms，评论持锁 p95 从 211 降至 161 ms。两轮整体写入 p95 为 244 / 255 ms，复测同时修正了首次撤赞的夹具，不能据此估算端到端提速。[审核索引迁移](../../backend/api/priv/repo/migrations/20261203090000_index_comment_review_targets.exs)
- **索引后逐条追踪。** 原 20 次/秒节奏重放，1,200 条全部成功，1,199 条在窗口内返回，没有超过 1 秒；Source、Ticket、Board 对账差异均为零。最慢评论为 479 ms，其中首次 Article 行锁查询约 321 ms，拿锁后约 27 ms。另两条评论分别持锁约 236 和 84 ms，覆盖了这段等待。前一条锁内执行了 92 条数据库语句，其中一次审核 INSERT 约 63 ms，一次 outbox INSERT 约 27 ms。该重放验证了排队机制；它不能把历史每个慢请求倒推到某条 SQL。
- **头像反例。** 用独立连接运行点赞投影并确认数据库锁冲突。两人新增、新增与撤销、两人撤销均可得到正确计数。刻意绕过父文章锁，让甲先插入事实、晚于另五人更新预览，甲会挤掉一个更新的人。原因是新增时把当前人放最前，撤销时按事实时间重新取前五。缩锁前必须让两条路径采用一致排序。[现有投影实现](../../backend/api/lib/groupher_server/cms/interactions/projection/sync.ex)

证据目录为本次 checkout 的 `.playwright/ticket-feedback-second-tails/`（逐请求明细与阻塞链）、`.playwright/ticket-feedback-root-cause-indexed/`（审核执行计划）和 `.playwright/embed-users-concurrency/`（双连接反例）。可复用的压测入口是 [ticket_feedback_perf.exs](../../backend/api/scripts/ticket_feedback_perf.exs)。这些数字是本地结果。低争用下各类命令 p95 相对基线增量 ≤ 20 ms 继续作为优化目标，Ticket 功能交付按其独立验收口径执行。

## 3. 按冲突对象划分锁

| 命令                               | 必须协调的写入                                       | 目标实现                                                                                                                                                                 |
| ---------------------------------- | ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 保存草稿                           | 同一 WorkingCopy 的正文、元数据、资产引用与历史      | 在同一事务锁 WorkingCopy 并核对 revision，或用带 expected revision 的条件更新取得本次写权。独立核对 Gate 和 Store 两处取 Article 锁的调用。                              |
| 编辑评论                           | 同一 CommentBody 的版本及本次编辑的审核、提及等效果  | 沿用按 comment ID 和 expected version 的条件更新；校验评论与父文章的写入资格。                                                                                           |
| 发布文章                           | 指定草稿 revision 或已有不可变快照，以及当前公开指针 | 校验 expected public snapshot，原子切换公开指针。两个竞争发布必须有明确先后。                                                                                            |
| 发表评论                           | 同一文章内的编号分配、评论摘要及公开准入             | 保留 Article 上对 `next_floor`、`next_comment_inner_id` 的原子递增，评论摘要继续写 ArticleStats。移除 Summary 对 Article 的通用 FOR UPDATE，互动写入按下述协议独立提交。 |
| 点赞、撤赞、收藏、表情             | 唯一事实、该目标的 bitmap、计数、互动版本及确认结果  | 仅事实确实插入或删除才原子增减，失败一起回滚。Post 互动按 article ID，评论互动按 comment ID。同一统计行的写入仍可能排队。                                                |
| 隐藏、删除、解除绑定、社区停止写入 | 会改变命令资格的状态                                 | 为实际影响的社区、绑定、文章及评论制定一致的准入锁顺序，覆盖所有改变资格的写入口；按当前 Gate 规则重读后才允许写入。                                                     |

[评论正文版本更新](../../backend/api/lib/groupher_server/cms/comments/persist.ex) · [文章聚合锁](../../backend/api/lib/groupher_server/cms/articles/mutation_lock.ex) · [ArticleStats 写入](../../backend/api/lib/groupher_server/cms/article_stats.ex)

以下为批次 3 的通用准入协议。后续普通 Post 新增点赞已改用请求社区内的条件写入，详见 [Gate Context](../feature/gate/context.md) 和 [分批压测](../feature/tickets/roadmap/source-feedback.md)。

Gate 通用流程按社区及访问 binding → 稳定父 Article → Comment（目标为评论时）的顺序取得资格保护。同层涉及多个资源时按稳定 ID 排序。父文章锁统一由 `MutationLock.key/3` 生成。批次 3 将原先含 community ID 和 thread 的 Doc 键与其他支持的 Article thread 统一为 `article_lifecycle:<article_id>`。文章生命周期命令、文章互动和子评论准入都使用这个父键，访问社区只决定 binding 的资格范围。切换前排空旧 writer，切换后只取新键。普通互动、评论创建及不改变资格的编辑取共享锁（`pg_advisory_xact_lock_shared`）。隐藏、删除等改变整篇文章资格的操作取同键排他锁（`pg_advisory_xact_lock`）；解绑和社区停止写入在实际影响的层级使用匹配的排他保护。取得保护后重新核对绑定集合、可见性和写入权限，持有至提交。发布或编辑改变可见性时也走资格变更路径。

### 实际物理行及锁顺序

隔离库的三组双连接实验已确认：在 `Comments.Summary.with_change` 取得 Article 和 ArticleStats 两行后暂停，真实点赞命令首先阻塞于 `cms.articles FOR UPDATE`；单独占住同一条 ArticleStats 行，点赞又阻塞于该行的 UPSERT。模拟 worker 只锁同一 Post 的 `post_reaction_infos` 行时，真实点赞在该投影行等待。第三组验证了锁的落点，真正的 worker 仍须验证批次并发。可复核本 checkout 的 `.playwright/reaction-lock-design-review/result.txt`。[评论持锁路径](../../backend/api/lib/groupher_server/cms/comments/summary.ex)

1. **Gate 和编号。** 普通互动从 `Gate.Access.Query` 进入时，替换 `MutationLock.lock_community_admission/1` 中的 `lock_article_rows/1`，保留绑定计划的复核；同时替换 `acquire_article_lock` / `acquire_comment_parent_lock` 的父文章排他锁。检查随后的 `Load.Queries.resource/2`，普通互动在已准入的事务里重读 Article、Comment 及生命周期事实，避免重新取得主表排他锁。父文章准入使用共享 advisory lock，编号继续在 Article 上分配。非键计数列更新取得的 NO KEY UPDATE 与外键检查的 KEY SHARE 兼容；在父 Article 行额外取 FOR SHARE 才会与编号更新冲突。同文章的两次编号分配仍需串行。覆盖已有和首次建立互动投影两条路径。[Gate 入口](../../backend/api/lib/groupher_server/cms/gate/access/query.ex) · [资源重读](../../backend/api/lib/groupher_server/cms/gate/access/load/queries.ex) · [编号分配](../../backend/api/lib/groupher_server/cms/comments/numbering.ex)
2. 点赞、收藏的同步写者按**互动事实 → 目标 ReactionInfo → 对应预览待办**。Post 为 `cms.post_reaction_infos(article_id)`，Comment 为 `cms.comment_reaction_infos(comment_id)`，其他支持的 Article thread 使用注册表对应的实体表。点赞和收藏位于同一物理投影行，允许短时排队。
3. 表情按**互动事实 → 目标 EmotionInfo(目标 ID, emotion) → 同目标 ReactionInfo（互动 revision）→ 对应预览待办**。`ArticleUserEmotion` / `CommentUserEmotion` 是事实。worker 对点赞或收藏只取上述 ReactionInfo → 待办，对表情只取上述 EmotionInfo → 待办。两端用相同唯一键解析同一行，持有至提交，worker 不获取 ArticleStats 或父文章排他锁。
4. 确定采用**从互动 owner 提供计数和互动 revision**。在线点赞、收藏、表情撤除 `apply_interaction_counts` / `apply_emotion_count` 的读后绝对值 UPSERT；评论事务独占 ArticleStats 时，reaction 不再写这行。将 ArticleStats API、互动回执、按互动计数排序的分页、Ticket 来源汇总及重建读取一起切到 ReactionInfo / EmotionInfo。列表排序和聚合用按目标键的批量 JOIN，缺少互动行按零计。清理冗余的计数列、每表情副本和旧重建写入，仅保留各自 owner。保留对外的计数与 revision 字段合同；直接切换读写，无双写、别名或回退读取。现有共享 revision 行会协调不同 reaction，不能承诺同一目标内零等待。

### 批次 3 的计数读方与删列验收

| 入口                             | 切换位置与验收                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| ArticleStats API、互动回执及重建 | 保持调用方需要的计数和 revision 字段；同步写入、查询及重建统一读取互动 owner。并发点赞、表情和重建后核对事实与返回版本。[ArticleStats](../../backend/api/lib/groupher_server/cms/article_stats.ex)                                                                                                                                                                                                                                                                                                                 |
| 搜索完整投影和增量更新           | 两者共用 `ArticleStats.search_counts/2`。改这一处读取来源，并分别验证重建索引与单次点赞后的排名字段。[搜索投影](../../backend/api/lib/groupher_server/cms/search_artiments/projection/article.ex) · [增量更新](../../backend/api/lib/groupher_server/cms/search_artiments/indexer.ex)                                                                                                                                                                                                                              |
| 文章分页                         | `ArticleLite` 的排序表达式与结果投影使用同一点赞计数，核对跨页顺序和每项返回值。[分页查询](../../backend/api/lib/groupher_server/cms/articles/article_lite.ex)                                                                                                                                                                                                                                                                                                                                                     |
| Ticket 来源、汇总和 Drawer       | 核对 `SourceFeedback` 读取的来源快照及 `FeedbackReads.paths/1` 的 JOIN；后者供汇总与 `FeedbackDirectory` 的来源明细使用。使用 LEFT JOIN 读取可缺省的互动行。用“有评论和浏览、尚无 ReactionInfo”的公开 Post 验证来源仍可见、赞数为零、评论和浏览数准确。[来源快照](../../backend/api/lib/groupher_server/cms/tickets/source_feedback.ex) · [汇总查询](../../backend/api/lib/groupher_server/cms/tickets/feedback_reads.ex) · [Drawer 明细](../../backend/api/lib/groupher_server/cms/tickets/feedback_directory.ex) |

删列前按实际列名、Ecto 动态字段、原生 SQL 和重建入口复查引用。最终候选迁移到已移除旧列的全新隔离测试库，以上路径做针对性断言，再按仓库测试流程跑完整 backend suite 并记录结果。

## 4. 一套按需刷新的头像预览

**归属。** CMS.Interactions 负责映射事实、合并请求及更新本领域的列表。复用现有事实映射和 `Snapshot.Members.bounded` 生成有界展示字段。点赞预览写 `latest_upvoted_users`，支持收藏的文章写 `latest_collected_users`，表情预览按具体 emotion 写 `latest_users`。只注册该目标已支持且展示头像的互动。举报不创建预览任务。Ticket 的 6 人预览按 userRef 排序，沿用自身的可见性、失效与就绪协议。[有界成员快照](../../backend/api/lib/groupher_server/cms/snapshot/members.ex) · [Ticket 成员投影](../../backend/api/lib/groupher_server/cms/tickets/feedback_projection.ex)

**待办键。** 两个目标列使用 `article_id UUID`、`comment_id BIGINT`，以 `CHECK (num_nonnulls(article_id, comment_id) = 1)` 约束。非空列 `type` 只接受 `upvote`、`collect`、`emotion`；可空列 `emotion` 使用该目标支持的表情枚举。数据库要求 `CHECK ((type = 'emotion') = (emotion IS NOT NULL))`。本次验收库实测为 PostgreSQL 14.23，目标迁移按「目标 × emotion 是否为空」建立四个 Ecto 部分唯一索引。点赞和收藏按目标与 type 唯一，表情按目标、type 和 emotion 唯一。两种目标均能在数据库层拒绝重复待办。[目标迁移](../../backend/api/priv/repo/migrations/20261203110000_create_member_preview_batches.exs)

**批次时间。** 每批保存唯一 UUID `batch_id`、当前 Oban job ID 和 UTC `available_at`。250 ms 窗口需要亚秒精度，此字段在 Ecto schema 使用 `:utc_datetime_usec`，迁移使用 `timestamptz(6)`，计算、写入和读取均保留精度。

1. **写入。** 有效事实变化、计数和 bitmap 更新、revision 推进、待办申请在同一事务。第一次申请把 `available_at` 固定为当前 UTC 时间加 250 ms，并使用 `scheduled_at: available_at` 插入 Oban job 后记录其 ID。已有批次复用原到期时刻。重放或未改变事实的操作不入队。250 ms 为最早可执行时间，实际启动受队列调度影响。[已有调度方式](../../backend/api/lib/groupher_server/jobs/workflow.ex)
2. **刷新。** Worker 按 §3 锁定对应预览物理行，再锁待办并复核 batch ID。过期任务直接结束。在 READ COMMITTED 下获锁后另发查询，按 `inserted_at DESC, id DESC LIMIT 5` 读取已生效的事实。更新头像及预览版本、登记缓存失效、删除本批待办，同一事务提交。后来者要么在查询前已提交，要么在 worker 提交后建立新批次。
3. **耗尽与恢复。** 失败回滚，重试复用 batch ID。对失联且停在 executing 的 job，复用已配置的 Oban Lifeline，以 attempted_at 超过 3 分钟为恢复条件，在下次扫描时把尚可重试的 job 放回 available，把耗尽的 job 标为 discarded。业务扫描器对到期待办按投影行 → 待办加锁，复核 job 已丢弃、取消、缺失或已结束且待办仍在，才分配新 batch ID 并入队；仍可被 Oban 调度的原任务继续使用原批次。旧执行者晚到时同样复核待办和 batch ID。目标已删除则清理遗留待办。[Oban 配置](../../backend/api/config/config.exs)
4. **版本与失效。** 固定 ReactionInfo 上的点赞、收藏各用一个预览版本，每条 EmotionInfo 也有自己的版本。每份列表返回 `previewRevision` 和 `previewPending`，前者仅在有界列表变化时递增。查询在同一数据库快照中读持久化头像，并按完整目标、type 和 emotion 批量判断待办是否存在。首次建立待办时，在写事务的 `Ecto.Multi` 登记失效。worker 清除待办时，把头像、版本、待办删除和失效登记放入同一个 Multi，即使头像相同，清除 pending 也要登记。两次均在提交后投递。
   - **事件与标签。** 调用 `PublicCache.invalidate(multi, invalidation_type, aggregate, opts)`。对文章的所有预览，invalidation_type 固定为 `:article_content_changed`，清除文章详情和列表标签；对评论的所有预览固定为 `:comments_content_changed`，清除父文章的评论标签。待办的 `type` 仅用于区分点赞、收藏和表情。[允许的事件](../../backend/api/lib/groupher_server/public_cache/const.ex) · [标签映射](../../backend/api/lib/groupher_server/public_cache/tags.ex)
   - **共享文章。** 每个可见 binding 各登记一次。传给 PublicCache 的 aggregate 提供父文章的稳定 ID、该 binding 的 community slug、community ID、thread 和父文章在该社区的 `inner_id`。评论和回复沿用父文章的这组定位字段。[payload 生成](../../backend/api/lib/groupher_server/public_cache/persist.ex)
   - **登记身份。** 数据库唯一键为 `(causation_id, type, aggregate_type, aggregate_id)`；这里的 `type` 是失效记录的 `invalidation_type`，不是待办的预览 `type`。以本批 `batch_id` 为 UUIDv5 命名空间、以 `<phase>/<binding_id>` 为名称派生 `opts[:causation_id]`；phase 取 `pending` 或 `refreshed`。同一批的两个阶段、同一阶段的两个 binding 各有独立身份。worker 事务回滚后重试复用同一 `batch_id`，因此派生相同 UUID；写命令事务回滚时 `batch_id` 随待办一起回滚，重试会生成新 `batch_id` 和新 UUID，旧失效记录已不存在，不要求 UUID 相同；已提交的写命令重放或 worker 再次执行，按命令回执或待办批次检查提前结束。已有待办被复用时只需保留首次登记。[唯一索引](../../backend/api/priv/repo/migrations/20260919120000_create_public_cache_invalidations.exs) · [失效登记](../../backend/api/lib/groupher_server/public_cache.ex) · [资料刷新](../../backend/api/lib/groupher_server/cms/shadow_sync.ex)
5. **命令后的页面刷新。** 回执标明操作是否申请或复用了该预览的批次。活跃视图收到确认后，Core Query 对该键发起新的网络请求，绕过客户端已有结果。该读入口每次校验 Gate，直读主库的持久化投影与待办，跳过服务端公共缓存，并返回 `Cache-Control: no-store`。pending 为 true 时按有上限的退避间隔重取，离开时停止。用最新请求更新 pending，按预览版本合并头像，按互动版本合并计数与本人状态。普通浏览继续读取持久化预览。

**查询预算。** 对 Article/Comment 的点赞、支持的收藏和各个 emotion 分别检查执行计划。索引应能先按目标和可选 emotion 定位，再按事实时间及 ID 倒序取到 5 人。在热门目标上验证 `EXPLAIN (ANALYZE, BUFFERS)`，避免先扫描或排序全部事实才返回五条。按缺口补索引。待办写入失败必须让命令回滚，确保已确认的变更总有刷新机会。

## 5. 分批落地与验收

| 批次                | 修改范围                                                                                                                                                                        | 通过条件                                                                                                                                                                      |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1 · 固定基线        | 记录写入方、Gate、统计行、预览读方及缓存所有者，保存目标数据库执行计划、锁序和压测序列                                                                                          | 可用两个独立数据库连接暂停持锁事务，复现当前排队和头像乱序；记录数据量、候选版本及样本。                                                                                      |
| 2 · 上线预览 worker | 先建待办表和缺失索引、部署可处理任务的 worker，再切换互动写入。切换时排空旧同步预览 writer，从当前有效互动事实生成目标预览                                                      | 同一窗口内的实际变更只建立一批；重复操作不建任务。测试新增/撤销交错、旧批次晚到、崩溃重试、目标删除、资料更新和缓存刷新。按事实核对人数、前五成员及顺序。                     |
| 3 · 缩小锁范围      | 可先编写锁回归测试。批次 2 的头像并发验收通过后，让资格变更方和互动方都遵守同一准入协议，再逐入口移除粗锁，按 §3 同批切换互动计数读方并消除 ArticleStats 写入，再验证外键和编号 | 从真实 Command 入口以独立连接验证下列并发场景，观察实际阻塞 PID 和 SQL。任何一条仍在同一业务主表上等待，都回到具体持锁事务定位。                                              |
| 4 · 对照复测        | 固定起始事实、到达速率和命令顺序；覆盖同一热门 Post 及分散 Post，分别记录评论、点赞和撤赞                                                                                       | 记录命令 p95、首个行锁耗时、拿锁至提交耗时、吞吐、错误、预览最老待办时长及每批合并数。队列追平后核对事实、计数、头像和 Ticket 三层摘要。分别报告低争用 20 ms 目标和热点体验。 |

并发验收包含下列场景。

- **提交顺序。** 连接 A 从真实评论创建命令进入，取得评论摘要行锁后在审核或 outbox 处设屏障。保持 A 暂停，连接 B 通过真实命令给同一篇 Post 点赞。给 B 设置短超时（隔离测试默认 2 秒）；只有 B 在期限内返回提交成功，且独立观察连接在 A 释放前已读到 B 的点赞事实，才允许通过。并行观察 B 的 `pg_blocking_pids` 和双方 SQL；发现 A 阻塞 B 或发生超时就记录 PID、SQL、`pg_locks` 并判失败，最后释放 A 清理。出现 `transactionid` 等待时，用阻塞 PID 和双方 SQL 确认是否由 A 阻塞；通过条件始终是 A 释放前已观察到 B 提交。用同一屏障分别验证给父文章下另一条已有评论点赞，以及 A 持有 WorkingCopy 锁时给文章点赞。另测两位编辑持同一 revision 保存，只有一人成功。
- 资格变更先提交，随后互动应按新资格被拒绝，事实、计数和待办均无新增。反向顺序下，已经获准并提交的互动保留一次；隐藏后公共 API 和缓存遵守可见性规则。
- **共享 Doc 父锁。** 将同一 Doc 绑定两个社区，先断言两边的 `MutationLock.key/3` 都返回该 article ID 的同一父键。连接 A 从第一个社区执行整篇 Doc 隐藏，取得父键的事务级排他锁后暂停；连接 B 从第二个社区分别对 Doc 和其已有评论发起互动（每条路径独立运行）。用双方 PID 和 `pg_locks` 确认 B 等待 A 持有的同一 advisory key；普通行锁阻塞不能满足该断言。释放 A 并提交隐藏，B 重新校验后应被拒绝，核对事实、计数和待办均未增加。
- 六人以上交错点赞或发表情，最早插入事实的人最后触发刷新；按事实排序比对前五。一个键的多次变更可合并，另一种表情、目标或社区访问范围不串用结果。
- **批次、恢复及页面收敛。** 用可控时间在首次申请后 250 ms 内提交 20 次有效变更，断言同一点赞键仅有一批、到期前不会执行；两种不同表情各有一批。模拟 executing 的 worker 失联，分别覆盖 Lifeline 重新调度及耗尽后扫描器新建批次，均须在无新互动时追平，迟到的旧执行者不能覆盖已发布结果。并发点赞、表情和读模型重建后核对计数与 revision。命令明确失败时回滚，结果未知时按原 command ID 恢复；原子统计写入失败时事实也须回滚。
- **热缓存。** 先缓存旧头像和 `previewPending=false`，暂停 worker 及缓存失效投递，再提交点赞。保持旧缓存可命中，验证发起操作的页面仍读到 `previewPending=true` 和已确认票数；只恢复 worker，验证页面经由直读看到新头像及 `previewPending=false` 并停止轮询。补测头像未变时也能结束轮询、互动版本相同时接受较新的预览版本、较早响应晚到不会覆盖新头像或重启轮询。
- **普通访客与跨社区缓存。** 为共享 Doc 在两个社区安排不同的文章 `inner_id` 并预热两边的公共缓存。分别执行文章预览及子评论预览变更。在每个批次核对两阶段 × 两个 binding 共四条失效记录，逐条验证事件、定位字段和派生身份；重放同一命令和已完成任务后条数保持为四。放行失效投递并确认送达，用新的匿名会话从两个社区各自的普通缓存入口读取，验证显示新头像、pending 已清除。文章用例覆盖列表与详情，评论用例覆盖挂父文章评论标签的列表与回复。

本设计只支持当前目标 schema 和配置。批次 2 首次生成预览直接使用当前有效互动事实，和后续刷新共用同一查询与排序。实施时不为旧数据格式写转换或回填，不识别旧配置键，不引入别名、双写、双读或回退分支。切换时排空在途 writer，应用目标迁移并直接启用唯一读写路径。失败时停止新写入批次，从事实对账修复后再开放。达到验收条件后更新 [Interaction](../feature/interaction/README.md) 和 [Gate](../feature/gate/README.md) 当前合同。

**审核索引的部署前提。** `CREATE INDEX CONCURRENTLY` 要求该迁移设置 `@disable_ddl_transaction true`。本仓库未显式配置 Repo 的 migration_lock，当前 Ecto SQL PostgreSQL adapter 默认使用 `:table_lock`，在事务中对 schema_migrations 取 SHARE UPDATE EXCLUSIVE 锁。因此该迁移另设 `@disable_migration_lock true`。已知 Fly release_command 调用 /app/bin/migrate；这个入口本身不能证明不同发布或人工操作不会同时运行。部署前记录目标环境的唯一执行入口及阻止第二个执行者的机制，并核对发布日志。若无法证明串行，先在目标部署连接方式下验证 Repo 使用 `:pg_advisory_lock`（两个迁移执行者只能有一个进入，索引最终有效），再移除单文件的禁锁标志，保留禁用 DDL 事务。当前生产串行性仍待验证。[索引迁移](../../backend/api/priv/repo/migrations/20261203090000_index_comment_review_targets.exs) · [Fly 配置](../../backend/api/fly.toml) · [release 入口](../../backend/api/rel/overlays/bin/migrate) · [Ecto 并发建索引说明](https://hexdocs.pm/ecto_sql/Ecto.Migration.html#module-adding-dropping-indexes-concurrently)

### 本地功能验收

| 范围               | 实测结果                                                                                                                                                                                                                                                                                                                                                                               |
| ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 批次与恢复         | 有效变更进入同一到期批次，重放及无变化操作不新增待办。覆盖晚到旧任务、Lifeline、终止任务补发、发布回滚、账号资料变化和目标删除。首次生成重复执行复用在途任务，已与事实一致的列表跳过。[批次测试](../../backend/api/test/groupher_server/cms/interactions/member_previews_test.exs)                                                                                                     |
| 预览查询预算       | 点赞、收藏和支持的表情共 19 个键，每键插入 10,000 条事实，更新 PostgreSQL 统计后全部使用倒序索引并读取 5 行，执行耗时 0.015–0.051 ms。计划保存在本 checkout 的 `.playwright/member-preview-plans/`。                                                                                                                                                                                   |
| 公共缓存和发起页面 | 预热两个社区的 Doc 和评论缓存，在实际应用缓存中验证两阶段、两条 binding 的四次失效，以及直读、匿名重新访问和回复读取。外部 CDN 投递使用测试适配器。[缓存测试](../../backend/api/test/groupher_server_web/query/cms/member_preview_cache_test.exs)                                                                                                                                      |
| 热门父资源         | 保持真实评论审核或草稿历史事务暂停，其他连接在 2 秒内提交文章或另一条评论的点赞，第三条连接可见。已存在及首次建立投影均覆盖。全局隐藏先持父排他键时，跨社区 Doc 和子评论的点赞等待同一键，隐藏提交后拒绝且计数、revision 和待办均无新增。[准入竞争](../../backend/api/test/groupher_server/cms/interactions/admission_concurrency_test.exs)                                            |
| 局部解绑与发布     | 不同 binding 的访问和解绑可并行，同 binding 的隐藏等待。相同草稿 revision 仅一个保存成功；两个快照竞争相同的预期 Public 指针，仅成功一次，另一方收到 `:public_conflict`。[绑定竞争](../../backend/api/test/groupher_server/cms/articles/doc_binding_lock_concurrency_test.exs) · [发布竞争](../../backend/api/test/groupher_server/cms/articles/publication_lock_concurrency_test.exs) |

最终候选使用全新 PostgreSQL 14.23 测试库，从零迁移至已删列的 schema。以 `TEST_REF_ISOLATED=1 mix test --exclude skip_ci --max-cases 8 --seed 68689` 运行完整后端套件，3,155 项通过，0 失败，19 项跳过、7 项排除，ExUnit 用时 596.7 秒（含编译和迁移的总耗时为 10 分 42 秒）。前端 13 个相关测试文件共 271 项通过，Lite 字段收窄后对相关查询再跑 165 项也通过。GraphQL 生成、Core / Community / Dash 类型检查、后端风格和模块边界、编译、命令清单、物理列名及文档检查均通过。本地完整日志在 `.playwright/reaction-admission/candidate-suite.log`。

生产执行时应保留批次 2 与 3 的先后顺序。批次 2 排空同步头像 writer，应用预览迁移，启动可处理 `member_preview` 的 worker，并在运行中的应用调用 `GroupherServer.CMS.generate_member_previews()`。待队列清空且事实核对完成，再排空旧准入及计数 writer，应用批次 3 删列迁移并切换应用。删列后回退需要恢复匹配版本的数据库和应用。[预览迁移](../../backend/api/priv/repo/migrations/20261203110000_create_member_preview_batches.exs) · [计数迁移](../../backend/api/priv/repo/migrations/20261203120000_move_interaction_stats_to_owners.exs)

## 6. 本地压测复现与结果

从 `backend/api` 使用[仓库压测脚本](../../backend/api/scripts/ticket_feedback_perf.exs)。选择本次验收独占、已迁移的本地 PostgreSQL 测试库，把两次运行的结果写入不同目录。设置 `TICKET_FEEDBACK_FULL_ONLY=1` 后只运行当前候选的完整 Command 与 Oban worker。脚本会在各自的测试 schema 内启动 Ticket 及成员预览队列。

```sh
MIX_ENV=test TEST_DB_NAME="<本次专用库名，以 _test 结尾>" \
  TICKET_FEEDBACK_FULL_ONLY=1 \
  TICKET_FEEDBACK_PERF_OUTPUT="<本轮证据目录>" \
  mix run --no-start scripts/ticket_feedback_perf.exs
```

默认顺序为单账号在一个 Post 上每秒 5 次、4 账号在 4 个 Post 上合计每秒 10 次、20 账号在一个热门 Post 上合计每秒 20 次。前两组各 20 秒，热门组 60 秒。为复测热门 10 次/秒，使用同库的新证据目录，从首轮目录复制 `fixture.json`、`link.json`，再增加 `TICKET_FEEDBACK_SCENARIOS=hot TICKET_FEEDBACK_HOT_PERIOD_MS=2000`。每个窗口新建文章与对应起始事实，按固定账号顺序交错评论、撤赞、点赞；首次撤赞一定会删除该账号已有的事实。热门 Post 包含 10,000 个点赞账号，关联 20 张 Ticket。

`*-samples.json` 逐条保存实际发起到 Command 返回、预定发起到返回、首个目标行加锁语句耗时与取得该锁至提交的时间。目标行计时覆盖 Article、ArticleStats 和 Post ReactionInfo 的显式锁或 UPDATE，SQL 耗时包含执行与等待，未取得该类锁的请求没有该计时。吞吐按窗口内完成数除以窗口秒数计算。头像最老待办按创建时刻每 100 ms 采样，每批合并数按已成功返回的反应命令与实际 batch UUID 归集。脚本等待队列追平，依次核对事实数、bitmap 成员、投影计数、头像前五及顺序，再重建核对 Source、Ticket、Board。逐次测量包括机器、PostgreSQL 版本和脚本摘要，见各轮 `capacity-controlled.json`。这些结果衡量服务端命令，不包括浏览器及公网耗时。

### 2026-12-04 同种子配对

在同一台开发机的 PostgreSQL 14.23 上从一份数据库种子克隆两个专库，先测改动前快照（A），再测批次 2 和 3 的候选（B）。两次使用相同的账号、到达间隔和命令顺序。完整后端套件在这两轮结束后才开始。机器同时运行系统服务和少量定向测试，A、B 开始时的 1 分钟 load average 分别为 14.4 和 12.9。下表为首次成功响应的延迟，单位 ms，小数取整。吞吐只计窗口内完成的成功命令。

| 场景 / 计划命令数 | 窗口内成功数 A → B | 吞吐 A → B（次/秒） | 整体 p50 / p95 A → B   | 评论 p95 A → B | 点赞 p95 A → B | 撤赞 p95 A → B |
| ----------------- | -----------------: | ------------------: | ---------------------- | -------------: | -------------: | -------------: |
| 单人 / 100        |           100 → 99 |         5.00 → 4.95 | 45 / 126 → 48 / 158    |      150 → 274 |       97 → 137 |      113 → 125 |
| 分散 / 200        |          200 → 200 |       10.00 → 10.00 | 129 / 608 → 36 / 172   |      850 → 194 |      507 → 117 |      412 → 119 |
| 热点 20/s / 1,200 |      1,198 → 1,193 |       19.97 → 19.88 | 451 / 3,502 → 34 / 805 |  3,729 → 1,395 |    3,580 → 176 |    2,423 → 222 |
| 热点 10/s / 600   |          595 → 600 |        9.92 → 10.00 | 41 / 837 → 33 / 138    |      903 → 167 |      671 → 105 |    1,081 → 111 |

热点 20/s 下，基线的评论、点赞、撤赞首个目标行加锁 SQL p95 分别为 3,322、3,463、2,296 ms，取得该锁至提交分别为 255、120、164 ms。候选对应为 1,239、13、44 ms 和 158、73、62 ms。候选评论要更新 Article 的评论编号，反应只更新 PostReactionInfo。该窗口超过一秒的成功响应由 160 次降至 47 次。每个账号按序发起命令，前一条变慢会推迟下一条。若从预定到达时刻开始计时，20/s 的 p95 由 16.86 秒降至 13.56 秒，其中调度延迟 p95 由 15.86 秒降至 12.56 秒。10/s 对应的端到端 p95 从 3.37 秒降至 0.14 秒。

| 候选场景  | 有效反应 / 实际头像批次 | 每批最多变更 | 最老头像待办（秒） | 最老 Ticket 待办 A → B（秒） |
| --------- | ----------------------: | -----------: | -----------------: | ---------------------------: |
| 单人      |                 67 / 33 |            4 |               0.86 |                  0.62 → 0.87 |
| 分散      |                134 / 98 |            2 |               0.67 |                  1.83 → 0.67 |
| 热点 20/s |                792 / 87 |           48 |              16.03 |                36.95 → 33.31 |
| 热点 10/s |               400 / 115 |            6 |               0.80 |                28.68 → 19.45 |

A 的 10/s 窗口有 5 个首响为 `command_resolution_pending`。按账号、目标、操作核对，每个受影响的组合均计划 10 次，取得 9 个成功回执且数据库只有 9 条对应收据。基线脚本没有保存原 token。B 的 20/s 窗口有 7 个首响 pending，均集中在第 39 秒，4 次撤赞等待 PostReactionInfo，3 次评论等待 Article 编号行。按原 token 查询，7 个都没有持久收据。在结果库的独立克隆上按原 token 和参数重试，7 个全部取得成功收据，再重放一次均得到相同的结果和 operation_ref。原窗口的首响和吞吐保留实测值。其余场景两端的命令均成功，单人 B 有一条返回落在窗口末尾之后。

所有窗口追平后，事实与 bitmap、计数及排序前五人数一致，Source、Ticket、Board 各层对账差异为零。单人场景本轮评论及点赞 p95 分别增加 124 和 39 ms，未达到低争用增量 ≤ 20 ms 的优化目标，分散场景三类命令均达到。热点 20/s 仍有编号行和反应计数行排队，首响成功率为 1,193 / 1,200。逐命令样本、数据库等待采样和恢复记录位于本 checkout 的 `.playwright/reaction-preview-perf/`。

在完整测试套件停止后，从相同种子重新克隆两库，以 B → A 的顺序复测低争用，B 使用当时最新的候选代码。单人仍为每版 100 个请求，分散为每版 200 个，600 个首响均成功。两端开始时的 1 分钟 load average 为 9.6、8.2。

| 反序复测（表中仍以 A → B 展示） | 整体 p50 / p95（ms） |  评论 p95 |  点赞 p95 |  撤赞 p95 |
| ------------------------------- | -------------------- | --------: | --------: | --------: |
| 单人                            | 53 / 175 → 54 / 151  | 216 → 229 | 148 → 128 | 165 → 110 |
| 分散                            | 33 / 121 → 31 / 122  | 124 → 137 |  77 → 123 | 110 → 106 |

反序时单人三类命令均在 20 ms 增量以内，分散点赞增加了 46 ms。合并两轮的单人评论样本，每版 66 次，p95 为 201 → 229 ms。低争用整体体验接近，但各类命令的 20 ms 增量目标仍未稳定达到。

同一最新候选随后单独复测 20/s 热点。60 秒内 1,200 / 1,200 条命令返回成功，吞吐 20.0 次/秒，整体 p50 / p95 为 20 / 107 ms，按预定到达时刻计时的 p95 为 111 ms。评论、点赞、撤赞分别为 121、90、96 ms，无请求超过一秒。800 次实际反应合并为 116 批，每批最多 11 次，最老头像待办 762 ms。Ticket 待办峰值仍为 27.28 秒；排空后，10,000 条事实与 bitmap、投影人数和前五顺序一致，Source、Ticket、Board 对账均为零。此窗口和首轮同为 20/s，其差距反映了共享开发机上尾延迟的波动。
