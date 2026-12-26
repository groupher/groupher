defmodule GroupherServer.CMS.Mentions do
  @moduledoc """
  正文命令在持有来源锁并完成选版后提交引用输入。
  投影保留原绑定和版本证据，目标确认与公开资格由所属事务核验。

      选版命令 -> CMS.Mentions -> Projection
  """

  alias __MODULE__.Projection

  @doc "从已选 ArticlePublic 对应的 Snapshot 提取引用。"
  defdelegate project_article(public, snapshot, binding, operation_ref),
    to: Projection,
    as: :article

  @doc "从当前命令返回的完整评论正文提取引用。"
  defdelegate project_comment(comment, binding, operation_ref), to: Projection, as: :comment
end
