# D2 逐条SQL与同步工作审计

> 状态：已完成本轮诊断，最终三轮结论见 [comparison](comparison.md)

约34条的原始成本凭证属于G4，含可靠事件INSERT及published_stats读取。G1首次有效点赞实测32条；它不是32条业务查询。以下语句按真实执行顺序列出，完整规范化SQL和源码栈见[evidence/sql-ledger.json](evidence/sql-ledger.json)。

| 路径 | 全部语句 | 业务语句 | BEGIN/COMMIT及超时配置 | 客户端夹具 |
| --- | ---: | ---: | ---: | ---: |
| G1-original | 32 | 27 | 4 | 1 |
| G0-sql | 19 | 14 | 4 | 1 |
| G1-fact-fused | 15 | 10 | 4 | 1 |

这些数字限定于本次Bearer身份、完整选集和夹具。浏览器Session、非空资料刷新、首建/无变化/重放等分支会改变数量；后续同用户通常不再执行首次活动更新。一次Ecto语句不是一次有效变化，ON CONFLICT零行仍计语句。事务外表示不在Receipt显式事务内，PostgreSQL每条语句仍有隐式事务。

## 单变量语句差异

| 路径 | 首次有效点赞语句数 | 唯一增量 |
| --- | ---: | --- |
| 原G1 | 32 | 默认详情 + 旧结果组装 |
| identity | 19 | 只切换已有identity视图，减少13条不必要的详情/关联读取 |
| stats | 17 | 公共Binding/Community/Stats融合，减少2条 |
| combined / C | 16 | 私人command_state去掉无关预览读取，减少1条 |
| fact_fused / D | 15 | 当前Fact exists并入私人快照，减少1条；逻辑存在检查仍执行 |

不能把全部减少都归功一条SQL，更不能直接按数量换算吞吐。C/D没有可靠事件和完整消费者；G0-sql已经具有上述前序优化，B→D不是对已优化生产版本的新收益。

## G1-original：真实首写顺序

