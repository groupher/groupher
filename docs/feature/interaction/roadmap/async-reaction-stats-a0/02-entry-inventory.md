# A0.2 入口及依赖清单

状态：本次基准的入口与依赖清单已交付，包含源码推断、实际SQL样本及明确的现行缺口。180个文字候选文件已归类，并以实际模型注册、完整相关catalog、间接Job/维护及SDK输出补查；不把候选数量当成调用图证明。锁类型为代码推断时不代表实测，未测量持锁时间一律不填数字。

## 已核对的读写链路

以下路径以 `backend/api/lib/groupher_server/` 为根；resolver 路径位于同级 `groupher_server_web/`。

| 入口与调用链 | 实际数据与事务 | 锁证据等级 | 副作用及新架构归属 |
| --- | --- | --- | --- |
| `groupher_server_web/resolvers/cms/interactions.ex` → CMS.Interactions → Reactions.Upvote | GraphQL 接入普通 Article/Comment 互动，交由领域 Command | 当前基线小样本真实入口通过；持锁归因尚未完成 | 保留前台身份、Gate、Receipt，异步结果字段合同待冻结 |
| `cms/interactions/reactions/upvote.ex` → `receipt_pipeline` → `Gate.post_upvote_query` → `change_fact` → `record_post_upvote` | Post 专用 Fact、Analysis context/participant、同步 Projection、MetricEvent、Effects 在命令事务内 | 代码：Fact 唯一约束；Projection 共享行写锁。历史审计不是本次实测 | Fact/Receipt 留前台；Stats、Analysis、Preview、Ticket 等离开同步事务 |
| 同模块通用 `change_upvote` | 其他 Article/Comment：Fact → sync_state → metric → achieve → enqueue_effect | 代码：通用准入及各自投影行锁；不能沿用 Post 的 SQL 次数 | 保留不同目标准入；Comment 不增加 Article 专属效果 |
| `cms/interactions/reactions/emotion.ex` → `prepare_emotion` → `change_emotion` → Projection | Article/Comment 表情事实按目标、用户、具体表情区分，保留功能启用检查 | 代码：事实唯一键与表情投影行；未采样 | 每种表情独立 Stats；Analysis 参与人数另去重 |
| `cms/interactions/persist.ex` → insert_fact / find_collect / attach_collect_folder / detach_collect_folder | 包含跨 Context 暴露的收藏事实与收藏夹嵌入投影，调用方拥有事务 | 代码；需要沿 Accounts.CollectFolders 命令继续闭合 | 收藏移动与有效关系变化区分，不能重复计数 |
| `cms/interactions/projection/sync.ex` → PostReactionInfo、EmotionInfo 等 | Bitmap、Count、interaction_revision 同步更新；修复入口同模块 | 代码：目标共享投影行互斥；本次实验表验证不能当作业务证据 | 后台 Stats 与在线重建共用发布凭证及锁顺序 |
| `cms/interactions/member_previews/workflow.ex` / projection.ex | 工作流说明要求 writer 持 ReactionInfo 或 EmotionInfo 锁后申请；facts 映射包含 ArticleUpvote 与 CommentUpvote | 代码；实际后台 SQL 与等待待补 | Preview 独立调度、独立 revision；不锁 Stats |
| `cms/outbox/dispatcher.ex` → WorkerRegistry → Oban.insert_all | 100 条源事件 FOR UPDATE SKIP LOCKED；每事件一个 Job；入队数量校验后清 wakeup_pending，同事务交接 | 代码；独立新协议原型已跑，现行业务派发未采样 | 保留可靠交接，改运行时组批，不能只增大领取批量 |
| `analysis/metric_event/persist.ex` / hourly_snapshots.ex | 依赖同步投影 total_after 和 revision；小时基准也读取当前计数 | 代码；新 Analysis 独立实验有本地证据，正式入口尚未验收 | 有效变化事件、小时净值、周期检查点替换同步总量依赖 |
| `analysis/participation/persist.ex` → detach_account | 单事务清 MetricEvent 身份、调用 CommentEvents 脱离、删可展示 Fact、将 participant 的 user_id/listing_ref 置空 | 代码；没有注销持锁时长实测 | 注销必须覆盖尚未派发、已领取和重试身份，不能只清当前聚合映射 |
| 同模块 merge_binding | 移动小时参与关系、删除原关系、迁移 participation fact 绑定 | 代码；需要与 MetricEvent 合并入口一起核对 | 历史归属与当前授权分离，迟到事件按持久归属只入账一次 |
| `accounts/upvotes.ex` → paged_articles | 读取 ArticleUpvote、Article、Binding 与当前可见范围；分页基于事实身份 | 代码：普通 SELECT；不写公开统计 | 保留私人事实查询，不改为延迟 Bitmap 判断本人状态 |
| `cms/articles/commands/permanently_delete_trashed.ex` → Trash aggregate | receipt/direct 两条 pipeline；Gate 后调用 permanently_delete_loaded/delete_loaded | 代码；聚合内清理及数据库级联仍需逐项闭合 | 删除即时撤权；事件不能随目标级联丢失，独立删除凭证防复建 |

