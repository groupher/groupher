# Subs S2.2 Match 隔离验收

基线 `badec99a50f24773fe1c5382dc17ccd582a7c09d`（#707）。[11500 迁移](../../../backend/api/priv/repo/migrations/20261226011500_create_subs_matches.exs)仅增加 `subs.matches`、复合外键所需唯一性及引用索引。两组外键将关系、收件人、条件与原社区绑定；原 CMS 事实不使用跨 Context 级联外键。

## 迁移与恢复

源为 be00 专属 PostgreSQL 14.23 测试库 `groupher_groupher_62f78968_62f789680f8f86b4_test`，迁移前有 919 个版本，末次为 `20261226011000`，版本序列指纹为 `1c883bdbafff891b486d3edd76becadf`，四张规则表均为空。升级前备份恢复至独立库 `groupher_meh08_11500_restore`；版本数量、末次版本、序列指纹和四表行数一致，且无 `subs.matches`。这是空历史结构排演。

空表回滚与重迁通过。回滚按规则域、关系、条件、渠道、Match 的顺序锁定；分别在存在 Match 和仅保留其 EventHub 事实时实测拒绝（`P0001`），原历史留存。两条独立连接并发领取返回同一 Match，最终只有一条交接事实。演练结束后清理了本次提交的夹具，保留迁移和恢复库。

## 写入与交接

[隔离用例](../../../backend/api/test/groupher_server/cms/communities/subscribe/subs_matches_test.exs)从真实 Post 和本人选择命令取绑定实例、选版及操作。缺失的 P1 和来源事件由夹具表示。两个真实 Post 用于核对同父操作下独立目标的存储语义；当前真实发布命令本身只发布一个目标。原规则域锁与当下活动条件复核在 Match 事务内完成，EventHub 待派发事实与首份 Match 原子写入。测试注册表用独立监听器验证重复派发只保留原 WorkItem。

重放查询的 `EXPLAIN (ANALYZE, BUFFERS)` 在空表上使用三列唯一索引 `matches_condition_id_scope_ref_occurrence_ref_index`，一次索引扫描、零行返回。当前仅测单条领取，不代表未来扫描、批量读权限复核或端到端通知性能。

`SqlCapture` 只包围领取事务；不含 Post 发布、本人选择与后续回读。单次样本：

| 操作     | SQL 条数（不含事务控制） | 查询合计（毫秒） | 入口耗时（毫秒） |
| -------- | -----------------------: | ---------------: | ---------------: |
| 首次领取 |                        5 |            2.967 |           14.084 |
| 同源重放 |                        4 |            1.010 |            1.787 |

两条共同查询分别用于获取共享域锁及锁后读本人条件与渠道。首次执行新增 Match、登记 EventHub 事实并查询退役标记；重放仅尝试唯一键插入并读回原 Match，未新增事实。

## 07 联验调用

从 `backend/api` 显式加载 [`test/support/subs_match_registry.exs`](../../../backend/api/test/support/subs_match_registry.exs)，取得 `GroupherServer.Test.Subs.MatchRegistry.registry!()`。在持有 CMS 原 P1、绑定和当前 Gate 核验的事务内，将此 registry 和由原证据填充的 `%Subs.Model.Match{authorization_type: :public_post}` 传给 `Subs.Persist.Matches.claim_in_transaction/2`。使用原来源事件 ID、原 P1 UUID、原操作和原发生时间；错误须交给事务所有者回滚。事务提交后，可将同一 registry 和新 `subs_match_created` 事件 ID 传给 `EventHub.handoff/3`，核对原 WorkItem。生产 `EventHub.registry!()` 保持空装配，不能代替联验 registry。

## 08 联验与后续接口

