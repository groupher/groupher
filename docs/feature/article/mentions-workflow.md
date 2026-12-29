# CMS.Mentions 事务与查询

> MG1 写端与 MG2 公开读端在同一切换中启用。见[路线图](roadmap/mentions.md)和[验收记录](../../migrations/evidence/mentions-mg2-query.md)。

## 正文事务

[CMS.Mentions](../../../backend/api/lib/groupher_server/cms/mentions.ex)由原命令在授权、锁定来源和选版后调用。文章传入已选 ArticlePublic、完整 Snapshot、原物理绑定和 operation_ref。评论传入写入返回的完整正文及同一原绑定。首次创建由绑定写入方登记连续实例。发布、编辑和读取只核验，缺少实例返回错误。

```elixir
with {:ok, %{selection_key: key}} <-
       Mentions.capture_article_in_transaction(public, snapshot, binding, operation_ref),
     {:ok, _} <- Mentions.attach_occurrence_in_transaction(key, fact) do
  {:ok, key}
end
```

上例适用于来源已在同一事务内确认并持久化发生的情况。待审正文可以捕获引用；交付前重新核验原绑定、当前选版和公开权限。一级 Post 评论复用命令持有的审核证据，捕获结果随 `comment.post_created` 冻结，由投影入队 `mention.notify`。其余可通知来源直接登记 Outbox 意图，Ticket 不产生直接提及通知。实例通知暂沿用原邮箱，MG3 的统一消息事实另行联验。任何捕获失败交给外层回滚。

[Effects](../../../backend/api/lib/groupher_server/cms/mentions/effects.ex)是 `mention.notify` 的唯一 owner；直接登记和评论投影共用其入队函数，worker 也通过它复核并交付。用[通知切换测试](../../../backend/api/test/groupher_server/cms/mentions_notification_cutover_test.exs)验证真实评论入口和 worker。

[Workflow](../../../backend/api/lib/groupher_server/cms/mentions/workflow.ex)在事务内重新核对原绑定、选版和评论正文哈希。[Persist](../../../backend/api/lib/groupher_server/cms/mentions/persist.ex)按来源、目标、引用类型和必要范围同步差量。重复位置保留次数，移位延续实例，删除后重加生成新实例。解绑调用 retire_binding_in_transaction，永久删除调用 remove_in_transaction。撤销保留原发生凭据，期限未定时禁止自动清除。

## 双向读取

稳定评论引用按捕获社区核验评论及父级的公开权限。显式评论路径使用路径给出的社区。缺少捕获社区或当前绑定不可读时，稳定引用不回退到其他社区。原绑定以逻辑实例保存，其他社区解绑及重建不改变该关系。见[双绑定测试](../../../backend/api/test/groupher_server/cms/mentions_comment_scope_test.exs)。

Mentions.mentions(community_slug, {:article, article_id}) 查询出边。Mentions.mentioned_by(community_slug, {:user, user_id}) 查询入边。文章和评论焦点均需当前社区的可读绑定。评论通过父资源和 inner_id 定位。返回 entries 和 next_cursor，按 first_seen_at 与边 ID 倒序，最多 20 条。续页传 after，游标绑定社区、方向与焦点。

[Query](../../../backend/api/lib/groupher_server/cms/mentions/query.ex)先检查焦点，[Visibility](../../../backend/api/lib/groupher_server/cms/mentions/query/visibility.ex)逐批通过 FrontDesk 核验两端、连续实例与选版。不可披露的边不计入结果。隐藏不删除关系，恢复后重新核验。用[事务与双向读取测试](../../../backend/api/test/groupher_server/cms/mentions_mg1_test.exs)验证回滚、旧选版拒绝、绑定回迁与分页。

## 单跳查询

Mentions.mentions_graph(community_slug, {:article, article_id}) 与评论焦点共用查询入口。一次读取合并入边和出边，每条边保留方向和次数。自引用、用户和外链不进入单跳结果。分页与双向读取共用排序，游标另按单跳查询隔离。

评论链接使用父资源公开路径和评论 inner_id。普通评论读取独立复核父级和评论权限。审核限制或社区隐藏生效后，受限焦点拒绝，另一端不披露对应关系。见[单跳与深链测试](../../../backend/api/test/groupher_server/cms/mentions_mg2_test.exs)和[验收记录](../../migrations/evidence/mentions-mg2-query.md)。

## 公开查询接线