## 数据库隐式写入

`20260813163000_create_artiment_reaction_projections.exs` 为 Article/Comment ReactionInfo 与 EmotionInfo 目标引用配置 `on_delete: :delete_all`，表情用户引用存在 `on_delete: :nilify_all`。这是数据库级联路径，不能只枚举 Command。当前所见仅为迁移源码，后续需通过最终 catalog 核对全部 FK，覆盖后来迁移的调整。

## 清单闭合边界

后续各节已补充 Collection、多类型、删除、Binding、Job、Seed、触发器及前端读取方；不能继续把这些已完成的源码核对列作完全未开始。原始索引、实际15张模型表扩展及SDK/共享宏补充现已逐项归属：[180文件、来源行与文件哈希](evidence/entry-candidate-classification.json)，可用 `python3 scripts/experiments/interaction-a0/index-entry-tables.py` 重建，再用分类脚本复算。历史DDL55文件、测试夹具19文件、SDK选集2文件，其他归属逐项列在JSON；间接Job/维护与模型注册的真实链路由后续源码审查补充，而非据“没有未归类文件”自动判定。

Account 范围未找到完整公开注销发起端，这是一项现行能力缺口，不要求在 A0 新建注销流程。已存在的 detach helper 与物理删除保护均进入目标合同。

实际 SQL 只对已运行场景给出样本；其他入口的事务和锁标注为源码推断，持锁时长未知。A0 不以为每个派生入口补齐性能压测作为完成条件，也不把少数真实入口的采样值复制给全部入口。

原始定位结果保存在 `.playwright/interaction-a0/entry-references.txt`（144 个文字命中，非完整调用图）。不能用命中数量或此表覆盖的入口数证明全量审计完成。

## 最终 catalog 取证及新增依赖

已从实际 A0 test 库获取[相关外键 catalog](evidence/interaction-foreign-keys.json)，共 181 条筛选结果；筛选范围含事实、投影、参与者相关源表以及 Article/Comment/User/Binding 被引用目标。这不是全部数据库约束的枚举，不能替代对其他目标及触发器的审计。PostgreSQL delete_action 中 c 为 CASCADE、n 为 SET NULL、r 为 RESTRICT。

| 实际表 | 被引用目标 | 删除动作 | 目标合同影响 |
| --- | --- | --- | --- |
| cms.article_upvotes / comments_upvotes | Article/Comment 与 User | CASCADE | 目标物理删除可直接改变 Fact；User 的 FK 虽为 CASCADE，但实际 DELETE/TRUNCATE 在触发器层先被拒绝，不能把级联声明当成已支持账号删除入口 |
| cms.articles_users_emotions / comments_users_emotions | Article/Comment 与 User | CASCADE | 不能只扫描互动 Command；身份清理前保留具体表情与重建范围 |
| cms.article_collects | Article 与 User | CASCADE | 私人收藏清理仍需确认统计与待办归属 |
| cms.*_reaction_infos / *_emotion_infos | 对应 Article 或 Comment | CASCADE | 独立发布/删除凭证不能随这些投影一起消失 |
| cms.article_participants | Article / User | CASCADE / SET NULL | 解除映射与历史匿名统计分开，用户删除后不能从重试载荷复建映射 |
| accounts.collect_folder_entries | Article 与 Binding | RESTRICT | 收藏夹聚合存在额外删除顺序，需沿正式删除聚合核对 |

扩展[文字引用候选清单](evidence/entry-field-references.json)覆盖 backend/api/lib、dev seed、test/support 及 Core/Community/Dash，剔除 generated，共 456 处、106 文件。它用于逐项审计分配，不能视为语义调用图或全量完成证明。

