# MG0 独立验收样例与事务入口矩阵

> MG0 身份已交叉审查。纯模型对照已运行，实际正文事务和交接仍待验。回到[实施计划](mentions.md)和[内容引用合同](../feature/article/roadmap/mentions.md)查看阶段边界。

当前基线 84885dbb81687f3a8dfd51b5c28bee39d9b6cc1a。#672 已合入 856d01f19，[FrontDesk 样例](../../backend/api/test/groupher_server/cms/front_desk_project_test.exs)覆盖位置、绑定、错误整单返回与解码预算。#670 已合入 eb7ccd521，按 [MSG0 盘点](../feature/messaging/roadmap/msg0-msg1-1.md)、[Attribution](../../backend/api/lib/groupher_server/messaging/attribution.ex)和[归因对照](../../backend/api/test/groupher_server/messaging/attribution_test.exs)核对角色、渠道和未知身份。事务入口最初按 d311019a4 盘点，#674 合入后复核评论路径。F2 接入前逐项复核其余写入和清理入口。

[MG0 独立测试](../../backend/api/test/groupher_server/cms/mentions_mg0_test.exs)使用固定期望，覆盖有序候选、评论三依据、未知角色、移位与重加、共享范围及拒绝样例。2026-12-26 在当前基线及本页对应测试改动上，使用独立恢复副本，PostgreSQL 14.23、911 条迁移，ExUnit seed 4。MG0 七项与 FrontDesk、Attribution 和 Post 通知联跑共 37 项通过，0 失败，3.9 秒。

```sh
cd backend/api
MIX_ENV=test mix test test/groupher_server/cms/mentions_mg0_test.exs test/groupher_server/cms/front_desk_project_test.exs test/groupher_server/messaging/attribution_test.exs test/groupher_server/cms/events/notify/post_test.exs --seed 4
```

本次 F0 发布与读取样本分别为 156、13 次 SQL，F1 的 650 字节输入投影耗时 70 微秒。单次样本仅供后续同夹具对照。MG0 授权输入为固定夹具，真实版本选取、跨事务唯一性与交接另验。

## 独立对照

用固定输入和下表预期逐步比较，不调用生产裁决生成期望值。每例从独立初态开始，除非明确继承上一操作。Alice 为作者，Bob 为获准收件人，David 无权。X、Y 是不同 Binding。默认站内和邮件从发生到核验均连续启用。记录选版、边和位置、原触发范围、发生、依据、待查、展示、阅读及各渠道资格。每步重放一次，比较增量。

### 有序候选与授权

按 #672 的 p1 输入取一次 written_references。下表位置均为块 p1 的路径 [0, i]。原样保留八项，代码块和资产文本不增加候选。另建同路径的真实目标夹具，分别运行允许、拒绝、缺失三组。候选本身不证明目标存在或获准。

| i    | 输入                         | 确认与删除对照                                                                                                                         |
| ---- | ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| 0、2 | 两个结构化 user:bob          | 解析稳定 User，核验账号及来源访问权。两处合一边，只有合格的直接提及可认领 R1。换成 Alice 排除提醒。永久删除 Bob 清目标边并终止对应依据 |
| 1、3 | /xx/post/12、/yy/post/36     | 按各自社区、类型、inner_id 解析 Article，分别核验 Binding。另测 Blog、Changelog。永久删除目标清入边，删除来源清出边                    |
| 4    | /xx/doc/4/guide              | 按站点路径确认 Doc 和 ArticlePublic 选版。X 解绑只清 X 专属边，永久删除清双向边                                                        |
| 5    | /xx/post/12#comment-9        | 先验父资源及绑定，再验评论 inner_id 9。改 floor 不改定位。删除评论清双向边，父级永久清理覆盖所属评论                                   |
| 6    | ticket:77                    | 核验 Ticket 身份、发布和权限，允许引用时可入图。引用 Ticket 和 Ticket 正文均无用户提及通知。删除清双向边                               |
| 7    | https://example.org/user/bob | 规范外链按来源许可披露，移除链接或永久删除来源清边。另用 /u/bob 验普通站内用户链接，仍无直接提及                                       |

独立评论按父级是否允许评论、当前绑定和评论授权复核。基线 Ticket 评论创建和回复走不通，按下方入口矩阵验证拒绝。父级拒绝或证据未知时拒绝披露。每类均用 David 反查，先验焦点，再验两端 Gate、Lifecycle 和 Binding。仅允许知道存在时给不可点击占位，隐藏标识、标题和 URL。不可披露时无边、无计数。缺实体记脱敏异常。User、URL 不入图。