| 序号 | 阶段 | 调用位置 | SQL/表 | 次数 | 控制事务内 | query µs | 类别 | 用途与建议 |
| --- | --- | --- | --- | ---: | --- | ---: | --- | --- |
| 1 | 客户端夹具 | GroupherServer.Test.ConnSimulator.gen_jwt_token/1 lib/support/conn_simulator.ex:84 | SELECT users | 1 | False | 1158 | 实验开销 | simu_conn签发测试JWT前再次读取用户；真实服务端不需要这条签发查询 |
| 2 | 身份/资料 | GroupherServer.Accounts.FrontDesk.Query.fetch_user_by_id/1 lib/groupher_server/accounts/front_desk/query.ex:146 | SELECT users | 1 | False | 448 | 按来源区分 | Context fresh_user必须保留；默认详情的作者资料读取不属本写入口所需 |
| 3 | 身份活动 | GroupherServerWeb.Context.load_user/1 lib/groupher_server_web/context.ex:361 | UPDATE users | 1 | False | 3971 | 可延后待验证，现保留 | 首个新账号请求的活动元数据更新；后续请求可能不执行 |
| 4 | 社区定位 | GroupherServer.CMS.FrontDesk.Community.read/3 lib/groupher_server/cms/front_desk/community.ex:45 | SELECT communities | 1 | False | 14853 | 首次保留，重复可合并 | SQL版把提交后的Binding/Community/Stats融合，不能盲目复用过期授权 |
| 5 | 默认详情关联 | GroupherServer.CMS.FrontDesk.Community.read/3 lib/groupher_server/cms/front_desk/community.ex:45 | SELECT community_lifecycles | 1 | False | 380 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 6 | 默认详情关联 | GroupherServer.CMS.FrontDesk.Community.read/3 lib/groupher_server/cms/front_desk/community.ex:45 | SELECT community_dashboards | 1 | False | 1099 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 7 | 资源定位 | GroupherServer.CMS.FrontDesk.Article.read_detail/2 lib/groupher_server/cms/front_desk/article.ex:492 | SELECT articles | 1 | False | 11540 | 必须保留身份，详情可消除 | identity携带ID/thread/请求社区/innerId；不是跳过Gate |
| 8 | 默认详情关联 | GroupherServer.CMS.Articles.Public.current/1 lib/groupher_server/cms/articles/public.ex:78 | SELECT article_publics | 1 | False | 7092 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 9 | 默认详情关联 | GroupherServer.CMS.FrontDesk.Article.public_article/3 lib/groupher_server/cms/front_desk/article.ex:533 | SELECT authors | 1 | False | 495 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 10 | 身份/资料 | GroupherServer.CMS.FrontDesk.Article.public_article/3 lib/groupher_server/cms/front_desk/article.ex:533 | SELECT users | 1 | False | 496 | 按来源区分 | Context fresh_user必须保留；默认详情的作者资料读取不属本写入口所需 |
| 11 | 默认详情关联 | GroupherServer.CMS.Assets.content_refs/2 lib/groupher_server/cms/assets.ex:110 | SELECT article_asset_refs | 1 | False | 1255 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 12 | 公开或私人快照 | GroupherServer.CMS.ArticleStats.comment_participants/2 lib/groupher_server/cms/article_stats.ex:191 | SELECT article_stats | 1 | False | 506 | 按合同保留/可合并 | 旧默认详情有预读，提交后仍需结果；完整选集与最小选集分开 |
| 13 | 默认详情关联 | GroupherServer.CMS.Articles.Bindings.Tags.list/1 lib/groupher_server/cms/articles/bindings/tags.ex:24 | SELECT community_tags | 1 | False | 560 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 14 | 默认详情关联 | GroupherServer.CMS.FrontDesk.Article.public_article/3 lib/groupher_server/cms/front_desk/article.ex:540 | SELECT community_tags | 1 | False | 364 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 15 | 默认详情关联 | GroupherServer.CMS.FrontDesk.Article.extension/2 lib/groupher_server/cms/front_desk/article.ex:607 | SELECT article_snapshot_posts | 1 | False | 257 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 16 | 默认详情关联 | GroupherServer.CMS.FrontDesk.Article.lifecycle/1 lib/groupher_server/cms/front_desk/article.ex:623 | SELECT article_lifecycles | 1 | False | 230 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 17 | 默认详情关联 | GroupherServer.CMS.FrontDesk.Article.pinned?/1 lib/groupher_server/cms/front_desk/article.ex:630 | SELECT pinned_articles | 1 | False | 346 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 18 | 默认详情关联 | GroupherServer.CMS.FrontDesk.Article.post_state/1 lib/groupher_server/cms/front_desk/article.ex:614 | SELECT post_states | 1 | False | 281 | 可消除或合并 | identity仍保留资源可见性/完整性判断，省去详情字段及额外关联加载 |
| 19 | 事务控制 | GroupherServer.CMS.Command.Receipt.Runner.execute_receipt_transaction/1 lib/groupher_server/cms/command/receipt/runner.ex:367 | BEGIN 控制/配置 | 1 | True | 144 | 必须保留 | 协议控制语句；不等同业务查询 |
| 20 | 事务配置 | GroupherServer.CMS.Command.Receipt.Runner.-execute_command/8-fun-0-/9 lib/groupher_server/cms/command/receipt/runner.ex:120 | SELECT 控制/配置 | 1 | True | 108 | 必须保留 | 现行锁/语句超时；不以删除保护换SQL数量 |
| 21 | Receipt | GroupherServer.CMS.Command.Receipt.Store.insert_claim/2 lib/groupher_server/cms/command/receipt/store.ex:129 | INSERT command_receipts | 1 | True | 607 | 必须保留 | 认领/去重/确认/恢复；零行INSERT仍是实际执行的语句 |
| 22 | 事务配置 | GroupherServer.CMS.Command.Receipt.Runner.-execute_command/8-fun-0-/9 lib/groupher_server/cms/command/receipt/runner.ex:145 | SELECT 控制/配置 | 1 | True | 135 | 必须保留 | 现行锁/语句超时；不以删除保护换SQL数量 |
| 23 | Gate与Fact | GroupherServer.CMS.Interactions.Persist.insert_fact_rows/4 lib/groupher_server/cms/interactions/persist.ex:120 | INSERT article_upvotes | 1 | True | 3952 | 必须保留 | 条件变更与唯一键；包括绑定KEY SHARE、外键及Fact冲突 |
| 24 | Receipt | GroupherServer.CMS.Command.Receipt.Runner.finalize_confirmation/3 lib/groupher_server/cms/command/receipt/runner.ex:234 | UPDATE command_receipts | 1 | True | 522 | 必须保留 | 认领/去重/确认/恢复；零行INSERT仍是实际执行的语句 |
| 25 | 命令日志 | GroupherServer.Observer.Logs.Persist.insert_event/1 lib/groupher_server/observer/logs/persist.ex:52 | INSERT log_events | 1 | True | 3743 | 保留，移出事务待验证 | 当前在Receipt事务内；不能直接删除或丢失可靠审计 |
| 26 | 事务控制 | GroupherServer.CMS.Command.Receipt.Runner.execute_receipt_transaction/1 lib/groupher_server/cms/command/receipt/runner.ex:367 | COMMIT 控制/配置 | 1 | True | 203 | 必须保留 | 协议控制语句；不等同业务查询 |
| 27 | 结果定位/快照 | GroupherServer.CMS.Articles.Bindings.Persist.binding/2 lib/groupher_server/cms/articles/bindings/persist.ex:128 | SELECT article_bindings | 1 | False | 193 | 可合并 | G0-sql融合查询也以该表作为source；以完整SQL而非source名判断读取范围 |
| 28 | 社区定位 | GroupherServer.CMS.Articles.Bindings.Persist.binding/2 lib/groupher_server/cms/articles/bindings/persist.ex:130 | SELECT communities | 1 | False | 335 | 首次保留，重复可合并 | SQL版把提交后的Binding/Community/Stats融合，不能盲目复用过期授权 |
| 29 | 公开或私人快照 | GroupherServer.CMS.ArticleStats.load_snapshots/2 lib/groupher_server/cms/article_stats.ex:340 | SELECT article_stats | 1 | False | 2097 | 按合同保留/可合并 | 旧默认详情有预读，提交后仍需结果；完整选集与最小选集分开 |
| 30 | 旧私人完整投影 | GroupherServer.CMS.Interactions.Projection.Query.fixed_stats_by_target/3 lib/groupher_server/cms/interactions/projection/query.ex:368 | SELECT post_reaction_infos | 1 | False | 4554 | 可合并和按字段精简 | 包含预览/待办等未选中字段，SQL版command_state保留必要私有字段 |
| 31 | 旧私人完整投影 | GroupherServer.CMS.Interactions.Projection.Query.emotion_stats_by_target/4 lib/groupher_server/cms/interactions/projection/query.ex:431 | SELECT post_emotion_infos | 1 | False | 673 | 可合并和按字段精简 | 包含预览/待办等未选中字段，SQL版command_state保留必要私有字段 |
| 32 | 私人Fact读回 | InteractionA0.Boundary.present_result/5 /Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher/scripts/experiments/interaction-a0/boundary.exs:111 | SELECT article_upvotes | 1 | False | 541 | 可合并 | 不能用命令时outcome代替当前状态；D已合入私人快照 |
## G0-sql：真实首写顺序