搜索写入实际位于 `cms/search_artiments/algolia.ex`：upsert 使用 addObject，指标使用 partialUpdateObjectNoCreate，删除使用 deleteObject；当前请求构造未附带本文要求的文档版本条件。`projection/article.ex` 会读取 ArticleStats.search_counts。仅由当前代码不能认定远端支持或不支持条件写；A0.3 必须核实提供方能力或选择可靠对账方案，F11/F24 仍未通过。

在本次 literal 反查中，Analysis.Participation.detach_account 的声明与委托可见，但未找到完整公开注销发起端。清单将其记为现行能力缺口，不能凭函数存在宣称注销流程已覆盖全部积压，也不以在A0补造注销功能作为完成条件。

## 收藏与删除聚合的进一步闭合

以下均为基准 SHA 的源码证据，未实测的锁等待、持锁时间保持未知。[具体文件与哈希](evidence/entry-review-collection-deletion.json)。本次 CodeGraph 对 Elixir 名称返回的是无关 TypeScript SDK 符号，不能用于证明这些链路；以下直接核对实际 Elixir 源码。

| 真实入口 → 调用链 | SQL/事务与锁（源码推断） | 数据变化、副作用与目标合同 |
| --- | --- | --- |
| Accounts.CollectFolders.Commands.Add.run_receipt/run_direct → prepare_gated_add → CMS.authorize_interaction_in_transaction → apply_collect_change_in_transaction → Persist.add_in_transaction → interactions_attach_collect_folder | 顶层 pipeline 拥有事务；Fact 与 folder entry/total_count、ArticleCollect 内嵌 folder 投影一起写入；实际 Gate 与集合行写锁需场景采样 | folder membership 和账户级 collect Fact 是两个确认单位。只在 Fact 从无到有时产生有效互动；移入第二个文件夹不能再增加公开收藏人数 |
| Commands.Remove → Persist.remove_in_transaction → maybe_undo_collect → maybe_detach_collect | 在相同命令事务内检查 remaining_in_account? 与 remaining_in_folder?；需要原子处理跨文件夹剩余关系 | 仅最后一个账户级 membership 消失才调用 CMS 的 remove Fact；还存在其他 membership 时只删除 folder 投影，公开计数不能减一 |
| Commands.Delete → Persist.delete | 只允许删除空文件夹；direct pipeline，没有 CMS 互动 Fact 写入 | 不应为删空文件夹制造互动事件；拒绝非空删除的条件仍归 Accounts |
| Comments.Commands.Delete.execute → Gate → Summary.with_change → revoke solution / pin delete / Lifecycle.transition / Persist.tombstone → MetricEvent + Effects | Receipt 命令事务；父文章 Summary 聚合保护、Comment 状态及正文软删除；不是 Comment 物理删除，不能声称触发 FK cascade | 保留原 Fact 的历史及公开可见性由当前状态约束。未来硬删除属于独立入口；不能在 A0 清理矩阵中把当前软删除误列为自动物理清理 |
| Articles.Commands.PermanentlyDeleteTrashed → Trash.permanently_delete_loaded → ticket unlink → Lifecycle.lock/transition → AlertWall mark → retained history/version purge → Repo.delete | 调用方事务内先处理 RESTRICT 引用，再删除 Article；Fact、Comment 与投影后续依最终 FK 级联；Lifecycle 显式锁是独立于 Stats 的生命周期保护 | 可靠删除凭证、待办终止与外部删除必须在新合同中明确持久化，不能把依附 Article 的投影行当永久防复建依据。当前代码 `_ = SearchArtiments.Indexer.enqueue_delete` 忽略返回值，其可靠性需继续沿 Indexer 核对，不能据此证明外部删除一定交付 |
| Outbox.Dispatcher → WorkerRegistry → Jobs.outbox_new → Oban.insert_all → wakeup_pending=false | 同事务领取最多 100 条 FOR UPDATE SKIP LOCKED；只有入队条数等于来源条数才交接；非法 worker 写 failed 并增加 failure_generation | 现行方案仍是一源事件一个 Job。运行时组批改变的是后续消费单位，不能仅把 Dispatcher 批量 100 调大便宣称完成合批；全部 worker 订阅仍需逐一核对 |

账号注销目前只能确认 `Participation.detach_account` 的内部协议，未定位到完整公开发起端；实际用户物理删除又被数据库拒绝。两项证据共同作为现行缺口交给A7，不能把“声明了detach”视为注销入口已完成迁移。

