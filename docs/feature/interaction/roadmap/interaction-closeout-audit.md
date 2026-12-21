# Interaction 收尾审计

> 状态：planned

审计基准 `f0705c184`，正式复测实现 `f5a8326b6`。范围来自 [A0.2 入口清单](async-reaction-stats-a0/02-entry-inventory.md)、[冻结合同](async-reaction-stats-a0/03-contracts.md)、[预算](async-reaction-stats-a0/budget.md) 和 [现有验收](interaction-a8-evidence/README.md)。第一步只读检查发现以下情况，后续修复和验收在本页继续补证据。

## 入口及责任

| 范围                                        | 当前实际路径                                                                                                                                                                                  | 审计结论                                                                                                                                                               |
| ------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Post / Blog / Changelog / Doc、Comment 点赞 | CMS.Interactions → Reactions.Upvote → Gate → Fact → Events → Receipt                                                                                                                          | 正式可靠事件路径；Post 独立集合准入，其他类型及 Comment 走规范目标。                                                                                                   |
| 表情                                        | Reactions.Emotion 同事务有效 Fact、Event；保留允许的具体表情和父目标范围                                                                                                                      | 已迁移，私人与公开版本独立。                                                                                                                                           |
| 收藏和收藏夹                                | Accounts.CollectFolders.Commands.Add/Remove → CMS.authorize_interaction_in_transaction → CollectChange 或原同账号 membership                                                                  | 已迁移；发现身份脱离时未清理收藏夹实际绑定条目。                                                                                                                       |
| 举报                                        | Projection.Sync 仅 add_report/remove_report，旧 ReactionInfo 仅私有计数用途                                                                                                                   | 独立审核合同，保留历史模型；旧 EmotionInfo 声明仍在 Matcher 中，运行公开计数无使用。                                                                                   |
| Maintenance / Seed / Admin / Job            | Maintenance.rebuild_counts、CMS.Seeds、InteractionRecovery、InteractionRetention、InteractionDispatcher、InteractionConsumer                                                                  | 以规范 Fact 和持久队列为依据；已执行百万热点、公平领取、失败拆批和定向重投。                                                                                           |
| 永久文章删除及解绑                          | Articles.Commands.PermanentlyDeleteTrashed → Trash.permanently_delete_loaded → terminate + register_permanent_deletion → PermanentArticle → 物理删除；BindingPersist → Analysis/Ticket 重归属 | 正式命令冻结外部删除键并可靠登记；另有零调用方的 Trash.permanently_delete 旧内部入口，未按同合同清理。                                                                 |
| 账号身份                                    | Analysis.Participation.Persist.detach_account → Interactions.Maintenance.detach_identity，保存匿名参与键、删除 Fact、安排修复                                                                 | **正确性缺口**。没有持久写入栅栏，旧 actor 可再次通过 Gate；现有成员预览可能仍展示旧缓存。账户物理 DELETE/TRUNCATE 被 ALWAYS guard 拒绝，完整注销产品 owner 仍不存在。 |
| Stats / Preview / 普通读                    | AsyncStats、AsyncRead、AsyncPreview、Projection.Query、ArticleStats、ArticleLite、AuthorRelationState                                                                                         | 规范计数及个人 Fact/独立版本；缺失发布凭证修复；列表按规范 Stats，成员 Preview 有异步窗口。                                                                            |
| Analysis                                    | Consumers.Analysis、InteractionAggregation、InteractionHistory，迟到/检查点重建                                                                                                               | 动作账本精确入账，历史归属保留；注销需防止新可识别参与。                                                                                                               |
| Ticket、Search、Cache、通知、成就           | Consumers.Effects、Consumers.Publications、Ticket 自身反馈队列、Search DocumentKey/DeletionDelivery、Messaging                                                                                | 可靠确认互相独立；假远端乱序及重试有证据，实际远端仍缺测。                                                                                                             |
| GraphQL / 前端 / SSR                        | schema、Resolvers.CMS.Interactions、Core viewer / articleReceipt / useArticleStates、Community cache-headers                                                                                  | 账号作用域、公开缓存和私人确认独立；单元及原生 SQL 通过，真实浏览器尚未走通。                                                                                          |

