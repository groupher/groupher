defmodule GroupherServer.Analysis.Participation do
  @moduledoc """
  维护单篇文章的匿名互动历史，并在查询名单时校验业务事实的身份可见性。

      CMS 互动事务 -> MetricEvent -> 小时去重与公开累计人数
      已获权读者 -> 查询范围 -> 业务事实可见性 -> 游标分页
  """
  alias __MODULE__.{Persist, Query}

  @doc "在生产者事务中取得同一账号在本篇文章的统计标识。"
  defdelegate participant_key(article_id, user_id), to: Persist
  @doc "在消费者确认事件的事务内更新去重关系和累计人数。"
  defdelegate aggregate!(events), to: Persist
  @doc "两个绑定合并时同步合并其历史去重关系。"
  defdelegate merge_binding(source, destination), to: Persist
  @doc "永久注销事务解除所有统计身份关联，累计及历史贡献保留。"
  defdelegate detach_account(user_id), to: Persist
  @doc "分批清理精确窗口以外的参与明细及到期的匿名标识。"
  defdelegate prune!(now, limit), to: Persist
  @doc "检查是否还有超出保留期的参与记录。"
  defdelegate expired?(now), to: Persist
  @doc "按文章批量返回公开累计互动人数及覆盖起点。"
  defdelegate public_summaries(ids), to: Query
  @doc "在已获授权的文章或绑定范围内按账号去重。"
  defdelegate counts(article, opts), to: Query
  @doc "返回已获名单授权的查询者当前可展示的身份。"
  defdelegate members(article, viewer, opts), to: Query
end