| 序号 | 阶段 | 调用位置 | SQL/表 | 次数 | 控制事务内 | query µs | 类别 | 用途与建议 |
| --- | --- | --- | --- | ---: | --- | ---: | --- | --- |
| 1 | 客户端夹具 | GroupherServer.Test.ConnSimulator.gen_jwt_token/1 lib/support/conn_simulator.ex:84 | SELECT users | 1 | False | 957 | 实验开销 | simu_conn签发测试JWT前再次读取用户；真实服务端不需要这条签发查询 |
| 2 | 身份/资料 | GroupherServer.Accounts.FrontDesk.Query.fetch_user_by_id/1 lib/groupher_server/accounts/front_desk/query.ex:146 | SELECT users | 1 | False | 450 | 按来源区分 | Context fresh_user必须保留；默认详情的作者资料读取不属本写入口所需 |
| 3 | 身份活动 | GroupherServerWeb.Context.load_user/1 lib/groupher_server_web/context.ex:361 | UPDATE users | 1 | False | 3756 | 可延后待验证，现保留 | 首个新账号请求的活动元数据更新；后续请求可能不执行 |
| 4 | 社区定位 | GroupherServer.CMS.FrontDesk.Community.read/3 lib/groupher_server/cms/front_desk/community.ex:45 | SELECT communities | 1 | False | 3696 | 首次保留，重复可合并 | SQL版把提交后的Binding/Community/Stats融合，不能盲目复用过期授权 |
| 5 | 资源定位 | GroupherServer.CMS.FrontDesk.Article.read_identity/2 lib/groupher_server/cms/front_desk/article.ex:470 | SELECT articles | 1 | False | 44640 | 必须保留身份，详情可消除 | identity携带ID/thread/请求社区/innerId；不是跳过Gate |
| 6 | 事务控制 | GroupherServer.CMS.Command.Receipt.Runner.execute_receipt_transaction/1 lib/groupher_server/cms/command/receipt/runner.ex:367 | BEGIN 控制/配置 | 1 | True | 190 | 必须保留 | 协议控制语句；不等同业务查询 |
| 7 | 事务配置 | GroupherServer.CMS.Command.Receipt.Runner.-execute_command/8-fun-0-/9 lib/groupher_server/cms/command/receipt/runner.ex:120 | SELECT 控制/配置 | 1 | True | 149 | 必须保留 | 现行锁/语句超时；不以删除保护换SQL数量 |
| 8 | Receipt | GroupherServer.CMS.Command.Receipt.Store.insert_claim/2 lib/groupher_server/cms/command/receipt/store.ex:129 | INSERT command_receipts | 1 | True | 388 | 必须保留 | 认领/去重/确认/恢复；零行INSERT仍是实际执行的语句 |
| 9 | 事务配置 | GroupherServer.CMS.Command.Receipt.Runner.-execute_command/8-fun-0-/9 lib/groupher_server/cms/command/receipt/runner.ex:145 | SELECT 控制/配置 | 1 | True | 80 | 必须保留 | 现行锁/语句超时；不以删除保护换SQL数量 |
| 10 | Gate与Fact | GroupherServer.CMS.Interactions.Persist.insert_fact_rows/4 lib/groupher_server/cms/interactions/persist.ex:120 | INSERT article_upvotes | 1 | True | 1210 | 必须保留 | 条件变更与唯一键；包括绑定KEY SHARE、外键及Fact冲突 |
| 11 | 结果定位/快照 | GroupherServer.Analysis.MetricEvent.Persist.prepare_post_action/4 lib/groupher_server/analysis/metric_event/persist.ex:88 | SELECT article_bindings | 1 | True | 727 | 可合并 | G0-sql融合查询也以该表作为source；以完整SQL而非source名判断读取范围 |
| 12 | 同步公开投影 | GroupherServer.CMS.Interactions.Projection.Sync.add_post_upvote/2 lib/groupher_server/cms/interactions/projection/sync.ex:268 | INSERT post_reaction_infos | 1 | True | 373 | G1有意移除 | 原G0-sql真实业务仍执行；不是前序优化遗漏 |
| 13 | 真实业务副作用 | GroupherServer.Analysis.MetricEvent.Persist.insert_event/1 lib/groupher_server/analysis/metric_event/persist.ex:167 | INSERT analysis_metric_events | 1 | True | 546 | G1有意移除 | 不将缺少可靠事件/全部消费者的G1称为可发布业务 |
| 14 | 真实业务副作用 | GroupherServer.CMS.Outbox.send/1 lib/groupher_server/cms/outbox.ex:109 | INSERT outbox_events | 1 | True | 475 | G1有意移除 | 不将缺少可靠事件/全部消费者的G1称为可发布业务 |
| 15 | Receipt | GroupherServer.CMS.Command.Receipt.Runner.finalize_confirmation/3 lib/groupher_server/cms/command/receipt/runner.ex:234 | UPDATE command_receipts | 1 | True | 326 | 必须保留 | 认领/去重/确认/恢复；零行INSERT仍是实际执行的语句 |
| 16 | 命令日志 | GroupherServer.Observer.Logs.Persist.insert_event/1 lib/groupher_server/observer/logs/persist.ex:52 | INSERT log_events | 1 | True | 1836 | 保留，移出事务待验证 | 当前在Receipt事务内；不能直接删除或丢失可靠审计 |
| 17 | 事务控制 | GroupherServer.CMS.Command.Receipt.Runner.execute_receipt_transaction/1 lib/groupher_server/cms/command/receipt/runner.ex:367 | COMMIT 控制/配置 | 1 | True | 477 | 必须保留 | 协议控制语句；不等同业务查询 |
| 18 | 结果定位/快照 | GroupherServer.CMS.ArticleStats.for_article/2 lib/groupher_server/cms/article_stats.ex:57 | SELECT article_bindings | 1 | False | 1298 | 可合并 | G0-sql融合查询也以该表作为source；以完整SQL而非source名判断读取范围 |
| 19 | 公开或私人快照 | GroupherServer.CMS.Interactions.Projection.Query.article_command_state/2 lib/groupher_server/cms/interactions/projection/query.ex:75 | SELECT article_stats | 1 | False | 399 | 按合同保留/可合并 | 旧默认详情有预读，提交后仍需结果；完整选集与最小选集分开 |
## G1-fact-fused：真实首写顺序