### 连续实例与首次公开

| 操作                                  | 独立预期                                                                                                                                                   |
| ------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 草稿、预览或未选 Snapshot 含 @Bob     | 已公开边不变，无提醒。另用正式选定的待审核 V1 建内部 R1，次数 2，无 P1                                                                                     |
| V2 移到 p2 [0, 1]，只留一处，重复保存 | R1 和首次建立时间不变，次数 1。迟到 V1 不覆盖 V2                                                                                                           |
| V3 审核首次合法公开 Post X            | 只绑定一次 P1，保留原 X、时间锚点及资格边界。迟到任务按 R1 取当前定位。Bob 的同绑定社区订阅共用 {Bob, X, P1}，两条件各有 Match，展示和阅读各一次           |
| 临时隐藏或软删后恢复                  | 隐藏期间保留内部边，禁止披露和交付。恢复另记事实，沿用 R1、P1 和原资格。已读仍已读，未确认须在期限内且资格连续才可首次交付。个人失权后恢复只重验已确认历史 |
| 显式空正文，随后新编辑重加            | 空正文结束 R1 并登记撤销。重加得 R2 和新发生。先撤后建、迟到创建或撤销 R1 均不改变 R2                                                                      |
| 损坏 JSON、超限、选版冲突或核验失败   | 失败不清边。分别在正文、关系、意图写入后注入回滚，重新读取均为提交前状态                                                                                   |
| 永久撤回来源或超期                    | 永久撤回清边并保留终局凭据，拒绝迟到复活。超期按来源终止或人工核对，不自动补发                                                                             |

### 发生、角色与渠道

原绑定按连续逻辑实例识别，物理行 ID 只用于核对当前绑定。普通文章迁往空目标时可复用物理行，迁往已有目标时删除源行并复用目标行。X→Y→X 三次范围各自独立，迁出终止旧实例，隐藏恢复沿用原实例。迁移、合并及重放不补发首发。旧撤销只作用于原实例。按 [BindingPersist](../../backend/api/lib/groupher_server/cms/articles/binding_persist.ex) 的 move_binding 两个分支核对。

CMS 提供发生时角色、原范围及当前定位。Notice 以收件人、原触发范围、规范发生唯一。Reason 在 Notice 内按种类和实例独立。位置、版本、当前访问路径、扫描和命令 ID 均不参与发生身份。

#### 范围与发生编码

按[命名规则](../rules/naming.md)和 MSG1.2 约定，目标持久化键为 (recipient_id, scope_type, scope_ref, occurrence_type, occurrence_ref)。纯模型只接收标量，接入时保留种类，避免同号跨域碰撞。

| 证据                         | 持久化约定                                                                                                                                                                             |
| ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 明确无范围、明确共享         | (none, 0)、(shared, 0) 分开唯一。未证范围留在来源待查                                                                                                                                  |
| 原 Binding、社区             | (binding, 正 bigint 逻辑实例 ID)、(community, 正 bigint 社区 ID)。提及按实际发布或评论绑定，社区订阅与同绑定 P1 汇合时沿用原逻辑实例。解绑不级联清除历史范围                           |
| 评论创建含回复               | occurrence_type 为 comment，occurrence_ref 为评论稳定 ID 的十进制文本。评论 123 的 Reply、Comment、Mention 共用一次发生。Reply 只作依据，拒绝 reply 发生。后续编辑新增提及另取编辑发生 |
| 发布、编辑、父级影响多个目标 | 分别使用 publication、edit。CMS 来源事务为每个独立目标认领规范小写 UUID，P1、PA、PB 各自可重放。提及与订阅引用同一份原事实。连续提及实例另用规范小写 UUID，恢复和重投沿用原值          |

MSG1.2 独立约束夹具中，评论 123 三份证据只认领一个 Notice 和一个活动归属，另用 reply 发生被拒绝。纯模型样例中的 comment/123 是带类型的标量示例，落库拆为 comment 与 123。按演练约束核对 ASCII、无尾随空格、occurrence_ref 最多 128 字节、instance_ref 最多 160 字节。角色未证时保留事实级待查，证实后才建 Reason。纯模型的 unknown 占位仅用于裁决。

独立用例将物理字段组装为纯模型标量，跨域保留种类。落库时使用权威方提供的分列值。下表中 P、E、R 分别代表独立的规范小写 UUID。r1、publication/p1、reply/123 等仅为模型示意，不能直接写入物理字段。

