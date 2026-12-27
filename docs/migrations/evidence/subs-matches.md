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
- 当前阻塞：统一站内写入、列表、未读与标读尚未切换。经核验仍有效的工作保留 `subs_match_messaging_prerequisite`，按现有 Runner 退避，耗尽重试后记录失败；这不是站内确认。启用真实消费前仍需目标入口及真实同人 Mention 的授权、渠道代次与撤销交接，不能以旧读写接口或推断出的站内确认补足。
- [MSG4.4a](messaging-msg4-4a.md) 仅复跑 #706 已合入的 `NotificationStore` / `NotificationRead` 隔离夹具：同人同发生的直接提及与订阅合并、站内确认后才允许回落、回落保留已读。夹具结果不代表真实 MSG4.4b 消费。默认 registry 仍为空，没有真实发送。

恢复来源与原发生分别标识；新扫描事件不得替换既有 Match 的原 P1 或原来源事件。

专库 `groupher_groupher_62f78968_62f789680f8f86b4_test` 复跑 CMS 联合、Subs Match 及 Messaging 合并/终局夹具，43/43 通过（seed 827405，11.9 秒）。单条有效 Match 的采样从交付 WorkItem 领取到写回退避，排除上游发布、扫描与交接：21 条 SQL（不含事务控制），其中 19 条 SELECT、2 条 WorkItem UPDATE，无 INSERT。依次核对持久化 Match、P1 原事件、原范围准入与规则域共享锁、文章锁、原发生与当前可见性，再查本人条件/渠道和收件人存在。单次查询合计 298.299 ms、入口 328.238 ms；仅为隔离样本，不代表投影或生产性能。原始 Match 的重复交接保留同一凭据，伪造发生进入失败状态。