`mentions`、`mentionedBy`、`mentionsGraph` 和 `mentionsGraphArticleComments` 统一使用 `CMS.mention_page/5`。请求使用社区与公开编号，评论另带父资源编号。只返回可披露的节点、关系和后续游标。评论选择器按评论编号分页，每条评论只列一次。单个候选评论可能关联超过 100 个端点；去重后的文章状态和评论路径分别按 FrontDesk 上限分批核验，合并可见结果后再选页。GraphQL 不接受内部文章 ID 作为图定位。

[Core 查询](../../../frontend/core/query/mentionsGraph.ts)按账号、社区、焦点和用途缓存。挂载、重新聚焦和写入后重新核验。请求中或失败时隐藏未经复验的结果。缺页的评论深链通过[普通评论读取](../../../frontend/core/unit/Comments/List/useCommentDeepLink.ts)获取，父级不可访问时不再尝试专用图入口。正式切换需要同步替换写端与旧任务。

切换前暂停旧生产者和消费者，排空或逐项核定旧 `mention.notify`、含旧通知载荷的 `comment.post_created` 及其失败和重试项。不能向新消费者重投旧载荷。上线时同时启用当前关系写入和公开查询；回退须从同一检查点恢复应用和数据库。

## MG3 评论停流恢复

[NoticeFact](../../../backend/api/lib/groupher_server/cms/comments/notice_fact.ex)冻结原评论或直属回复角色、原绑定和收件人设置。隔离消费者 [NoticeDelivery](../../../backend/api/lib/groupher_server/cms/comments/notice_delivery.ex)按原事件重验角色、父级、当前权限与关系终局。原角色证据暂缺时，工作项保留 unknown_role 并按 Runner 有界退避。已证明身份与原事件冲突时拒绝处理。恢复后可直接领取原工作，耗尽重试进入失败核对。

[评论恢复用例](../../../backend/api/test/groupher_server/cms/comments/notice_delivery_test.exs)通过真实命令与隔离 Registry 验证撤下后重加、反序消费、临时失权与恢复原阅读状态、永久删除及超期。超期样本由测试明确传入等待项截止时间，生产期限另行裁决。已读历史按当前权限重验。本文的评论试验要求 test 构建并启用 post_comment_joint 与 direct_preferences。

父评论审核按原文章和直属回复目标复核，按事件业务键每页 50 条。同次审核以原事件和操作引用去重，沿用原绑定实例及子操作引用。文章审核逐条处理各评论自身的事件。隔离路由每轮复核装配一次。

2026-12-27 独立测试库，真实命令各执行一次拒绝与解除，再重放同一命令。51 条直属回复分两页，另有一条无关回复。两次审核各登记 51 条复核，重放无新增。拒绝 170 次 SQL、其中 111 次查询、38.991 毫秒。解除 158 次 SQL、其中 100 次查询、33.459 毫秒。单条样本分别为 71 和 59 次 SQL。分页限制单批读量，逐条持久化与终局核验仍随数量线性增长。样本只用于核对访问形态，高扇出同步预算待验证。

审核恢复复核原锚点下尚未认领的直属回复提及。跨镜像编辑按请求绑定完成正文与当前关系写入，原通知锚点不改写。父评论或回复的永久墓碑终止该发生，临时限制只隐藏。关闭直接渠道停止新资格及补发，已确认历史随当前权限恢复，业务撤销独立处理。

补验 39 项通过。父评论审核增加一次未认领候选查询，51 条样本拒绝 171 次 SQL、45.083 毫秒，解除 159 次 SQL、38.721 毫秒。跨镜像编辑验证 X 创建、Y 新增引用、X 解绑后 Y 再编辑，原始通知没有迁移或补开。

## 审核复核分批处理

隔离装配中的 [NoticeReview](../../../backend/api/lib/groupher_server/cms/comments/notice_review.ex)在审核事务内登记原目标和操作，领取后按原事件业务键读取最多 50 条。首页无游标下界，后续页沿用原操作和发生时间。每页派生复核与下一页意图同事务提交。续页核对父操作、子操作、发生时间与原范围，以父页事务保存的续页身份核对末键。迟到来源只走自身原事实，不改变已提交的分页边界。同一操作跨秒重放沿用已登记时间。原通知消费者继续核对两端权限、原绑定和终局。停流期间读取须即时重验权限，缺证拒绝披露。首次可见的未认领候选仍须在审核事务内按原范围冻结，按评论 ID 分页，每页至多 50 条。该路径的总写入随新增资格增长。

2026-12-27 基于 d0b5b4279 的专属新库回归 162 项通过，0 失败，42.5 秒。1、51、101 条既有回复的审核拒绝均为 70 次 SQL，解除均为 58 次。独立消费含重放与领取核对，分别为 19、139、259 次 SQL。样本排除首次可见新增资格，不代表生产预算。并发领取、重放、权限隐藏及恢复的用例见[评论恢复测试](../../../backend/api/test/groupher_server/cms/comments/notice_delivery_test.exs)。