| 纯模型输入               | 持久化字段                                                                      |
| ------------------------ | ------------------------------------------------------------------------------- |
| binding/17、community/17 | scope_type 分别为 binding、community，scope_ref 均为 bigint 17                  |
| publication/P、edit/E    | occurrence_type 分别为 publication、edit，occurrence_ref 只存对应 UUID          |
| comment/123、follow/123  | occurrence_type 分别为 comment、follow，occurrence_ref 均为正整数十进制文本 123 |
| {mention, R}             | notice_reasons.type 为 mention，instance_ref 为 R 的 UUID，不含发生或位置       |

同次回复沿用 comment/123 的发生，Reply 的实例只参与依据唯一性。上述用例核对纯模型对照值，MSG1.2 的物理约束由独立数据库演练验证。

| 输入或顺序                                     | 预期                                                                                                                                                    |
| ---------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 同一无范围发生并发两次，另换收件人或发生       | 明确 none 重复只得一键，换任一项独立。明确 shared 独立。三项逐一置 unknown 均暂缓，缺失或无效拒绝，均不落键                                             |
| 同一父变化触发 PA、PB，PA 两条件               | 两份 Notice，PA 两依据只贡献一次。标读 PA 再撤销一个条件，PB 不变                                                                                       |
| 同人 Reply、Comment、Mention、两条订阅         | 枚举五项的 120 种到达顺序。未到的上级证据保留未知占位。已证 Reply 永久排除 Comment，即使 Reply 撤销。最终一条 Single Mention，一次阅读                  |
| Reply 存在性未知，两个渠道均关闭，Comment 有效 | Comment 仍有争议，可靠待查。确认 Reply 缺席才可按 Comment 认领。若证实 Reply 存在，Comment 不贡献站内或邮件                                             |
| 已证 Mention 与未知 Reply 同时存在             | Mention 可先展示。邮件只计独立已证依据，未知不披露、不组包。分别记录裁决资格、实际可发送和已受理，补理由不重复发送                                      |
| 已读后移除 Mention，另对照从未提及             | 已确认 Reply 沿原 Single 回落，保留 ID 和已读，不补组。无提及的首次互动为 Group 成员。后续编辑新增 @ 独立                                               |
| 关闭再开启偏好、仅邮件、确认后退订             | 代次中断不补发，只有邮件不产生站内确认，退订保留已确认历史。整体撤回后重放仍终止                                                                        |
| 共享 Doc，Bob 同时订阅 X、Y                    | 触发 X、Y、明确共享时分别有 2、2、3 份独立邮件资格。交换到达顺序结果相同。范围未证暂缓。X 解绑后仅在合同允许且 Y 重新授权时改定位，原触发不变，否则隐藏 |

## F2 = MG1 事务入口矩阵

[订阅切换记录](subs-s1-1.md)确认，旧 comment.created 订阅路径已退出，Post 仍走 comment.post_created，回复保留 comment.replied。显式触发通知的测试未证明普通评论和回复会自动产生 Notice。MG1 需保留同次角色证据，真实创建至收件人回读由 E6.4 与 MSG4.2 联验。

路径相对 backend/api/lib/groupher_server/cms。基线入口供定位，待验列是目标合同。正文领域持有事务及选版，FrontDesk 只提取。CMS.Mentions 在同一事务确认目标、作用域、连续实例、发生和撤销意图。同源串行复验，异源无全局锁。

