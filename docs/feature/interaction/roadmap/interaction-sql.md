# FrontDesk 与 Interaction 全链路 SQL 优化

> 状态：planned

[现行合同](../README.md) · [SQL 验收指南](../../../infra/tooling/backend-sql-performance.md) · [业务场景验收](../../../infra/tooling/acceptance/scenarios.md)

先用普通 Post 点赞和撤赞验证两项收益。第一项是让 FrontDesk 只读取命令需要的文章身份。第二项是让提交后的结果组装复用已确认的路径，减少无关投影读取。B0～B3 保持 GraphQL、前端缓存和 Receipt 持久合同不变。只有测到剩余成本值得承担跨端改造时，才进入 B4 的合同调整。

## 历史基线与归因

[PR #646](https://github.com/groupher/groupher/pull/646) 的单个登录用户样本记录了完整 GraphQL 请求。下表后两列是保留事务写入流程时的探索区间，尚未实测，不能用作 CI 门槛。

| 阶段   | 首次点赞实测 | 同 ID 重放实测 | 首次探索 | 重放探索 |
| ------ | -----------: | -------------: | -------: | -------: |
| 事务前 |           16 |             16 |     4～7 |     4～7 |
| 事务内 |           13 |              4 |       13 |        4 |
| 提交后 |            5 |              5 |     2～3 |     2～3 |
| 合计   |           34 |             25 |   19～23 |   10～14 |

两条路径在事务外都执行了 21 条 SQL。即使省去提交后全部读取，首次仍有 29 条。先核对请求入口能让首次和重放共同受益。事务前还包含身份与请求上下文，不能把 16 条都算到 FrontDesk。原评审提出的首次 14～20 条需要更激进的假设，包括提交后仅 0～1 条，现阶段没有证据要求为此改变合同。

B0 固定提交、工作区补丁、身份、选集、夹具、队列及监测条件，用 [PostVotesTest](../../../../backend/api/test/performance/posts/votes_test.exs) 和 [SQL 场景预算](../../../../scenarios/budgets/sql.json) 对照。记录每条 SQL 的阶段、调用来源、用途、次数、耗时与可复用字段。单独归因预加载、Dataloader 和 worker，避免把未归属事件算成节省。历史命令日志表为 `observer.diagnostic_events`，当前工作区使用 `observer.log_events`，对照时按[命令日志入口](../../../../backend/api/lib/groupher_server/cms/logs/command_events.ex)识别。

## B1 仅为 Post 点赞和撤赞使用轻量身份

[Mutation 声明](../../../../backend/api/lib/groupher_server_web/schema/helper/mutations.ex)先校验登录，再经 [FrontDesk 中间件](../../../../backend/api/lib/groupher_server_web/middleware/front_desk.ex)解析路径。[默认详情](../../../../backend/api/lib/groupher_server/cms/front_desk/article.ex)还读取发布内容、作者及用户、资源引用、评论参与者、社区和快照标签、类型扩展。用带正文、附件、标签和评论的文章对照简单夹具，区分条件加载和固定开销。

优先验证已有的 `view: :identity`。文章 ID、thread、请求社区和 Binding 的 inner_id 可用于命令与返回定位。保留公开 Gate scope、投影完整性和社区板块启用检查。中间件会从作者计算 `passport_is_owner`，轻量身份缺少作者，须核对实际消费者。只在确认不依赖作者的 Post 两个入口启用，避免改变其他 mutation 的默认行为。

[事务内 Gate](../../../../backend/api/lib/groupher_server/cms/gate/access/query.ex)仍以文章 ID 和请求社区约束事实写入，核对 Binding、文章生命周期与社区可写性。Binding 的 `FOR KEY SHARE` 不能单独证明其他状态竞争安全。分别覆盖作者、非作者、临时登录、匿名、不可见、板块禁用、准入变化、删除和解绑，核对错误语义与回滚。保持请求社区日志归属。

## B2 复用已定位的路径

[CommandResult.build](../../../../backend/api/lib/groupher_server/cms/interactions/command_result.ex)主动读取两类状态。单独缩减 GraphQL 选集无法省去这些读取。下表是根据代码推导的五个候选来源，需与 B0 逐条匹配。

| 读取                                                                                             | 消费者及处理建议                                                                                                       |
| ------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------- |
| [ArticleBinding](../../../../backend/api/lib/groupher_server/cms/articles/bindings/persist.ex)   | 取得局部编号。先确认首次、无变化和重放各自在哪一步保证绑定有效，再复用路径。                                           |
| Community preload                                                                                | 使用已定位的请求社区和 slug，避免按 ID 再加载。                                                                        |
| [公共 snapshot](../../../../backend/api/lib/groupher_server/cms/article_stats.ex)                | 一次查询组合 ArticleStats、ReactionInfo 和聚合的 EmotionInfo。保留缺失投影错误，单独核查有参与者时 ShadowSync 的读取。 |
| [私人固定状态](../../../../backend/api/lib/groupher_server/cms/interactions/projection/query.ex) | 提取本人点赞、收藏和互动版本，检查预览批次和待投递 Outbox 查询能否移除。                                               |
| 私人表情                                                                                         | 只取本人表情，评估能否与固定状态同一查询返回。                                                                         |

参考 `ArticleStats.for_post_comment_result` 使用已定位路径的做法。现有 `Bindings.get` 也会发现提交后解绑。需用解绑和重放测试证明复用不会绕过必要校验，无法证明时保留必要读取。共享 Doc 还需保证返回的是访问社区的编号。

## B3 保留完整合同，精简私人查询

[Projection.article_state](../../../../backend/api/lib/groupher_server/cms/interactions/projection.ex)只消费路径、interactionRevision、viewerHasUpvoted、viewerHasCollected 和 viewerEmotion。评估用一条 Ecto 查询读本人 bitmap、版本和表情，避免构造成员列表、预览版本及 pending 状态。验证无表情、多用户表情和空投影时的返回语义。单独的成员直读仍需要 pending 与预览版本。

先比较公共快照加私人查询的成本。两次读取允许观察到不同版本，分别保留真实 revision。若剩余耗时、响应体和传输成本可接受，保留现有 [ArticleReactionResult](../../../../backend/api/lib/groupher_server_web/schema/cms/spec.ex)，无需改动客户端。

## B4 根据测量决定是否复用写入结果或调整合同

### 命令事实与当前状态

[点赞写入](../../../../backend/api/lib/groupher_server/cms/interactions/reactions/upvote.ex)把[计数更新](../../../../backend/api/lib/groupher_server/cms/interactions/projection/sync.ex)返回的 id、赞数、互动版本和数据库时间交给 Analysis，随后仅返回目标与变更结果。[UpvoteConfirmation](../../../../backend/api/lib/groupher_server/cms/interactions/reactions/upvote_confirmation.ex)持久化目标 ID、类型、操作和 outcome。若能省去实际查询，可用[现有临时结果机制](../../../architecture/cms-command-confirmation.md)通过 `transient_fields` 和 `execution_result/2` 在严格 decode 后补回首次结果，保持 Receipt JSON 不变。

| 路径              | 返回语义                                                                                                |
| ----------------- | ------------------------------------------------------------------------------------------------------- |
| 首次 CHANGED      | 仅在字段属于同一可靠快照时复用投影。若仍需回读完整投影，先证明传递临时字段有收益。                      |
| 新 ID、事实无变化 | 返回 UNCHANGED，读取当前权威状态。不得重复推进版本、写统计事件或投递副作用。                            |
| 同 ID 重放        | 恢复原 outcome，临时字段为空，按当前可见范围读取状态。重放是内部路径，对外仍只有 CHANGED 和 UNCHANGED。 |

例：A 点赞成功但超时，赞数 11、本人已赞、版本 101。B 撤赞后赞数 10、本人未赞、版本 102。此时重放 A，若无其他写入，返回 A 的 commandId 和 CHANGED，同时显示 10、未赞和 102。原命令的 previewRequested 可再次触发客户端核对，服务端不得重复产生待办。不能用首次赞数拼接较晚读取的收藏或表情并标成同一版本。

### 三种返回方案

1. **保留现有合同，优先采用。** 公共 snapshot 已合并查询，删除浏览或评论字段未必减少 SQL。先测 B1～B3 对数据库、响应体及延迟的影响。
2. **返回完整互动投影，按需采用。** 如果公共快照仍有显著成本，保留 commandId、reactionOutcome、previewRequested、路径及完整私人 InteractionState。公共部分返回 upvotesCount、collectsCount、emotionCounts、interactionRevision 和对应互动快照时间。只更新互动字段，不能给浏览、评论延长新鲜期。冷缓存缺少完整统计时明确补读策略并计入点击成本。
3. **每个操作只返回自身字段，暂缓。** 需要分字段版本或等价的局部合并、过期和恢复规则，会扩大数据模型和客户端并发处理范围。只有完整投影成本仍无法满足实测目标时再评估。

[公共缓存](../../../../frontend/core/query/articleStats.ts)已经按浏览、互动、评论分别合并。同一互动版本覆盖赞数、收藏数和表情计数。假设版本 100 的缓存为 10 赞、5 收藏、3 个表情。其他用户先收藏再添加表情，版本推进到 102。自己点赞后仅收到 11 赞和版本 103，直接合并会把旧的 5 收藏和 3 个表情也标为 103，正确值应为 6 和 4。旧响应会被拒绝，等版本冲突还会触发遥测和失效。因此只补收藏字段仍不完整。

若调整合同，同批更新[选集](../../../../frontend/core/query/mutation/article/schema.ts)、[结果类型与归一化](../../../../frontend/core/query/mutation/article/result.ts)、乐观更新与回滚、列表和详情缓存、账号隔离以及回执恢复。[点赞协调](../../../../frontend/core/query/mutation/article/upvote.ts)使用私人版本保存已确认状态。[本地回执](../../../../frontend/core/query/mutation/articleReceipt.ts)把缺失的 viewerEmotion 写成 null，覆盖时收藏有空值保护，表情会被清空。缩减私人选集前必须区分缺失与明确清空。[回执清理](../../../../frontend/core/hooks/useArticleStates/shared.ts)要求公共和私人版本都追平回执版本，另有 TTL。测试乱序响应、等版本冲突、操作失败、刷新恢复、账号切换和冷缓存。

## B5～B6 推广边界

| 批次 | 入口                       | 独立核对                                                                                 |
| ---- | -------------------------- | ---------------------------------------------------------------------------------------- |
| B5   | Blog、Changelog 点赞与撤赞 | 普通 Post 有专用 Gate 查询，其他目标走通用事务准入，分别归因。                           |
| B5   | 收藏与取消收藏             | 本人关系、收藏关联数据、账号隔离和统一互动版本。                                         |
| B5   | 添加与取消表情             | 多行 EmotionInfo、本人表情、公共聚合及 ReactionInfo 版本推进。                           |
| B6   | 共享 Doc                   | 访问社区的 Binding、权限、本地编号及各社区缓存失效。                                     |
| B6   | 评论点赞、撤赞和表情       | 父文章准入、评论状态、回复列表、成员预览。保留 Comments.InteractionResponse 的组装职责。 |

每类分别测首次、无变化、重放和关联读取。只推广已经证明可复用的身份、确认与版本规则。

## B7 整体验收与预算

每批执行对应检查，B7 汇总同条件对照。保留基线、改后数据和未覆盖条件，分别报告前台收益与后台成本。

- **正确性。** 在[现有 GraphQL 用例](../../../../backend/api/test/groupher_server_web/mutation/cms/upvotes/post_upvote_test.exs)和四个首次、重放性能场景上补新 ID 重复操作、交错重放、其他用户并发以及已有收藏和表情。核对命令字段、两类版本、本人状态和独立读回。验证无变化与重放不重复写事实、Analysis、Outbox 或成就，参考[交付测试](../../../../backend/api/test/groupher_server/cms/interactions/post_upvote_delivery_test.exs)和[时钟测试](../../../../backend/api/test/groupher_server/cms/interactions/post_upvote_clock_test.exs)。
- **锁与吞吐。** 同条件交错运行分散文章、同一热门 Post、同一用户交错命令。记录成功率、吞吐、GraphQL p50/p95/p99、连接等待、数据库执行、取锁等待、持锁至提交及响应组装。保留计数行加锁前准备 Analysis 上下文的顺序。事务内含两次超时设置、回执、日志和可靠交付意图。把提交后读取搬到持锁期间可能降低热点吞吐。
- **完整点击。** 分别量化 Mutation 确认和页面稳定所需时间。统计缓存失效补读、[成员预览直读](../../../../frontend/core/query/memberPreview.ts)及 pending 重试。预览首次申请有 250 ms 合批窗口，预览版本与互动版本独立。记录后台实际执行次数、失败重试、乱序、积压和停写追平，核对头像、Ticket 及成就。有效点赞随后被撤销时仍按点赞时作者记一次成就，头像与 Ticket 以当前事实为准。
- **预算。** 先用 report + delta 检查相同身份、夹具、选集和返回规模下的差异。新增场景登记到 Registry。多轮结果可比且正确性通过后再确定严格预算。若 SQL 减少但延迟、锁等待、补读或后台积压恶化，定位具体阶段再决定是否保留改动。