- CMS：公开 Post 接入[原 P1 复核和有界候选扫描](cms-post-publication-joint.md)。每页由 WorkItem 驱动，并与续页事件原子提交。
- 站内交付前复核（基线 `a0b31d13e`）：隔离 Runner 以 Match 交接载荷及元数据核对持久化行，再按原来源事件、绑定、选版、规则边界与发生时间复核 P1。保持社区准入 → 原规则域 → 文章的锁序。同一锁域下重查本人条件、活动期和站内渠道代次。原绑定终止、暂停后恢复或取消重订时完成旧工作，不新增通知；来源未知时重试，身份冲突时失败。
- 真实单独订阅联验（基线 `bfeac0f74`）：来源、当前公开范围与连续资格核验后，按同一事务内的 P1 直接提及凭据检查收件人。无交叉依据时以真实 P1、Match UUID 和站内代次调用 #706 `NotificationStore.reconcile/1`；投影和 WorkItem 完成同事务。存在同人直接提及凭据时保留 `subs_match_direct_evidence_pending`，等候 07 的独立授权、渠道证据和撤销交接。
- `NotificationRead` 隔离联验先锁定并核验本次 P1，再进入收件人锁；权限回调仅覆盖这一个收件人的原范围及发生。验证一行、未读、标读、重放和撤权后的实时摘要与拒绝旧阅读引用。该回调不提供通用授权覆盖或旧投影清理；产品统一列表/标读接线、已交付投影的主动撤权同步及真实同人提及组合仍未验收。
- [MSG4.4a](messaging-msg4-4a.md) 复跑 #706 已合入的 `NotificationStore` / `NotificationRead` 隔离夹具：同人同发生的直接提及与订阅合并、站内确认后才允许回落、回落保留已读。夹具结果不代表真实 MSG4.4b 消费。默认 registry 仍为空，没有真实发送。

恢复来源与原发生分别标识；新扫描事件不得替换既有 Match 的原 P1 或原来源事件。

专库 `groupher_groupher_62f78968_62f789680f8f86b4_test` 复跑 CMS 联合、Subs Match 及 Messaging 合并/终局夹具，43/43 通过（seed 827405，11.9 秒）。单条有效 Match 的采样从交付 WorkItem 领取到写回退避，排除上游发布、扫描与交接：21 条 SQL（不含事务控制），其中 19 条 SELECT、2 条 WorkItem UPDATE，无 INSERT。依次核对持久化 Match、P1 原事件、原范围准入与规则域共享锁、文章锁、原发生与当前可见性，再查本人条件/渠道和收件人存在。单次查询合计 298.299 ms、入口 328.238 ms；仅为隔离样本，不代表投影或生产性能。原始 Match 的重复交接保留同一凭据，伪造发生进入失败状态。

隔离写入的归因采样覆盖领取到投影提交，排除发布、Match 扫描、独立交接及读回。三次单独订阅投影均为 31 条 SQL，其中 23 条 SELECT；数据库查询合计 17.767 / 19.592 / 20.570 ms，入口 21.160 / 30.086 / 31.540 ms（seed 649553 / 827405 / 741988）。有同人直接提及的待查路径为 22 条 SQL、16.409 ms 查询、19.264 ms 入口，无 INSERT。两条路径均以 `PostPublications.verify/1` 的当前公开 Gate 查询为最慢项，约 11.5–12.1 ms。未复现旧样本的 298.299 ms；旧样本缺少逐查询归因，不能认定是冷缓存，也不作生产性能结论。

隔离投影复验覆盖 CMS 联合、Subs Match、#706 合并/终局夹具共 45 项（seed 649553）。真实单独订阅使用独立收件人；另以真实同人直接提及验证待查且不写通知，以暂停恢复、取消重订和来源撤权验证旧依据不补写。生产构建不启用隔离投影，默认 registry 为空。

## 主动撤权与原资格终止

作者本人订阅并发布时保留原 Match。投影和撤权分别核对原身份与资格后终结作者工作，不登记通知事实。一次真实首发同时覆盖作者、其他订阅者和被直接提及的订阅者。其他订阅者收到一条提醒，同次直接提及仍等待独立渠道证明。

[隔离重查](../../../backend/api/lib/groupher_server/subs/match_rechecks.ex)在暂停、取消、模块关闭或原绑定关闭事务中只登记一条范围意图。暂停和取消冻结关系 ID 与变更前修订上限，模块关闭冻结社区与原启用代次，绑定关闭按关闭操作定位原逻辑实例。回滚不留事件。