| 所有者             | 基线入口                                                                                                                                                                                                                                                                                                                                                                                                                                                | 待验事务边界                                                                                                                              |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| Article            | [publication.ex](../../backend/api/lib/groupher_server/cms/articles/publication.ex) publish_in_transaction → capture_mentions                                                                                                                                                                                                                                                                                                                           | 锁定文章、选定 Snapshot、社区、时间及 operation_ref。首次合法公开固定 P1，编辑新触发另取发生                                              |
| Doc                | [queue_release.ex](../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue_release.ex) capture_mentions / hide_source                                                                                                                                                                                                                                                                                                                          | 发布行选版，稳定 Article 捕获一次。仅站点路径、评论或显式 Binding 依赖入关系键。内容范围、触发范围、访问范围分别记录                      |
| Comment            | [create.ex](../../backend/api/lib/groupher_server/cms/comments/commands/create.ex) 创建及回复、[update.ex](../../backend/api/lib/groupher_server/cms/comments/commands/update.ex) 编辑 → [mentions.ex](../../backend/api/lib/groupher_server/cms/comments/mentions.ex) created / update                                                                                                                                                                 | 父级聚合事务保留 version/hash、社区和操作引用。创建时固定发生及作者角色，编辑保留连续实例                                                 |
| Ticket             | [publish.ex](../../backend/api/lib/groupher_server/cms/tickets/commands/publish.ex) → [persist.ex](../../backend/api/lib/groupher_server/cms/tickets/persist.ex) capture_article_in_transaction                                                                                                                                                                                                                                                         | 保留发布时间和选版，核对关系写入及零直接提及。其他更新路径待补                                                                            |
| Seed               | [privileges.ex](../../backend/api/lib/groupher_server/cms/production_seed/privileges.ex) Parser.mentions → Capture.target_mentions                                                                                                                                                                                                                                                                                                                      | 共用纯提取，核对写入事务与重复解码                                                                                                        |
| 人工审核           | [review/decisions.ex](../../backend/api/lib/groupher_server/cms/review/decisions.ex) apply_in_transaction 要求调用方事务，锁定目标与范围，处理限制、AlertWall 和请求，最后 bump_graph。approve 结束适用限制                                                                                                                                                                                                                                             | 在裁决事务核对剩余限制、选版和可见性。只有首次合法公开才绑定 P1。该函数只见 Revision.bump，尚未证明 P1 或恢复事实登记                     |
| 普通文章解绑与迁移 | [unmirror.ex](../../backend/api/lib/groupher_server/cms/articles/commands/unmirror.ex) 经 Gate、BindingPersist.unmirror、BindingSupport.invalidate_scope。[binding_persist.ex](../../backend/api/lib/groupher_server/cms/articles/binding_persist.ex) 锁定文章与绑定，校验后删除绑定并更新图版本。move 另锁源和目的社区                                                                                                                                 | 验 X 专属边及资格终止，Y 和共享边保留。迁移不能改写原触发范围。普通文章路径不能作为 Doc 解绑证据                                          |
| 社区隐藏与恢复     | [community_hide.ex](../../backend/api/lib/groupher_server/cms/articles/commands/community_hide.ex) 和 [community_restore.ex](../../backend/api/lib/groupher_server/cms/articles/commands/community_restore.ex) 经 Gate 和 [BindingTrashPersist](../../backend/api/lib/groupher_server/cms/articles/binding_trash_persist.ex) 写入或移除社区隐藏事实。恢复核对 trash_id 和 revision                                                                      | 保留绑定，按社区复验权限。重复恢复不重发。核对实际变化与无变化分支的恢复意图                                                              |
| 文章回收与永久删除 | [restore_trashed.ex](../../backend/api/lib/groupher_server/cms/articles/commands/restore_trashed.ex) 和 [permanently_delete_trashed.ex](../../backend/api/lib/groupher_server/cms/articles/commands/permanently_delete_trashed.ex) 经 Gate 进入 [trash.ex](../../backend/api/lib/groupher_server/cms/articles/trash.ex) 的 restore_loaded / permanently_delete_loaded。前者恢复 lifecycle，后者转 destroy、处理所属评论并调用 mark_deleted              | 分别验证恢复事实和终局撤销。清理文章及所属评论双向边，保留独立防重凭据                                                                    |
| 评论删除           | [delete.ex](../../backend/api/lib/groupher_server/cms/comments/commands/delete.ex) 经 Gate 和父级聚合锁进入 delete_facts，更新审核、AlertWall、Lifecycle，写 tombstone 并登记 Effects.deleted                                                                                                                                                                                                                                                           | 这是软删入口。核对内部关系保留、披露立即停止及旧定位不可用。独立永久清理和恢复入口待核                                                    |
| Doc 下线与恢复     | [queue_release.ex](../../backend/api/lib/groupher_server/cms/doc_tree/publish/queue_release.ex) 的 remove_publications 锁定 ArticlePublic，删除公开选版、更新 Lifecycle 并调用 hide_source。[restore_workspace_node.ex](../../backend/api/lib/groupher_server/cms/doc_tree/commands/restore_workspace_node.ex) 经 Gate 进入 [WorkspaceRestore.run](../../backend/api/lib/groupher_server/cms/doc_tree/workspace_restore.ex)，恢复工作树、生命周期及队列 | 工作区恢复后单独核验正式发布。下线按文章 ID 调用 hide_source，不能据此证明 X 解绑时 Y 仍可读。共享 Doc 单站解绑入口待核                   |
| Doc 永久清理       | [purge_workspace_trash.ex](../../backend/api/lib/groupher_server/cms/doc_tree/commands/purge_workspace_trash.ex) 的命令与到期调度均进入 [WorkspaceTrashPurge.run](../../backend/api/lib/groupher_server/cms/doc_tree/workspace_trash_purge.ex)，解除 Ticket 来源并调用 mark_deleted                                                                                                                                                                     | 两条路径分别核对回滚、双向清理和终局凭据                                                                                                  |
| Ticket 评论        | [GraphQL 创建](../../backend/api/lib/groupher_server_web/resolvers/cms/comments.ex) 通用分支传 thread。Comment Create 的 create 与 reply_new_from_canonical 均调用 [Matcher.match_interaction](../../backend/api/lib/groupher_server/cms/artiment/matcher.ex)。Article 按 thread 分派，Ticket 落入 unsupported_artiment                                                                                                                                 | 创建和回复均按拒绝样例验无正文、边及意图。即使父级已发布且未锁评论，也不能跳过 Matcher。保留 Comment 父级授权复核，不新增 Ticket 评论能力 |