## 停写后的只读清点

先由值班人员确认相关命令、旧消费者、重试和唤醒均已暂停，记录切换点与备份。对隔离恢复副本使用 [mention_cutover_inventory.sql](../../../backend/api/scripts/mention_cutover_inventory.sql)。从仓库根目录运行 `psql -X -v ON_ERROR_STOP=1 -d <已核对的隔离副本> -f backend/api/scripts/mention_cutover_inventory.sql`。脚本在同一只读快照中汇总旧图、新关系、Outbox 和 Oban，超时或查询失败时整份报告作废。

表计数为空值表示缺表。旧图只存档，空库建立目标关系。负载按旧标记、实例候选、混合、缺证和明确无提及分类。实例候选仍须核验完整合同。评论任务还处理其他业务，须保留非提及部分。核对原始存储状态、锁、待唤醒及投影标记，分别检查孤立任务和 worker 错配。对未决旧负载、未知格式、错配及仍在执行的任务暂停切换，交责任域逐项核实。禁止重投旧载荷、推断收件人或补造历史通知。

恢复副本保持 worker 停止，复跑同一清点并比对所有分组和计数。差异或缺证时保留副本并暂停恢复。确认后仅由原责任域依现行合同处置有效新意图，保留原实例、阅读进度及终局凭据。此工具只提供快照证据，停写和恢复由独立流程确认。

2026-12-27 基于 d2e6d667c，在独立迁移库写入六条合成 Outbox 记录和七条任务，worker 保持关闭。只读快照识别两条旧格式、一条混合、一条缺证、一条无提及、一条实例候选及一条孤立任务。使用 `pg_dump -Fc` 和 `pg_restore --single-transaction --exit-on-error` 恢复到另一空库。除库名与采样时间外，所有表计数、负载和任务分组一致。本次两库均无真实历史边，凭据和 EventHub 统计为空。未决旧负载和孤立任务触发人工核对，未执行投递。

当前选版与绑定检查按文章快照或评论版本及正文 hash 比对。两端均核查逻辑实例和资源归属。已撤销或撤回的凭据可以独立留存。旧 `mention.notify` 由 `CMSMentionNotifier` 处理，一级 Post 评论先由 `CMSOutboxComment` 处理 `comment.post_created`。逐来源核对原发生、原收件人、消息阅读进度与现时授权。隔离评论来源的原锚点、首次公开、通知及复核事件均需比对独立任务状态。正式接管由统一静态装配确认完整声明与消费闭包，旧消费退出和新消费启用同窗完成。当前清点不授予切换权限。

### 当前选版重建演练

[独立演练](../../../backend/api/test/groupher_server/cms/mentions_real_test.exs)在隔离库通过真实命令创建文章及评论。停写复核须锁定原逻辑实例，读取 ArticlePublic 指向的 Snapshot 和完整正文。评论通过 `Comments.Persist.preload_full_body` 强制回读，按版本、正文 hash 与原绑定核验。拒绝错误快照、旧版本和错实例。通过 Projection 和 Query 确认规范目标后，只调用 Persist 试算关系。已有关系保留连续实例。空目标图按当前正文生成新实例，只核对结构、位置和选版，禁止继承旧收件凭据。演练事务回退，核对原边、凭据及 Outbox、EventHub、Oban 计数。生产启用仍需逐来源核验实际权限、原消费退出及停写水位。

## 普通文章编辑提及

隔离装配的 [EditMention](../../../backend/api/lib/groupher_server/cms/articles/edit_mention.ex)覆盖 Post、Blog、Changelog 的公开编辑，原发生引用取编辑命令的操作 UUID。一次编辑只认领新关系实例，持续关系沿用原发生，审计缺证的历史关系保持原状。首发仍按原 P1 归因。Ticket 仅捕获引用关系，Doc 的共享正文与多文档发布批次仍按原入口处理。

可见编辑在选版事务冻结原收件人偏好并登记定向工作。审核阻断期间先持久化待公开证据，解除时按原实例与当前选版核验并冻结资格。消费者沿用原编辑者、选版和收件人证据，检查当前 Gate、连续绑定、选版及原实例。读取独立批量核验，只有已获准的事实返回普通文章定位。移除引用或关闭原逻辑绑定时登记一次撤回，保留终局证据。旧渠道关闭取消新增资格。已确认历史继续按现时授权读取，保留原阅读事实。