EventHub 监听器按 Match UUID 升序读取最多五行，每页交接至多四条。第五行仅用于判断是否续页。单项事件和指向原意图的续页游标随本页事务一起提交。单项事件保留原 P1 事件 ID，因果链指向直接上游页。监听器先核实原来源事件和 P1，再锁原域与文章，核对原绑定、条件及启用期。已证终止时只撤销原订阅依据。原身份冲突拒绝，来源缺证重试。原操作重放、恢复和重订不重建旧发生。缺少直接提及渠道证明的投影仍待查。

[原生回归](../../../backend/api/test/groupher_server/cms/articles/post_publication_joint_test.exs)覆盖先撤后投、重复交接、暂停恢复、取消重订、模块重开、绑定迁出和已读历史。未读撤销后摘要归零，已读历史仍按当前范围权限读取。独立库核验通过后，种子 9、`TEST_REF_ISOLATED=1` 下运行 CMS 联合、订阅目录、绑定实例和消息归因四组，79 项通过，53.8 秒。六次单条重查从领取到完成分别执行 34、33、34、34、26、28 条 SQL。采样排除来源写入和交接。

模块关闭后先重开并产生九条新资格。原意图仅交接旧九条，分为 4、4、1 三页。首批交接后强制回滚，单项事件和续页均未留存。提交后重放首批，事件身份保持一致。关闭命令执行 17 条 SQL，耗时 7.860 ms，未访问 Match。三页含交接、消费与重复交接，分别执行 21、22、14 条 SQL，耗时 6.809、8.257、5.140 ms，每页各一次 Match 查询。样本仅证明返回行数和写入上限，索引访问量及高基数成本仍待验收。

## 04、07、08 联合站内验证

12 月 27 日，联合分支基线 6822d0568。只在隔离装配中使用 PostPublicationJoint 原事务和 12300 的本人渠道证明。Match 交接沿用 08 Runner，直接提及一侧在原来源事务中显式调用 project_direct_in_transaction，核对原 P1、当前公开范围、原 R 集合和各 Match。二者共用一次归因。当前仅验证显式交接，尚未验证独立提及任务的自动调度与恢复。

先交接直接提及或先消费 Match 均只展示一条未读提及。按原权限确认后，以真实工作副本保存及发布命令撤下提及，原 R 有撤销时间，重查后同一条消息回落通知分类，保留已读状态。偏好关闭再开不会恢复原 R，订阅暂停恢复不恢复原 Match。缺设置及后续开启均保留待查，立即再次领取无任务。作者自订阅工作正常结束，不生成消息。

独立非 Git 副本和新空库 groupher_73a2_meh04_joint_er5cbx_test，逐次预检 MIX_ENV=test、Repo.config 的 localhost、5432、精确库名及空 URL。完整迁移 831 项，最高 12300。以 TEST_REF_ISOLATED=1 运行以下命令，54 项通过，26.2 秒。包括两种偏好与发布顺序、两种扫描与撤权顺序的独立连接测试。

```bash
MIX_ENV=test TEST_REF_ISOLATED=1 mix test test/groupher_server/cms/articles/post_publication_joint_test.exs test/groupher_server/messaging/{direct_preferences,post_inbox,notification_attribution}_test.exs --seed 9
```

单次 Match 消费采样包括事务控制。先交接提及再消费 Match 为 34 条 SQL、查询 51.8 ms、入口 59.7 ms。先消费 Match 为 36 条 SQL、查询 36.2 ms、入口 41.3 ms。各含 28 条 SELECT。两侧均未计入发表、来源扫描及手动直接交接的耗时。数据仅用于核对访问路径，未设延迟预算。统一收件箱和正式调度未启用。

## 04 Post 直接提及任务与恢复