现有 [Capture](../../backend/api/lib/groupher_server/cms/artiment_mentions/capture.ex) 要求调用方事务。[Persist](../../backend/api/lib/groupher_server/cms/artiment_mentions/persist.ex) 的 hide_outgoing_mentions 对已有端点更新图版本，mark_deleted 另走删除路径。两者均需独立核对消息撤销证据。F2 用替身验证意图、回滚及提交后双向可读。业务方为每个独立目标固定 PA、PB 和原边界，Subs S1.2 核验匹配连续性，Messaging 负责依据、阅读、展示及终局持久化。

## F2 = MG1 准入与时序

1. 等 F1.3 与 MG0 通过，核对已合入的提取接口和归因约定。按[共同依赖表](interaction-search-eventhub.md)复用一份入口清单。MSG1.2 的约束演练提供编码对照，F2 可用事务替身验证意图。
2. 先锁定来源并复验选版，按原范围读取资格边界。推荐按固定顺序对发布范围取共享锁，规则变更取排他锁，持至提交。锁后重读最新已提交边界，旧快照重试。规则先提交才覆盖 P1，发布先提交时新增规则不补。双连接反序和回滚通过前保留为候选。
3. 在所属事务内一次提取、批量确认、写关系差量。来源方在最后一项有效阻断解除且当前选版首次合法公开的事务内，按稳定目标及原 Binding 只认领一次 P1。MG1 用替身验证提及引用原发生、范围、角色和锚点，真实来源原子登记由 EventHub 对应来源负责。已知无权或已删除目标不产生提醒，读时按授权裁剪。暂时缺证保留待查，解析或事务失败回滚。只改变定位的编辑延续 R1，实质新触发独立登记。恢复沿用原发生，另记恢复事实。
4. 提交后立即核对双向关系。MG2 独立验查询。MG3 等 MG1、E5 后对应 E6 来源及 MSG2/3 目标能力，与 E6.4 / MSG4.2 联验真实交接。正式启用前完成统一消息存储切换或同窗切换。

## 未证项

- Post、Blog、Changelog、Doc、Comment 的恢复期限、凭据保留期和超期处置均未定。逐来源确认前不放行恢复交付，禁止自动清除防重、撤销及阅读凭据。永久删除按合同清边并去敏，保留最小终局证明。不得从重试次数或回收站期限推算保留期。
- [ArticleBinding](../../backend/api/lib/groupher_server/cms/model/article_binding.ex) 仍声明单所有者索引的错误映射，后续[迁移](../../backend/api/priv/repo/migrations/20261115093000_drop_doc_single_owner_index.exs)已移除该索引。独立库的 to_regclass 查询确认索引不存在。X/Y 共享 Doc 仍须按真实发布入口建立两个获准访问范围，再做解绑验收。
- 补查自动审核、共享 Doc 单站解绑、评论独立永久清理与恢复、User 删除及 Ticket 更新入口。核对站内用户链接和无授权目标的写入策略。
- F1.3 和 MG0 后按[业务场景](business-scenarios.md)验 ART-02/03/05～08/12、LIFE-01/02/08/09、ACL-04/05。补空范围唯一、双连接同秒反序、锁等待、双方回滚及同源并发。共享发布锁和排他规则变更锁仍是候选。
- MG3 验真实交接和乱序，MSG2/3 验持久化及摘要，MSG5 验渠道受理。记录提交、夹具、输入顺序、实际输出和失败样例后再签收。
