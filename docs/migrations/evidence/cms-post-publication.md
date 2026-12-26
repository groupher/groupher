# CMS Post 首发证据

此文记录 #713 的隔离接口。真实命令及 EventHub 的本地联合接线另见 [CMS Post 首发联合验收](cms-post-publication-joint.md)；不回填历史。

## 事实与读取

`PostPublications.record_in_transaction/3` 只供持有社区、文章、绑定及选版锁的首次发布事务在最终阶段调用。调用方须完成 History 和标签写入，并传播失败。它核对首次 `ArticleEvent(:publish)` 的来源社区及对应 `ArticlePublic` 选版、#700 的活动 BindingInstance、匿名 Gate 和 Post 模块开关。每个连续范围仅保留一个 P1；同操作重读原 UUID，不覆盖证据。原操作、业务时间、选版和范围都保留各自身份。不得用提交后查到的历史事件补造原发生。

调用方可在社区准入后、文章锁前用 #707 的 `Subs.Query.boundaries/1` 获取按社区 ref 排序的共享锁证明。CMS 冻结完整且有效的三项原始规则值；缺域、未启用或起点无效时不授予订阅资格。08 仍须复核当前域、条件、用户区间和渠道。迁移 `20261226011200` 只新增原事实表，无级联清理；有事实时拒绝回滚。

`PostPublications.verify/1` 按发生 UUID 返回 `%{fact: fact, status: status, current_selection_ref: ref}`。`fact` 中的 `selection_ref` 始终是原选版。`:public` 要求原范围仍活动且匿名 Gate 和模块均允许，才返回当前选版；隐藏或无法确认当前可读为 `:unavailable`，身份不一致为 `:unverified`，已证连续范围关闭为 `:terminated`，缺失事实不在结果中。只有 `:public` 可作为当前公开依据；消费者须逐项和请求的原身份比较。读回结果是单条 SQL 的快照，不提供后续交付权限租约。

## 联接边界

- #710 / 05 负责共享选版捕获点和直接提及 R；P1 不读取正文、不写 R。等唯一捕获点签认后，才可按原 `(target_ref, scope_ref, selection_ref)` 挂接，且只写一次。
- #711 `92fa7c1da` 的 Match 认领以已核验 CMS 来源为调用前提。08 可从原事实取 `target_ref`、`scope_ref`、`occurrence_ref`、`selection_ref`、`operation_ref`、`occurred_at` 和边界；`source_event_id` 需待定向事件建立后另行交付。当前无上线触发或生产扫描。
- 审核解除后的首次可见、多域锁序接管、恢复、迁移影响键、标签原事实及 06 来源版本不在本次隔离交付内。对未证来源没有默认放行。

## 验证入口

在该 checkout 独立 test 库执行 `mix test test/groupher_server/cms/articles/post_publications_test.exs`。通过实际 CMS 首发命令在外层事务内运行证据接口；用 Repo telemetry 核对批量读取 SQL。
