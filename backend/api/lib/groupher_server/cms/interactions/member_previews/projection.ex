defmodule GroupherServer.CMS.Interactions.MemberPreviews.Projection do
  @moduledoc """
  Resolves previews to their physical projection and matching fact table.
  Writers already hold that projection; workers lock the same row before reading facts.

      target and reaction -> physical projection row -> ordered top-five facts
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Artiment.Matcher
  alias CMS.Interactions.{Config, Model.MemberPreviewBatch}
  alias CMS.Model
  alias Model.Embeds.User, as: Member

  @doc "Resolves the persisted preview key from the same metadata as the reaction writer."
  def key(info, id, reaction) do
    {type, emotion} =
      case reaction do
        {:emotion, emotion} -> {:emotion, to_string(emotion)}
        type -> {type, nil}
      end

    struct!(MemberPreviewBatch, [{info.foreign_key, id}, {:type, type}, {:emotion, emotion}])
  end

  @doc "Matches a single pending list including its optional emotion."
  def batch_query(key) do
    {target, id} = target(key)
    query = from(b in MemberPreviewBatch, where: field(b, ^target) == ^id and b.type == ^key.type)

    if key.emotion do
      where(query, [b], b.emotion == ^key.emotion)
    else
      where(query, [b], is_nil(b.emotion))
    end
  end

  @doc "Locks the physical projection, returning its current members and update fields."
  def lock(key) do
    with {:ok, info} <- info(key) do
      {target, id} = target(key)
      {schema, latest, revision} = fields(info, key.type)

      query =
        from(p in schema,
          where: field(p, ^target) == ^id,
          lock: "FOR UPDATE",
          select: %{id: p.id, users: field(p, ^latest)}
        )

      query = if key.emotion, do: where(query, [p], p.emotion == ^key.emotion), else: query

      case Repo.one(query) do
        nil ->
          nil

        row ->
          %{
            schema: schema,
            id: row.id,
            users: Enum.map(row.users, &Member.normalize/1),
            latest: latest,
            revision: revision
          }
      end
    end
  end

  # Read facts in a separate statement after acquiring the projection lock. The LIMIT
  # stays inside the join so a popular target needs only five ordered index entries.
  @doc "Builds the top-five query shared by all preview publications."
  def members_query(key) do
    {target, id} = target(key)
    schema = facts(target, key.type)

    ordered =
      from(f in schema,
        where: field(f, ^target) == ^id,
        order_by: [desc: f.inserted_at, desc: f.id],
        limit: ^Config.latest_users_limit(),
        select: %{user_id: f.user_id, id: f.id, inserted_at: f.inserted_at}
      )

    ordered = if key.emotion, do: where(ordered, [f], f.emotion == ^key.emotion), else: ordered

    from(f in subquery(ordered),
      join: u in Accounts.Model.User,
      on: u.id == f.user_id,
      order_by: [desc: f.inserted_at, desc: f.id],
      select: struct(u, [:id, :login, :nickname, :avatar])
    )
  end

  @doc "Reads participating accounts in descending fact time and ID order."
  def members(key) do
    key
    |> members_query()
    |> Repo.all()
    |> CMS.Snapshot.Members.bounded(Config.latest_users_limit())
  end

  @doc "Returns the physical foreign key and target ID."
  def target(%{article_id: id}) when not is_nil(id), do: {:article_id, id}
  def target(%{comment_id: id}) when not is_nil(id), do: {:comment_id, id}

  @doc "Resolves the authoritative fact table for a supported target and reaction."
  def facts(:article_id, :upvote), do: Model.ArticleUpvote
  def facts(:article_id, :collect), do: Model.ArticleCollect
  def facts(:article_id, :emotion), do: Model.ArticleUserEmotion
  def facts(:comment_id, :upvote), do: Model.CommentUpvote
  def facts(:comment_id, :emotion), do: Model.CommentUserEmotion

  defp fields(info, :upvote) do
    {info.reaction_info_model, :latest_upvoted_users, :upvote_preview_revision}
  end

  defp fields(info, :collect) do
    {info.reaction_info_model, :latest_collected_users, :collect_preview_revision}
  end

  defp fields(info, :emotion), do: {info.emotion_info_model, :latest_users, :preview_revision}

  defp info(%{comment_id: id}) when not is_nil(id), do: Matcher.match_interaction(:comment)

  defp info(%{article_id: id}) do
    case Repo.one(from(a in Model.Article, where: a.id == ^id, select: a.thread)) do
      nil -> nil
      thread -> Matcher.match_interaction(thread)
    end
  end
end