## 类型、私有读取及历史归属约束

| 已核对的实际链路 | 当前行为与异步迁移约束 |
| --- | --- |
| Artiment.Matcher.match_interaction | 当前支持 Post、Blog、Changelog、Doc、Comment；前四者规范 Article Fact + 各自投影，Comment 使用独立事实/投影且 collection?=false。Ticket 不在这个普通 Reaction registry 中，不能凭它是 Article 就自动接受同一互动合同 |
| Reactions.Emotion.change_emotion | Gate 后检查社区功能与具体 emotion；Article 禁止保留名 upvote/collect，Comment 需要原请求社区上下文。有效写入后同步投影并用 total_after/revision 记录 Article MetricEvent；Comment 当前跳过该 Article metric。事件消费者矩阵必须保留这项业务差异 |
| Reactions.CollectChange.apply | 既可由 CMS Collect Command 调用，也可加入 Accounts 收藏夹最外层事务；有效变化依次同步公开投影、Analysis metric、作者成就和 Outbox。现行 collect 的 add/remove 成就分别 inc/dec，与 Post upvote 的只增不撤规则不同，不能统一成同一奖励逻辑 |
| Interactions.Projection.Query.viewer_state(s) / article_states_for_paths | 当前私人互动状态仍来自派生投影与 Bitmap；批量路径先经 FrontDesk/Gate，匿名不编译成员判断。异步后此读取必须改为本人 Fact，不能只改 mutation 返回体而保留异步 Bitmap 判本人状态。真实原型只验证了 mutation 的 Fact 读回，正式批量私人查询属于后续 A5 验收 |
| ArticleStats.for_article / snapshot / search_counts | 公共计数合并 ArticleStats、ReactionInfo 与 EmotionInfo；各自拥有版本。missing projection 不能无条件返回零。Views、Comments 版本不能用 ReactionStats revision 覆盖或排序 |
| CMS.Insights.InteractionFacts.facts | 当前公开互动人数从实时 Fact、可见评论作者及回复做 UNION，先经 Gate；Ticket 返回空普通互动集合。它服务当前可见互动而不是历史 Analysis，也不能直接替换成允许延迟的 Bitmap |
| Articles.BindingPersist.move_binding → Analysis.MetricEvent.reassign_binding / merge_binding | 现行移动/合并会改 raw MetricEvent 的 community/binding，并合并 archive 与 participation；合并前拒绝已被收藏的来源 Binding。候选事件合同的“固定历史归属”与现行重归属语义存在差异，后续应明确切换为目标合同，不能把已有重写历史行为误记为已经采用不可变历史归属 |
| Participation.detach_account | 原事务清 MetricEvent 的 user_id/fact_id，脱离 CommentEvents，删除可展示 ParticipationFact，再清 participant.user_id/listing_ref；原注释要求调用方先停止新互动。当前 Accounts 与公开 Account schema/resolver 范围未发现完整注销发起命令；明确列为现行缺失入口，不能凭 helper 存在视为已实现。User FK 级联规则已登记，但当前物理删除被 ALWAYS 触发器拒绝，不能当成可执行注销链路 |

以上为源码审计，当前没有这些非 Post-upvote 入口的持锁时长样本。新合同不能借“冻结”掩盖现行 Binding 归属、Collect 成就和私人 Bitmap 查询的行为差异。

### 修复、Seed 与派生任务