完整 F01～F24 初始证据见 [A8 矩阵](interaction-a8-evidence/README.md#正式故障矩阵进展)。F06、F17、F22 的完整注销 owner、F07/F08/F23 真浏览器、F11/F24 真实外部服务及 F20 真网络故障未完成。优先修复身份重新写入和清理等实际正确性问题；一小时恢复、总体发布时效和分组长尾分别保留。完整账号物理删除还需要决定现有评论作者、回复、社区所有权、历史授权及审计等现行保护合同；现有物理删除 guard 不作为绕行手段。

## 收尾验收

后续步骤保留聚焦回归、隔离浏览器诊断和 300 秒共同负载证据。原 A8 总体以及各子组结果分开判定，A0 历史旧版基线仅在共同字段、操作、身份及资源确实相同的情况下用于比较。

## 正确性补齐

- 新账号字段 `interaction_detached_at` 在脱离事务中持久化，由 Gate 在互动、评论创建之前共享锁定账号。新的来源对受益人身份也在写入事务中核对。已退役身份不会通过旧 actor、晚到请求或他人对其旧文章的互动重新登记。发布尚未追平时成员读取过滤已脱离账号。
- Accounts 公开互动身份退役入口复用 Analysis 匿名历史与 CMS 关系清理，并在同事务处理收藏夹、净收藏奖励、已投递的互动通知和邮箱计数。已有受益人锁竞争返回可重试错误，避免与消费反向等待。无新用户动作事件，保留匿名动作历史。
- 移除没有调用方、也未遵循现行可靠删除键和永久清理合同的旧 Trash 入口。现行永久删除命令保持。
- 先后聚焦回归 43/43、72/72、179/179 通过。最后一组净收藏奖励和混合通知身份的修复与正式持续验收使用之后的候选版本，结果另记。

## F01～F24 最终核对矩阵

基准正式实测、故障注入及源材料见 [A8 证据](interaction-a8-evidence/README.md)。以下只把实际覆盖的部分标记为通过。测试路径相对 `backend/api/test/groupher_server`，前端对应 Core 单元及 Community 缓存合同。

| 编号 | 正式入口 / 测试                                                                    | 期望及当前证据                                               | 缺口及判定                                                            |
| ---- | ---------------------------------------------------------------------------------- | ------------------------------------------------------------ | --------------------------------------------------------------------- |
| F01  | AsyncStats / cms/interactions/admission_concurrency_test.exs                       | 发布锁内前台仍提交，完整 Fact/计数核对                       | 本地并发通过                                                          |
| F02  | InteractionProgress / async_publication_test.exs、recovery_safety_test.exs         | 过期 Preview 领取、精确代次与 Stats 事务锁                   | 本地接管通过，Stats 无跨事务租约                                      |
| F03  | AsyncStats / async_publication_test.exs                                            | 100 目标中 1 项失败，另 99 项发布，坏项可恢复                | 本地定向通过                                                          |
| F04  | Analysis / async_analysis_test.exs、async_effects_test.exs                         | 先赞后撤纳入两动作，净 Fact/Stats/Preview 正确               | 本地通过                                                              |
| F05  | Trash.permanently_delete_loaded / articles/trash_test.exs、async_analysis_test.exs | 永久目标、来源和投影不复活，冻结远端删除键                   | 本地正确性通过，真实远端删除待测                                      |
| F06  | Accounts.retire_interaction_identity / recovery_safety_test.exs                    | 停新关系、清收藏/通知、匿名历史，拒绝旧 actor 和迟到作者引用 | 互动身份 owner 本地通过；账号全域凭证与作者内容永久注销产品合同未闭合 |
| F07  | Core Receipt、viewer / viewer.test.ts、mutation 单元                               | 公私独立代次、快速加撤和迟到回执                             | 单元通过，真实设备验收受 Portless 阻塞                                |
| F08  | Core accountScope / viewer.test.ts                                                 | 私人查询和 Receipt 不跨账号                                  | 单元通过，真实切号受 Portless 阻塞                                    |
| F09  | Analysis、Effects 自动消费 / analysis-downtime-hour-f5a8326b6.json                 | 原一小时真实暂停，恢复 11.079s，历史 complete/2，零遗漏      | 原 30s 通过；后续仅改变身份准入及脱离等分支，恢复样本保持原 SHA       |
| F10  | Analysis checkpoints / async_analysis_test.exs                                     | 迟到动作未补齐时 partial，修正后 complete                    | 本地通过                                                              |
| F11  | Search Publications、HTTP 缓存 / async_effects_test.exs、cache-headers.test.ts     | 无可比代次共享缓存 no-store，旧远端写触发对账                | 本地 fake 通过，真实 CDN/索引未测                                     |
| F12  | AsyncStats / admission_concurrency_test.exs                                        | 持锁在线重建、加撤后核对                                     | 双连接通过                                                            |
| F13  | Stats 就绪进度 / A8 百万热点定向证据                                               | 普通目标领取 9.788ms、发布 79.742ms                          | 原百万定向通过                                                        |
| F14  | InteractionDispatcher / dispatcher-downtime-hour-f5a8326b6.json                    | 原一小时实际暂停，12,754 源全部恢复 21.304s                  | 原 30s 通过；同 F09 保留原 SHA                                        |
| F15  | InteractionRetention / admission_concurrency_test.exs、recovery_safety_test.exs    | 清理和精确重投并行，源及覆盖凭证保持                         | 双连接通过                                                            |
| F16  | Analysis checkpoints / admission_concurrency_test.exs                              | 持锁计算与迟到事件、今天写入交错，检查点纠正                 | 双连接通过                                                            |
| F17  | Maintenance、Accounts / recovery_safety_test.exs、async_analysis_test.exs          | 已撤关系、旧待办、立即去身份、净收藏及预览收敛               | 本地互动脱离通过；完整账号注销未闭合                                  |
| F18  | InteractionProgress / recovery_safety_test.exs、member_previews_test.exs           | 领取后新增请求不被旧代次结清，最后一次自动恢复               | 本地通过                                                              |
| F19  | BindingPersist、Analysis / async_analysis_test.exs                                 | 合并前后动作不重复、冻结归属以及当前授权                     | 本地通过                                                              |
| F20  | Receipt 与过载准入 / async_post_command_test.exs、Core mutation 单元               | 已确认重放先于写保护、新写拒绝并可恢复                       | 本地通过，真实网络故障同窗未测                                        |
| F21  | AsyncStats / async_publication_test.exs                                            | 版本 120 缺行拒绝伪零，至少 121 修复                         | 本地通过，真实浏览器回填未测                                          |
| F22  | Analysis、Accounts / admission_concurrency_test.exs                                | 两种双连接身份和入账顺序不复活，收件人竞争返回可重试错误     | 本地互动身份锁序通过，账号全域注销未闭合                              |
| F23  | Core viewer 状态 / viewer.test.ts                                                  | 落后私人版本不重复加一，完整组合及切号防旧响应               | 单元通过，真实同期多设备未测                                          |
| F24  | Stats/Preview、Ticket、Search / async_effects_test.exs                             | 等人数成员替换、真实来源重计、假远端乱序修复                 | 本地通过，真实提供方未测                                              |

### 测试交付入口

首次在第二个空隔离库运行完整默认测试时，A0 历史原型即使声明 `:performance` 也会被 ExUnit 载入并编译，导致两个冻结的 `InteractionA0.Diagnostics.Schema` 定义冲突。当前默认测试加载器和模块风格检查仅排除 39 个 A0 历史实验测试的目录；正式 A8、原生 SQL、普通测试与 CI 其他检查继续纳入。A0 原始实验实现、测试、报告与哈希未改变，复现使用对应冻结版本。正式活动代码的 27 处既有别名风格问题按现行规则整理，未修改业务行为。
