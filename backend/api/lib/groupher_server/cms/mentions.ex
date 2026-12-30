defmodule GroupherServer.CMS.Mentions do
  @moduledoc """
  正文命令在持有来源锁并完成选版后提交引用输入。
  投影保留原绑定和版本证据，目标确认与公开资格由所属事务核验。

      选版命令 -> CMS.Mentions -> Projection / Workflow / Query
  """

  alias __MODULE__.{Projection, Query, Workflow}

  @doc "原首发和收件人对应的 R 列表，包含已终止凭据。"
  defdelegate publication_mention_receipts(pairs), to: Query

  @doc "读取请求社区中可披露的当前出边。"
  def mentions(community, source, opts \\ []) do
    Query.page(community, :outgoing, source, opts)
  end

  @doc "读取请求社区中可披露的当前入边。"
  def mentioned_by(community, target, opts \\ []) do
    Query.page(community, :incoming, target, opts)
  end

  @doc "只返回焦点直接相邻的公开文章和评论，保留边方向和次数。"
  def mentions_graph(community, focus, opts \\ []) do
    Query.page(community, :graph, focus, opts)
  end

  @doc "在选版命令内核验原绑定、一次提取并登记文章关系。"
  defdelegate capture_article_in_transaction(
                public,
                snapshot,
                binding,
                operation_ref,
                mode \\ :direct
              ),
              to: Workflow

  @doc "在公开树写入后按已选版本批量登记 Docs 提及。"
  defdelegate capture_articles_in_transaction(entries, operation_ref, actor_id), to: Workflow

  @doc "在创建、回复或编辑事务内登记已选评论的关系。"
  defdelegate capture_comment_in_transaction(comment, binding, operation_ref, mode \\ :direct),
    to: Workflow

  @doc "在原绑定下构造当前评论选版，复用本次写入持有的投影。"
  defdelegate prepare_comment_in_transaction(comment, binding, operation_ref, fields),
    to: Workflow

  @doc "在正文事务中复核选版并写入当前关系差量。"
  defdelegate capture_in_transaction(selection, mode \\ :direct), to: Workflow

  @doc "镜像编辑后只同步另一原范围已有的连续实例，返回撤下的旧实例。"
  defdelegate refresh_comment_scope_in_transaction(capture, scope), to: Workflow

  @doc "将来源已认领的发生关联到仍连续的直接提及。"
  defdelegate attach_occurrence_in_transaction(selection_key, fact), to: Workflow

  @doc "终止原逻辑绑定实例的专属关系和提及资格，保留终局证据。"
  defdelegate retire_binding_in_transaction(instance_id), to: Workflow

  @doc "撤回选版时只终止来源出边，保留入边供当前权限裁剪。"
  defdelegate remove_source_in_transaction(resource), to: Workflow

  @doc "在永久删除事务内清理双向边与附属评论，保留终局凭据。"
  defdelegate remove_in_transaction(resource), to: Workflow

  @doc "从已选 ArticlePublic 对应的 Snapshot 提取引用。"
  defdelegate project_article(public, snapshot, binding, operation_ref),
    to: Projection,
    as: :article

  @doc "从当前命令返回的完整评论正文提取引用。"
  defdelegate project_comment(comment, binding, operation_ref), to: Projection, as: :comment
end