- `ArticleStats.rebuild_interaction_fields → Projection.rebuild_counts` 当前只按已有 Bitmap 基数修复计数，并推进共享互动版本；它**不从 Fact 重建 Bitmap**。事务先给 Article 加 KEY SHARE，再按 emotion 排序锁既有表情行、更新表情 Count，最后锁固定 ReactionInfo。新全量修复合同必须重新读 Fact，不能沿用此方法的名字就认定已满足。
- `CMS.Seeds.Articles` 的点赞/表情和 `CMS.Seeds.Comments` 的点赞/表情通过实际 `CMS.Interactions` 命令；它们是批量写入口，必须在新事件/重试合同内，不能因为是 Seed 就绕过 Fact 事件原子性。实验的加速 prior_state 仅准备身份映射，测量动作仍经真实 GraphQL，属于显式隔离夹具。
- `Jobs.CMSOutboxInteraction → CMS.deliver_outbox(:interaction) → Workflow.Interaction` 负责现行投影、成就、通知、Search 指标唤醒与 Ticket 缓存。PostUpvoteDelivery 以事件内两个 checkpoint 分别原子记录 Preview 申请和 Ticket/成就，防止重试重复奖励；它们不是新通用 Dispatcher 已实现的订阅。
- `Jobs.MemberPreviewRecovery → CMS.recover_member_previews → Workflow.recover` 查到期 batch 与缺失/终态 Oban job，最多 100 条；再取得目标投影锁及 batch 行锁，替换遗弃任务。资料变更扫描还会按 Fact 目标分页刷新名单。新 Preview 的最后一次自动追平与资料脱离必须覆盖这两类非互动入口。
- `Articles.ArticleLite` 仅在按点赞数排序时加入 ReactionInfo，排序/游标直接依赖其 upvotes_count；异步后列表顺序允许短暂滞后，但游标必须与本次实际排序版本一致，不能用本人 Fact 直接替换公开排序字段。
- `Tickets.VisibleSources` 先核对当前社区、公开父文章及 Comment Gate，再读取来源统计用于公开卡片；其真实参与人数另走当前可见 Fact 的去重汇总。不能把 Ticket 反馈人数等同于来源 upvotes_count 之和。

上述源码边界已核对，实际 SQL 与等待仍需按受影响场景补采；不将该段当作已执行的全量后台成本样本。

## 已核对的前端与 SSR 读取方

以下从 CodeGraph 的准确文件模式读取，已核对 A0 与原 checkout 文件哈希一致；只有源码证据，没有异步前端验收。自然语言 explore 对复合名称命中无关符号时不作为本链路证据。

| 读取入口 / 调用方 | 当前读取及合并规则 | 新合同归属 |
| --- | --- | --- |
| `query/articleStatsNormalize.ts` → `normalizeArticleStats`；`query/articleStats.ts`、mutation result 与 Community SSR 共用 | 公开 Count、emotionCounts、snapshotAt 与 views/comments/interaction 三种 revision 统一 DTO；没有私人 Bitmap 数据 | A5 保留公开模型各自版本，缓存不能存入某个账号修正后的 Count |
| `hooks/useArticleStates/shared.ts` → `composeArticleState`；详情与列表 hooks | 公开 Stats 与私人 viewer/interaction 分开读取，再叠加 Receipt 和成员 Preview；陈旧 snapshot 每挂载至多触发一次失效 | A5 的私人 Fact、读取屏障与独立 Preview 版本；不是只改 mutation 返回字段 |
| `query/mutation/articleReceipt.ts` → write / isNewer / overlay；七个直接消费文件 | Receipt 以 accountScope/entityKey 保存；当前用 interactionRevision 与公开 Stats 比较。shared hook 仅在公私版本均追上确认版本后清除 | 公共发布版本与本地命令顺序不能继续混用；具体屏障和算例见合同补充 |
| `query/mutation/useArticleUpvote.ts`；详情与多种文章卡片 | 当前 `patchActiveStatsChanges` 会修改 active ArticleStats 缓存中的乐观 Count；按钮状态按 Receipt、viewerState、optimistic state 的优先顺序读取 | 私人按钮和公开 Count 分别合并；有完整同版组合时才计算本人修正。严格 canonical public 缓存是 A5 目标，当前尚未实现 |
| `query/mutation/optimistic/toggle.ts` → `enqueueOptimisticToggle` | QueryClient 下按账号/操作/entity 保留一个执行与最后意图缓冲，前次执行结束才发送后续状态 | 已有单 lane 串行不能误写为并发加撤缺陷。A5 继续覆盖迟到私人查询、其他 lane、切号与重放场景 |
| `query/revisionGuard.ts` → `preserveCommentProjection`；`query/comment.ts` | Comment reaction 与 replies 分属版本；较旧字段保留原值，同版回复摘要冲突保留旧值并告警 | 通用 ReactionStats 不能接管 repliesRevision；Comment 私人状态仍需单独 Fact 合同 |

[准确文件及哈希索引](evidence/frontend-contract-consumers.json)。这些调用方是必须迁移/验收的真实入口，本次没有将 A5 目标行为写成已经交付。

## 公共作者标识、成就与 Ticket 快照

[源码与哈希](evidence/entry-review-public-badge-achievement-ticket.json)，以下没有真实持锁时长样本。

