# CMS.Mentions 事务与查询

> MG1 独立接口。现役发布、评论和清理命令仍走旧图。替换时只保留一条写入路径。见[路线图](roadmap/mentions.md)和[验收记录](../../migrations/evidence/mentions-mg1-workflow.md)。

## 正文事务

[CMS.Mentions](../../../backend/api/lib/groupher_server/cms/mentions.ex)由原命令在授权、锁定来源和选版后调用。文章传入已选 ArticlePublic、完整 Snapshot、原物理绑定和 operation_ref。评论传入写入返回的完整正文及同一原绑定。首次创建由绑定写入方登记连续实例。发布、编辑和读取只核验，缺少实例返回错误。

```elixir
with {:ok, %{selection_key: key}} <-
       Mentions.capture_article_in_transaction(public, snapshot, binding, operation_ref),
     {:ok, _} <- Mentions.attach_occurrence_in_transaction(key, fact) do
  {:ok, key}
end
```

上例适用于来源已在同一事务内确认并持久化发生的情况。待审只捕获引用，首次合法公开后由来源按原选版和逻辑实例关联事实。编辑与首次公开独立认领。来源登记及最终授权由 CMS 所属命令负责。提及层不分配 P1，不派发消息。任何失败交给外层回滚。

[Workflow](../../../backend/api/lib/groupher_server/cms/mentions/workflow.ex)在事务内重新核对原绑定、选版和评论正文哈希。[Persist](../../../backend/api/lib/groupher_server/cms/mentions/persist.ex)按来源、目标、引用类型和必要范围同步差量。重复位置保留次数，移位延续实例，删除后重加生成新实例。解绑调用 retire_binding_in_transaction，永久删除调用 remove_in_transaction。撤销保留原发生凭据，期限未定时禁止自动清除。

## 双向读取

稳定评论引用按捕获社区核验评论及父级的公开权限。显式评论路径使用路径给出的社区。缺少捕获社区或当前绑定不可读时，稳定引用不回退到其他社区。原绑定以逻辑实例保存，其他社区解绑及重建不改变该关系。见[双绑定测试](../../../backend/api/test/groupher_server/cms/mentions_comment_scope_test.exs)。

Mentions.mentions(community_slug, {:article, article_id}) 查询出边。Mentions.mentioned_by(community_slug, {:user, user_id}) 查询入边。文章和评论焦点均需当前社区的可读绑定。评论通过父资源和 inner_id 定位。返回 entries 和 next_cursor，按 first_seen_at 与边 ID 倒序，最多 20 条。续页传 after，游标绑定社区、方向与焦点。

[Query](../../../backend/api/lib/groupher_server/cms/mentions/query.ex)先检查焦点，[Visibility](../../../backend/api/lib/groupher_server/cms/mentions/query/visibility.ex)逐批通过 FrontDesk 核验两端、连续实例与选版。不可披露的边不计入结果。隐藏不删除关系，恢复后重新核验。用[事务与双向读取测试](../../../backend/api/test/groupher_server/cms/mentions_mg1_test.exs)验证回滚、旧选版拒绝、绑定回迁与分页。

## 单跳查询

Mentions.mentions_graph(community_slug, {:article, article_id}) 与评论焦点共用查询入口。一次读取合并入边和出边，每条边保留方向和次数。自引用、用户和外链不进入单跳结果。分页与双向读取共用排序，游标另按单跳查询隔离。

评论链接使用父资源公开路径和评论 inner_id。普通评论读取独立复核父级和评论权限。审核限制或社区隐藏生效后，受限焦点拒绝，另一端不披露对应关系。见[单跳与深链测试](../../../backend/api/test/groupher_server/cms/mentions_mg2_test.exs)和[验收记录](../../migrations/evidence/mentions-mg2-query.md)。