| 序号 | 阶段 | 调用位置 | SQL/表 | 次数 | 控制事务内 | query µs | 类别 | 用途与建议 |
| --- | --- | --- | --- | ---: | --- | ---: | --- | --- |
| 1 | 客户端夹具 | GroupherServer.Test.ConnSimulator.gen_jwt_token/1 lib/support/conn_simulator.ex:84 | SELECT users | 1 | False | 11116 | 实验开销 | simu_conn签发测试JWT前再次读取用户；真实服务端不需要这条签发查询 |
| 2 | 身份/资料 | GroupherServer.Accounts.FrontDesk.Query.fetch_user_by_id/1 lib/groupher_server/accounts/front_desk/query.ex:146 | SELECT users | 1 | False | 480 | 按来源区分 | Context fresh_user必须保留；默认详情的作者资料读取不属本写入口所需 |
| 3 | 身份活动 | GroupherServerWeb.Context.load_user/1 lib/groupher_server_web/context.ex:361 | UPDATE users | 1 | False | 4298 | 可延后待验证，现保留 | 首个新账号请求的活动元数据更新；后续请求可能不执行 |
| 4 | 社区定位 | GroupherServer.CMS.FrontDesk.Community.read/3 lib/groupher_server/cms/front_desk/community.ex:45 | SELECT communities | 1 | False | 2860 | 首次保留，重复可合并 | SQL版把提交后的Binding/Community/Stats融合，不能盲目复用过期授权 |
| 5 | 资源定位 | GroupherServer.CMS.FrontDesk.Article.read_identity/2 lib/groupher_server/cms/front_desk/article.ex:470 | SELECT articles | 1 | False | 28037 | 必须保留身份，详情可消除 | identity携带ID/thread/请求社区/innerId；不是跳过Gate |
| 6 | 事务控制 | GroupherServer.CMS.Command.Receipt.Runner.execute_receipt_transaction/1 lib/groupher_server/cms/command/receipt/runner.ex:367 | BEGIN 控制/配置 | 1 | True | 184 | 必须保留 | 协议控制语句；不等同业务查询 |
| 7 | 事务配置 | GroupherServer.CMS.Command.Receipt.Runner.-execute_command/8-fun-0-/9 lib/groupher_server/cms/command/receipt/runner.ex:120 | SELECT 控制/配置 | 1 | True | 151 | 必须保留 | 现行锁/语句超时；不以删除保护换SQL数量 |
| 8 | Receipt | GroupherServer.CMS.Command.Receipt.Store.insert_claim/2 lib/groupher_server/cms/command/receipt/store.ex:129 | INSERT command_receipts | 1 | True | 509 | 必须保留 | 认领/去重/确认/恢复；零行INSERT仍是实际执行的语句 |
| 9 | 事务配置 | GroupherServer.CMS.Command.Receipt.Runner.-execute_command/8-fun-0-/9 lib/groupher_server/cms/command/receipt/runner.ex:145 | SELECT 控制/配置 | 1 | True | 130 | 必须保留 | 现行锁/语句超时；不以删除保护换SQL数量 |
| 10 | Gate与Fact | GroupherServer.CMS.Interactions.Persist.insert_fact_rows/4 lib/groupher_server/cms/interactions/persist.ex:120 | INSERT article_upvotes | 1 | True | 1299 | 必须保留 | 条件变更与唯一键；包括绑定KEY SHARE、外键及Fact冲突 |
| 11 | Receipt | GroupherServer.CMS.Command.Receipt.Runner.finalize_confirmation/3 lib/groupher_server/cms/command/receipt/runner.ex:234 | UPDATE command_receipts | 1 | True | 326 | 必须保留 | 认领/去重/确认/恢复；零行INSERT仍是实际执行的语句 |
| 12 | 命令日志 | GroupherServer.Observer.Logs.Persist.insert_event/1 lib/groupher_server/observer/logs/persist.ex:52 | INSERT log_events | 1 | True | 3015 | 保留，移出事务待验证 | 当前在Receipt事务内；不能直接删除或丢失可靠审计 |
| 13 | 事务控制 | GroupherServer.CMS.Command.Receipt.Runner.execute_receipt_transaction/1 lib/groupher_server/cms/command/receipt/runner.ex:367 | COMMIT 控制/配置 | 1 | True | 213 | 必须保留 | 协议控制语句；不等同业务查询 |
| 14 | 结果定位/快照 | InteractionA0.Diagnostics.ArticleStats.for_article/2 /Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher/scripts/experiments/interaction-a0/diagnostics/article-stats-sql.exs:57 | SELECT article_bindings | 1 | False | 1459 | 可合并 | G0-sql融合查询也以该表作为source；以完整SQL而非source名判断读取范围 |
| 15 | 公开或私人快照 | InteractionA0.Diagnostics.ProjectionQuery.article_fact_state/2 /Users/xieyiming/.codex/worktrees/interaction-async-a0/groupher/scripts/experiments/interaction-a0/diagnostics/projection-sql.exs:65 | SELECT article_stats | 1 | False | 488 | 按合同保留/可合并 | 旧默认详情有预读，提交后仍需结果；完整选集与最小选集分开 |

## 时间及取证边界

query µs为该次Ecto query_time，含驱动/传输/等待等，不是纯数据库CPU或精确锁等待。逐条首写样本用于归因；不能拿其单次耗时排名，也不能把SQL时间或阶段p95直接相加。早期采集器把缺失queue/decode/idle映成0，本账本不把这些零解释成实测零；新采集器保留null。

所有后续优化判断需同时查看[事务与锁](D2-transaction-and-locks.md)、[请求时间线](D2-request-timeline.md)和[新增配对](comparison.md)。完整SQL指纹、调用栈与计划保留在原始详细样本，不保存查询参数或凭据。

本轮最终配对、预算与正确性核验见[最终诊断](comparison.md)。