| 入口及事务 | 归属与迁移约束 |
| --- | --- |
| `Comments.InteractionResponse.many` → `Interactions.viewer_states` + `AuthorRelationState.upvoted_ids` + solution 查询 | 作者点赞标识从 CommentReactionInfo 的 Bitmap 读取，是公共作者关系标识，不能与“当前查看者本人 Fact”混为一谈。公开 Count、作者标识与其 Bitmap 使用同次 Stats 发布版本；本人按钮改读 Fact，solution 仍归原 owner |
| `Accounts.Achievements.Commands.Achieve.run/downgrade` → advisory transaction lock → Persist.ensure/find/update | 当前用户级串行键为 `achievement:user:<id>`；`apply_in_transaction` 不自行取锁。异步化时，多篇 Article 属于同一作者的奖励仍竞争用户级聚合，不能认为移除了目标 Stats 锁就消除了所有共享写入。未作因果性能归因 |
| `FeedbackReads.snapshot` → repeatable-read + Gate/paths/ArticleStats/participation | 数据库一致快照不等于不同异步模型的业务进度一致。Ticket 指标与去重参与人数各有 owner/版本；参与状态 pending/failed 时使用 null，不能补零 |
| `AchievementProof.call` | 缺少账户成就行时返回零值 DTO；它不是 ReactionStats 已发布模型丢失时返回零的依据，不应复用这项缺省规则 |

## 实际触发器、物理表写入与前端差距

[实际非内部触发器 catalog](evidence/interaction-triggers.json)在 G0-dev 同 SHA 的隔离 test 库只读采集，选定 Interaction 目标、Fact、投影、Binding 和身份表共 19 项。`accounts.users` 的 `block_users_physical_delete` 与 `block_users_truncate` 均为 ALWAYS，函数无条件抛出 `23514/account_users_physical_delete_forbidden`。因此先前 FK 表中的 User CASCADE 仅是引用规则，当前普通物理删除会在级联前拒绝；这与未找到完整注销发起 owner 一致。Comment 父目标、Article/Binding 身份及保留历史的触发器也进入删除合同，不能仅清理应用显式写入。

[物理表文字引用](evidence/entry-physical-table-references.json)额外发现 305 处、69 文件，区分历史迁移与活跃路径。`Comments.SchemaGeneration` 对这些表作空库/结构来源校验，不是另一条互动 Fact writer；后续正式改表必须同步构建所需 schema 指纹。`Seeds.FullCommunity.delete` 先执行社区 Lifecycle request/schedule/destroy，再在自身事务里 `Repo.delete(community)`，属于维护级联入口，不能仅核对 Article Command。

前端进一步核对发现：Article upvote 的 `patchActiveStatsChanges` 当前会给 active ArticleStats 查询暂存乐观 Count，并在 owned value/revision 仍匹配时回滚；这不是 A5 目标要求的严格 canonical public 缓存。Collection 操作当前不做同类公开计数乐观补丁。Comment Receipt 保存整份 publicProjection，再叠加单个 `viewerEmotion`；它不能直接承担多 emotion 维度的独立私人确认。上述现行同步行为并非本次已修复项，A5 必须明确重做与验证。

## 正式 GraphQL 原生 SQL 样本

新增 `comment.emotion` 的 first/replay/duplicate/undo 四个原生 SQL case，并登记 Registry 与样本维度；`pnpm check:scenarios` 和 `scenario:affected --base 27025a975...` 成功。独立游客读回与本人 Fact 计数在采样窗口之外验证，实际请求用现行生成 GraphQL 文档。[完整命令、样本及源码](evidence/native-interaction-sql-result.json)。未启用严格预算。

| 当前同步入口 | 首次 | 同命令重放 | 新 ID 重复 | 撤销 |
| --- | ---: | ---: | ---: | ---: |
| Post upvote | 34 | 25 | 本轮不含此 case | 31（撤销重放 25） |
| Comment upvote | 49 | 12 | 33 | 43 |
| Comment emotion HEART | 54 | 12 | 36 | 48 |

这些 SQL 数只对应表中选定原生文档与 size=1 夹具，不与 P3 不同预置身份、字段、后台配置的 mutation SQL 直接相减。未测得的持锁区间仍为未知。r1 总体 11/12 passed，唯一失败是新 Comment 撤销测试错误期待显式零项；现行 sparse emotion API 省略零值项。修正测试并独立断言 Fact 已删除后，r2 四项全部通过（4 passed / 119 excluded）。其他八项原用例及其源码未变，保留 r1 的八项有效样本，不把 r1 总体写成通过。

