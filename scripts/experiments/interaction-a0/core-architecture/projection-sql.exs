defmodule InteractionA0.Diagnostics.ProjectionQuery do
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias GroupherServer.Accounts.Model.User
  alias CMS.Artiment.Matcher
  alias CMS.Interactions.Config
  alias CMS.Model.Interaction.RoaringBitmap
  require RoaringBitmap
  @article_threads CMS.Artiment.Threads.article_enums()
  def article_command_state(%{id: id, thread: thread} = article, %User{id: user_id})
      when thread in @article_threads do
    with {:ok, info} <- Matcher.match_interaction(article) do
      query =
        from(stats in CMS.Model.ArticleStats,
          where: stats.article_id == ^id and stats.thread == ^thread,
          left_join: fixed in ^info.reaction_info_model,
          on: fixed.article_id == stats.article_id,
          left_join: emotional in ^info.emotion_info_model,
          on:
            emotional.article_id == stats.article_id and
              RoaringBitmap.contains(emotional.user_ids, ^user_id),
          select: %{
            interaction_revision: coalesce(fixed.interaction_revision, 0),
            viewer_has_upvoted: RoaringBitmap.contains(fixed.upvoted_user_ids, ^user_id),
            viewer_has_collected: RoaringBitmap.contains(fixed.collected_user_ids, ^user_id),
            emotion: emotional.emotion
          }
        )

      case Repo.all(query) do
        [] ->
          {:error, CMS.Articles.ErrorCat.projection_not_updated()}

        [first | _] = rows ->
          # Preserve the same vocabulary order as the full viewer projection,
          # even when the viewer has reacted with multiple emotions.
          emotions = MapSet.new(rows, & &1.emotion)
          emotion = Enum.find(Config.emotions(), &MapSet.member?(emotions, Atom.to_string(&1)))

          {:ok, first |> Map.delete(:emotion) |> Map.put(:viewer_emotion, emotion)}
      end
    end
  end

  def article_fact_state(%{id: id, thread: thread} = article, %User{id: user_id})
      when thread in @article_threads do
    with {:ok, info} <- Matcher.match_interaction(article) do
      query =
        from(stats in CMS.Model.ArticleStats,
          where: stats.article_id == ^id and stats.thread == ^thread,
          left_join: fixed in ^info.reaction_info_model,
          on: fixed.article_id == stats.article_id,
          left_join: emotional in ^info.emotion_info_model,
          on:
            emotional.article_id == stats.article_id and
              RoaringBitmap.contains(emotional.user_ids, ^user_id),
          select: %{
            interaction_revision: coalesce(fixed.interaction_revision, 0),
            viewer_has_upvoted:
              exists(
                from(f in CMS.Model.ArticleUpvote,
                  where: f.article_id == ^id and f.user_id == ^user_id,
                  select: 1
                )
              ),
            viewer_has_collected: RoaringBitmap.contains(fixed.collected_user_ids, ^user_id),
            emotion: emotional.emotion
          }
        )

      case Repo.all(query) do
        [] ->
          {:error, CMS.Articles.ErrorCat.projection_not_updated()}

        [first | _] = rows ->
          # Preserve the same vocabulary order as the full viewer projection,
          # even when the viewer has reacted with multiple emotions.
          emotions = MapSet.new(rows, & &1.emotion)
          emotion = Enum.find(Config.emotions(), &MapSet.member?(emotions, Atom.to_string(&1)))

          {:ok, first |> Map.delete(:emotion) |> Map.put(:viewer_emotion, emotion)}
      end
    end
  end
end
