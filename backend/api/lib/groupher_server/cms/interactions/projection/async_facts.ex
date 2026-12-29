defmodule GroupherServer.CMS.Interactions.Projection.AsyncFacts do
  @moduledoc """
  规范互动目标与具体关系表的映射，供统计和预览共用。

      target_type / target_ref / type / emotion -> authoritative Fact query
  """

  import Ecto.Query

  alias GroupherServer.CMS

  alias CMS.Model.{
    Article,
    ArticleCollect,
    ArticleUpvote,
    ArticleUserEmotion,
    Comment,
    CommentUpvote,
    CommentUserEmotion
  }

  @doc "构造同一互动维度的稳定目标键及 Fact 查询。"
  def dimension(target_type, type, emotion) do
    {target_schema, field, id_type} =
      case target_type do
        "article" -> {Article, :article_id, Ecto.UUID}
        "comment" -> {Comment, :comment_id, :integer}
      end

    schema =
      case {target_type, type} do
        {"article", "upvote"} -> ArticleUpvote
        {"article", "collect"} -> ArticleCollect
        {"article", "emotion"} -> ArticleUserEmotion
        {"comment", "upvote"} -> CommentUpvote
        {"comment", "emotion"} -> CommentUserEmotion
      end

    fact = from(f in schema)

    fact =
      if type == "emotion" and is_binary(emotion),
        do: from(f in fact, where: f.emotion == ^emotion),
        else: fact

    %{
      target_type: target_type,
      type: type,
      emotion: emotion,
      target_schema: target_schema,
      field: field,
      id_type: id_type,
      fact: fact
    }
  end

  @doc "按目标生命周期过滤仍可发布互动的物理记录。"
  def live_query(%{target_type: "comment", target_schema: schema}) do
    from(c in schema,
      join: lifecycle in GroupherServer.CMS.Model.CommentLifecycle,
      on: lifecycle.comment_id == c.id,
      where: lifecycle.state == :visible
    )
  end

  def live_query(%{target_type: "article", target_schema: schema}) do
    from(t in schema,
      join: lifecycle in GroupherServer.CMS.Model.ArticleLifecycle,
      on: lifecycle.article_id == t.id,
      where: lifecycle.state != :destroy
    )
  end

  @doc "将规范文本身份还原为实际目标主键类型。"
  def id(%{id_type: Ecto.UUID}, ref), do: ref
  def id(%{id_type: :integer}, ref), do: String.to_integer(ref)

  @doc "从候选项提取稳定消费维度。"
  def key(target), do: {target.target_type, target.type, target.emotion}

  @doc "按已排好优先级的目标中首次出现的维度顺序组批。"
  def ordered_groups(targets) do
    groups = Enum.group_by(targets, &key/1)

    targets
    |> Enum.map(&key/1)
    |> Enum.uniq()
    |> Enum.map(&{&1, Map.fetch!(groups, &1)})
  end
end