## 报表、目录排序与旧字段的归属

[源码与哈希](evidence/entry-review-report-order-metadata.json)；本节 SQL 形状为源码推断，无持锁时长实测。

| 入口 → 数据访问 | 当前边界及目标合同 |
| --- | --- |
| `FeedbackDirectory.page → FeedbackReads.paths → source_rows`；授权来源子查询 SELECT Count 与来源字段，另读 `FeedbackSummary.relation_revision` | 目录关系版本与来源 Stats 指标版本独立。A6.4 订阅发布事件更新指标，不能因为关系游标已推进就认定 Count 与其他模型同版 |
| `Analysis.Participation.Query.visible_members`；当前 Gate Binding + ParticipationFact/Participant/User JOIN + Upvote/Emotion EXISTS | 输出当前可见成员，要求 Fact 身份及用户仍匹配；与历史动作次数、小时末值不同。不能把参与报表一律改读延迟 Bitmap 或历史累计人数 |
| `Article` Pagi custom field → `ArticleLite.upvotes_field` / `article_reaction` binding | 点赞排序及游标直接依赖公开投影；正式改表时要同步 ORM/Pagi 的绑定和字段表达式，单改 GraphQL DTO 会遗漏此读取方 |
| `ArticleMeta.upvoted_user_ids` Schema / changeset | 仍有数组声明；当前同名表达式检索只发现定义与实际 ReactionInfo 读写，未发现单独业务更新。不能因此将旧嵌入数组当作另一份权威，也不以其存在引入目标合同兼容分支；泛型 changeset 可承载字段的事实另行保留 |

## 间接 Job、注册路由与保留期

[具体源码及哈希](evidence/entry-review-jobs-maintenance.json)。下列事务和锁为源码证据，不报告未经测量的持锁时间。

| 入口与调用链 | SQL/事务及新合同归属 |
| --- | --- |
| `ReportThreshold → AlertWall.evaluate_report_threshold → ReportReview.evaluate` | SELECT 举报/当前 Item/当前版本及有效举报人数；达到阈值后独立事务中先校验 CMS 目标，再 `Item FOR UPDATE` 与重算阈值，调用 CMS 限制内容。属于私有审核与生命周期撤权，不直接改变 Reaction Fact/Stats，不进入公开互动人数 |
| `AccountEvent.perform(follow/undo_follow) → Accounts.fans_deliver_event` | 当前有限两类社交关注事件；与普通内容 Reaction 及注销入口区分，不能用该 Job 推断已存在账号注销流程 |
| `ProfileProjection(ticket_feedback/member_preview) → CMS` | 资料变更刷新两类公开用户摘要，各自重试。不是新互动变化，不新增成就/动作次数；头像展示与身份脱离由 Preview owner 负责 |
| `MemberPreview / MemberPreviewRecovery → CMS.refresh/recover_member_previews` | 到期发布与缺失/终态 Job 恢复分别有入口，早到任务 snooze；仅配置 Oban 重试不能代替恢复器扫描或最终一次无新输入追平 |
| `ArticleInsightsAggregation → Analysis.Aggregator.Workflow.drain` | 各自有界事务推进 Upvote/Emotion 基线、脱离快照、MetricEvent 与 CommentEvents；失败在回滚后登记。A6.2 迁移必须覆盖全部来源队列，不把 A0 的单来源适配器当成正式产品已接完 |
| `ArticleInsightsRetention → Maintenance.Workflow/Persist` | 调用方事务内 `FOR UPDATE SKIP LOCKED` 选已聚合 raw ID 后删除；小时记录先 `MetricArchive.archive!` 再删。新消费者确认及历史修正依据满足后才能清理，不能单凭 Oban Job completed 或事件时间早就清来源 |
| `CommandReceiptRetention → CMS.command_receipt_prune_expired` | 每批1000、最多100批；Receipt保留期与事件/待办确认独立，实验清理成本仅计算其实际调用及限定GC，不冒充全部生产保留期 |
| `CMSOutboxScheduleCheck → Outbox.ScheduleCheck` | 扫描持久来源与唤醒状态、恢复缺失调度；WorkerRegistry 为有限路由，不把数据库 worker 字符串当任意模块。新公共层保留可靠唤醒，不拓展成通用工作流 |
| `SearchIndex.sync_article_metrics` / `TicketFeedback.perform` | Post 搜索先检查较旧本地 Job；Ticket 拥有自身 intent、Failed 标记和 snooze。前者不能证明远端拒绝旧写，后者不能用 Stats Todo 代为确认；目标分别归 A6.3/A6.4 |