基于 330d1acba 的隔离增量在独立副本与全新迁移库复用上方命令，58 项通过，耗时 24.5 秒。测试用真实发布和编辑命令，在隔离注册表中调用 Wake 与 Consume，检查 Oban 队列和 WorkItem。模拟停流时仅提前本夹具租约到期，扫回后旧认领失效，重投仍只有一条消息。撤销先到、旧请求迟到、原绑定关闭均未恢复旧提及。缺证工作在第八次尝试后终止，独立撤销仍能让订阅回落。测试通过提前本夹具的可用时间验证退避，未等待实际定时器。

同轮 Match 消费两种顺序分别为 36 和 34 条 SQL，均含 28 条 SELECT，查询时间分别为 169.1 和 6.6 ms。采样范围只含 Match 消费，不能用于估计整条调度链耗时。未验证大范围绑定关闭、偏好变更主动重查或生产调度。

## 03 独立合流与生产命令图

基线 021ceb9a5，合流 9f9e10a5c 至 8b94ae247 的十二文件差异。第一独立空库执行上方四文件命令，58 项通过，16.2 秒。第二独立空库增加 BindingInstances、PostPublications、MG1、MG1 Storage、MG1 Projection、Subs Matches 和 EventHub Batch，110 项通过，34.5 秒。均为 seed 9，最高迁移版本 20261226012400。直接工作的登记、撤销及关闭限定为测试构建，生产命令仅有禁用返回。dev 生成的 CMS 调用图无未解析边。

单次独立采样使用 SqlCapture，以下数值分别为 SQL 语句数、事务控制数、查询微秒及入口微秒。补扫唤醒 13、8、7093、18779，回收后消费 34、4、32123、36593，重复消费 1、2、319、488。真实编辑撤销 172、6、81362、130526，撤销消费 37、4、41219、55859，原请求迟到 31、4、28040、31777。未归属均为零。只核对调用与事务归属，未设置性能预算。

基线默认装配为空。独立关注装配反例强制两条隔离来源到期，未限制的补扫将 post_first_visible 标记 failed，错误 unknown_event。单独加载 85e69b7e1 的 Batch 后两次补扫保留两条待处理来源。正式联合装配需要显式区分已声明的其他来源，并保留未知来源的失败处理。

### 共享测试库的补扫范围

联合测试显式设置 event_hub_test_assemblies，列出当前默认装配和 Post 隔离装配的 event_names。Batch 只在 test 构建且当前装配参与此配置时排除其他装配独有的类型。未声明来源仍按 unknown_event 失败处理。生产扫描保持原有全量来源检查。后续关注装配应沿用此限制。

独立探针让两条隔离来源同时到期，非空关注装配连续两次补扫均未领取，P1 和直接提及仍待处理。复用库跑组合时 90/93 通过，三个失败均在补扫组，两个命中同一非夹具事件；第三个新空库单独运行完整 Batch 与 Queue，35 项通过，1.8 秒。含普通未知事件、双隔离源、未知事件与隔离源混合、原补扫及任务回放。

```bash
MIX_ENV=test TEST_REF_ISOLATED=1 mix test test/groupher_server/event_hub_{batch,queue}_test.exs --seed 9 --max-cases 1
```

## 公开 Post 隔离恢复

[测试挂接](../../../backend/api/test/support/subs_post_recovery.exs)在真实回收站恢复事务中按回执登记独立扫描，保留原 P1、原绑定与资格边界。登记失败时恢复、回执和扫描一起回滚。重复登记复用原事件，过期恢复按生命周期版本终结。

[联合回归](../../../backend/api/test/groupher_server/cms/articles/post_publication_joint_test.exs)停止首发后继续消费原扫描至末页，再验证恢复与旧工作反序、隐藏期间新增订阅、暂停恢复和直接提及偏好变更。已读历史在隐藏期间拒绝读取，恢复后保留原读状态。测试只推进夹具工作项的可用时间，生产恢复登记与唤醒仍待接线。私有成员实例另行验收。

独立库种子 24，联合发布、订阅、绑定实例、消息归因与直接偏好共 101 项通过，耗时 26.7 秒。停流时夹具积压一条，最老等待不足一秒，三页排空耗时 109.567 ms。
