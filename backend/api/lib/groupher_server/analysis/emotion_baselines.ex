defmodule GroupherServer.Analysis.EmotionBaselines do
  @moduledoc """
  从同一数据库视图采集存量文章各表情当前数、文章互动版本与观测时间。

      存量文章队列 -> CMS 表情计数与文章版本 -> Analysis 初始值
  """
  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.Model.ArticleEmotionBaseline

  @doc "采集一批未观测文章。已完成的基准不会被后续写入覆盖。"
  def observe!(limit) do
    rows =
      Repo.all(
        from(b in ArticleEmotionBaseline,
          where: is_nil(b.observed_at),
          order_by: [b.article_type, b.article_id],
          limit: ^limit,
          lock: "FOR UPDATE SKIP LOCKED"
        )
      )

    for {thread, entries} <- Enum.group_by(rows, & &1.article_type) do
      {:ok, info} = CMS.artiment_matcher_match_interaction(thread)
      ids = Enum.map(entries, & &1.article_id)

      values =
        Repo.all(
          from(b in ArticleEmotionBaseline,
            left_join: reaction in ^info.reaction_info_model,
            on: reaction.article_id == b.article_id,
            left_join: e in ^info.emotion_info_model,
            on: e.article_id == b.article_id,
            where: b.article_id in ^ids,
            select:
              {b.article_id, coalesce(reaction.interaction_revision, 0), e.emotion, e.users_count,
               type(fragment("date_trunc('second', statement_timestamp())"), :utc_datetime)}
          )
        )

      observed =
        for {id, [{_, revision, _, _, time} | _] = entries} <- Enum.group_by(values, &elem(&1, 0)) do
          totals =
            for {_, _, emotion, count, _} <- entries,
                not is_nil(emotion),
                into: %{},
                do: {emotion, count}

          %{
            article_id: id,
            article_type: thread,
            observed_at: time,
            interaction_revision: revision,
            totals: totals
          }
        end

      Repo.insert_all(ArticleEmotionBaseline, observed,
        conflict_target: [:article_id],
        on_conflict: {:replace, [:observed_at, :interaction_revision, :totals]}
      )
    end

    {:ok, length(rows)}
  end
end