当前 Interaction WorkerRegistry 只接 `upvote_changed / post_upvote_added / post_upvote_removed / collect_changed / emotion_changed` 五种持久事件。通用 upvote route 未区分撤销通知，Post 专用 remove 则跳过新点赞通知；该现行差异已进入新合同与后续验收，不在 A0 修改生产链路。

### Snapshot、贡献缓存及删除键集合

[源码证据与限定结论](evidence/entry-review-cache-delete-keys.json)。`SnapshotRefresh → Snapshot.Query` 的 Article summary 只有标题、路径和更新时间，Comment summary 为正文摘要及身份，不含 Reaction Count。`ContributionCache` 读取独立的日期贡献记录，`CommunityFindings` 读取 Receipt/诊断，`Comments` Job 仅有社区订阅效果；不能把这些相关名字都当成 ReactionStats 消费者或额外计入 G4 覆盖。

永久删除有一项具体缺口：`Trash.permanently_delete_loaded` 在 `Repo.delete(canonical)` 后才 `Indexer.enqueue_delete`；Job 只保留 thread/id，而 `Indexer.delete_article` 执行时查询当前 ArticleBinding 来拼社区文档键。当前 FK 级联可先删除 Binding，因此这个载荷不能证明覆盖所有曾发布远端键，且 enqueue 返回值被忽略。这里是源码风险，没有远端实测。目标删除合同必须在删除事务内持久化完整键集合，不能在删除后依赖已经消失的关联反查；具体数据结构见 [外部写入合同](03-contracts.md#外部写入顺序)，由 A6.3/A7 验收，不在 A0 修改正式删除链路。

## 具体模型、SDK及低层写入口最终补查

[结构补查](evidence/entry-structural-review.json) · [20个实际编译模型](evidence/physical-model-types.json) · [完整只读catalog](evidence/interaction-catalog-v2.json)。实际模型展开得到5张Fact表和10张分线程ReactionInfo/EmotionInfo表；原九表文字模式没有完整覆盖Blog/Changelog/Doc/Post表情投影，故保留原索引并补v2，不能用原169文件数作为最终范围。扩展检查得到363处物理表引用、76文件；最终候选并集180文件。新发现主要是模型/共享宏及SDK选集，未发现另一组Fact持久化owner。

完整相关catalog共347个FK、72个非内部应用触发器、44个实际ID/FK列类型。15张Fact/投影表均出现在FK结果中，且这些表自身没有非内部触发器；所有应用触发器函数定义一并保留，未发现直接引用这15表的函数体。Article为uuid，其余已核对ID为bigint；这修正了候选合同统一假设UUID的问题。全catalog比先前筛选的181FK/19触发器范围更宽，旧取证按当时范围保留，不混写数量。

| 补查入口 | 事务/SQL及归属 |
| --- | --- |
| `CMS.add_report_projection/remove_report_projection → Projection → Projection.Sync` | 存在可直接调用的`reports_count`写能力，锁ReactionInfo后更新Count；没有自己的Fact/Receipt/Event边界，不能宣称它不存在。字面反查仅找到定义/委托，未找到业务调用端。新公开ReactionStats不纳入Report；低层旁路由A1/A7去除或收敛，不增加兼容别名 |
| `Model.Interaction.ReactionInfo/EmotionInfo`宏 →10个具体模型 | 共享字段/唯一约束与不同真实目标FK由宏展开，不能只查Post类名。`users_count/latest_users/preview_revision`等通用表情字段也受影响，归Stats/Preview各自版本 |
| `sdk/gql/comment/create_comment.gql`、`reply_comment.gql` | 返回Comment本人状态、作者点赞标识、表情名单，以及父ArticleStats；后者还返回嵌套replyToComment。它们也是A5 Schema/生成与公私版本组合消费者，不只迁移浏览器hooks |

当前缺口按真实边界保留：完整注销发起端未找到；Report低层投影有写能力但无已确认业务调用端；外部删除键集合及远端旧写未实测。以上是清单结论和后续验收映射，不要求在A0实现这些生产功能。维护、修复及Seed必须遵守目标Fact/Event或显式reconcile合同；任意仓库外手工SQL无法靠代码清单约束，不能把catalog取证说成所有外部写入已受控。
