defmodule GroupherServer.CMS.Interactions.Projection.AsyncRead do
  @moduledoc """
  读取 Post 点赞的公共统计、独立预览及本人当前事实。

      Article -> ReactionStats / MemberPreview -> GraphQL state
      ArticleUpvote -> 当前用户即时状态
  """

  require GroupherServer.CMS.Model.Interaction.RoaringBitmap
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User

  alias CMS.Model.{
    Article,
    ArticleCollect,
    ArticleUpvote,
    ArticleUserEmotion,
    Embeds,
    Interaction.RoaringBitmap
  }

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    InteractionEvent,
    MemberPreview,
    StatsPublicationFence,
    ReactionStats
  }

  @doc "批量读公开计数、版本与待修复状态，不读取 Bitmap 本体。"
  def counts(ids) do
    from(a in Article,
      where: a.id in ^ids,
      left_join: s in ReactionStats,
      on: s.article_id == a.id and s.type == "upvote" and s.emotion == "fixed",
      left_join: fence in StatsPublicationFence,
      on:
        fence.target_ref == type(a.id, :string) and fence.target_type == "article" and
          fence.type == "upvote" and fence.emotion == "fixed",
      select: %{
        target_id: a.id,
        upvotes_count: coalesce(s.count, 0),
        interaction_revision: coalesce(s.revision, 0),
        stats_pending_repair:
          not is_nil(fence.id) and
            (fence.repair_required or (fence.latest_revision > 0 and is_nil(s.id)))
      }
    )
    |> Repo.all()
    |> Map.new(&{&1.target_id, &1})
  end

  @doc "批量读取当前本人 Fact 与公开统计、预览；公共访问不执行成员 Bitmap 命中。"
  def states(ids, viewer) do
    pending_source =
      from(e in InteractionEvent,
        where:
          e.target_type == :article and
            e.stable_target_ref == type(parent_as(:article).id, :string) and e.type == :upvote and
            e.wakeup_pending,
        select: 1
      )

    rows =
      from(a in Article,
        as: :article,
        where: a.id in ^ids,
        left_join: s in ReactionStats,
        as: :stats,
        on: s.article_id == a.id and s.type == "upvote" and s.emotion == "fixed",
        left_join: preview in MemberPreview,
        on:
          preview.article_id == a.id and preview.type == "upvote" and preview.emotion == "fixed",
        left_join: progress in ConsumerProgress,
        on:
          progress.target_type == "article" and progress.target_ref == type(a.id, :string) and
            progress.consumer == "preview" and progress.type == "upvote" and
            progress.emotion == "fixed" and progress.scope_ref == "stable",
        left_join: fence in StatsPublicationFence,
        on:
          fence.target_ref == type(a.id, :string) and fence.target_type == "article" and
            fence.type == "upvote" and fence.emotion == "fixed",
        select: %{
          target_id: a.id,
          upvotes_count: coalesce(s.count, 0),
          interaction_revision: coalesce(s.revision, 0),
          stats_pending_repair:
            not is_nil(fence.id) and
              (fence.repair_required or (fence.latest_revision > 0 and is_nil(s.id))),
          members: coalesce(preview.members, type(^[], {:array, :integer})),
          upvote_preview_revision: coalesce(preview.revision, 0),
          upvote_preview_pending:
            (not is_nil(progress.id) and progress.requested > progress.applied) or
              exists(subquery(pending_source))
        }
      )
      |> private_state(viewer)
      |> Repo.all()

    member_ids = rows |> Enum.flat_map(& &1.members) |> Enum.uniq()
    users = users(member_ids)

    Map.new(rows, fn row ->
      members = row.members |> Enum.map(&Map.get(users, &1)) |> Enum.reject(&is_nil/1)
      {row.target_id, row |> Map.delete(:members) |> Map.put(:latest_upvoted_users, members)}
    end)
  end

  defp private_state(query, nil) do
    select_merge(query, %{viewer_has_upvoted: false, published_viewer_has_upvoted: false})
  end

  defp private_state(query, %User{id: id}) do
    fact =
      from(f in ArticleUpvote,
        where: f.article_id == parent_as(:article).id and f.user_id == ^id,
        select: 1
      )

    select_merge(query, [stats: s], %{
      viewer_has_upvoted: exists(subquery(fact)),
      published_viewer_has_upvoted: RoaringBitmap.contains(s.user_ids, ^id)
    })
  end

  @doc "只读取请求维度的成员预览与独立待发布状态。"
  def member_preview(target_type, type, emotion, id) do
    dim = CMS.Interactions.Projection.AsyncFacts.dimension(target_type, type, emotion)

    pending_source =
      from(e in InteractionEvent,
        where:
          e.target_type == ^String.to_existing_atom(target_type) and
            e.type == ^String.to_existing_atom(type) and e.emotion == ^emotion and
            e.stable_target_ref == type(parent_as(:target).id, :string) and e.wakeup_pending,
        select: 1
      )

    preview_query =
      from(t in dim.target_schema,
        as: :target,
        where: t.id == ^id,
        left_join: preview in MemberPreview,
        on:
          field(preview, ^dim.field) == t.id and preview.type == ^type and
            preview.emotion == ^emotion,
        left_join: progress in ConsumerProgress,
        on:
          progress.target_type == ^target_type and progress.target_ref == type(t.id, :string) and
            progress.consumer == "preview" and progress.type == ^type and
            progress.emotion == ^emotion and progress.scope_ref == "stable",
        select: %{
          members: coalesce(preview.members, type(^[], {:array, :integer})),
          preview_revision: coalesce(preview.revision, 0),
          preview_pending:
            (not is_nil(progress.id) and progress.requested > progress.applied) or
              exists(subquery(pending_source))
        }
      )

    rows =
      Repo.all(
        from(p in subquery(preview_query),
          left_join: u in User,
          on: u.id in p.members and is_nil(u.interaction_detached_at),
          select: {p, map(u, [:id, :login, :avatar, :nickname])}
        )
      )

    case rows do
      [] ->
        nil

      [{preview, _user} | _] ->
        people =
          Map.new(
            for {_row, %{id: user_id} = user} <- rows,
                not is_nil(user_id),
                do: {user_id, Embeds.User.normalize(user)}
          )

        members = preview.members |> Enum.map(&Map.get(people, &1)) |> Enum.reject(&is_nil/1)
        preview |> Map.delete(:members) |> Map.put(:latest_users, members)
    end
  end

  @doc "同一 SQL 快照读取 Article 命令所需的当前 Fact 与已发布统计，不加载成员预览。"
  def article_command_rows(id, thread, %User{id: user_id}) do
    dimensions =
      [%{type: "upvote", emotion: "fixed"}, %{type: "collect", emotion: "fixed"}] ++
        Enum.map(
          CMS.Interactions.Config.emotions(),
          &%{type: "emotion", emotion: Atom.to_string(&1)}
        )

    upvote =
      from(f in ArticleUpvote,
        where: f.article_id == parent_as(:target).id and f.user_id == ^user_id,
        select: 1
      )

    collect =
      from(f in ArticleCollect,
        where: f.article_id == parent_as(:target).id and f.user_id == ^user_id,
        select: 1
      )

    emotion =
      from(f in ArticleUserEmotion,
        where:
          f.article_id == parent_as(:target).id and f.user_id == ^user_id and
            f.emotion == parent_as(:dimension).emotion,
        select: 1
      )

    from(a in Article,
      as: :target,
      where: a.id == ^id and a.thread == ^thread,
      cross_join: d in values(dimensions, %{type: :string, emotion: :string}),
      as: :dimension,
      left_join: s in ReactionStats,
      on: s.article_id == a.id and s.type == d.type and s.emotion == d.emotion,
      left_join: fence in StatsPublicationFence,
      on:
        fence.target_type == "article" and fence.target_ref == type(a.id, :string) and
          fence.type == d.type and fence.emotion == d.emotion,
      select: %{
        type: d.type,
        emotion: d.emotion,
        count: coalesce(s.count, 0),
        revision: coalesce(s.revision, 0),
        stats_pending_repair:
          not is_nil(fence.id) and not fence.deleted and
            (fence.repair_required or (fence.latest_revision > 0 and is_nil(s.id))),
        viewer_has_reacted:
          (d.type == "upvote" and exists(subquery(upvote))) or
            (d.type == "collect" and exists(subquery(collect))) or
            (d.type == "emotion" and exists(subquery(emotion))),
        published_viewer_has_reacted: RoaringBitmap.contains(s.user_ids, ^user_id)
      }
    )
    |> Repo.all()
  end

  @doc "按稳定维度批量读取公开投影和当前本人事实。"
  def dimension_states(target_type, type, emotion, ids, viewer) do
    dimension_rows(target_type, type, [emotion], ids, viewer)
    |> Map.new(&{&1.target_id, &1})
  end

  @doc "同一目标类别的表情维度集合在一次查询中读取。"
  def emotion_states(target_type, emotions, ids, viewer) do
    dimension_rows(target_type, "emotion", emotions, ids, viewer)
  end

  defp dimension_rows(_target_type, _type, _emotions, [], _viewer), do: []
  defp dimension_rows(_target_type, _type, [], _ids, _viewer), do: []

  defp dimension_rows(target_type, type, emotions, ids, viewer) do
    dim = CMS.Interactions.Projection.AsyncFacts.dimension(target_type, type, nil)
    dimensions = Enum.map(emotions, &%{emotion: &1})

    pending =
      from(e in InteractionEvent,
        where:
          e.target_type == ^String.to_existing_atom(target_type) and
            e.type == ^String.to_existing_atom(type) and
            e.emotion == parent_as(:dimension).emotion and
            e.stable_target_ref == type(parent_as(:target).id, :string) and e.wakeup_pending,
        select: 1
      )

    query =
      from(a in dim.target_schema,
        as: :target,
        where: a.id in ^ids,
        cross_join: d in values(dimensions, %{emotion: :string}),
        as: :dimension,
        left_join: s in ReactionStats,
        as: :stats,
        on: field(s, ^dim.field) == a.id and s.type == ^type and s.emotion == d.emotion,
        left_join: preview in MemberPreview,
        on:
          field(preview, ^dim.field) == a.id and preview.type == ^type and
            preview.emotion == d.emotion,
        left_join: progress in ConsumerProgress,
        on:
          progress.target_type == ^target_type and progress.target_ref == type(a.id, :string) and
            progress.consumer == "preview" and progress.type == ^type and
            progress.emotion == d.emotion and progress.scope_ref == "stable",
        left_join: fence in StatsPublicationFence,
        on:
          fence.target_type == ^target_type and fence.target_ref == type(a.id, :string) and
            fence.type == ^type and fence.emotion == d.emotion,
        select: %{
          target_id: a.id,
          emotion: d.emotion,
          count: coalesce(s.count, 0),
          revision: coalesce(s.revision, 0),
          stats_pending_repair:
            not is_nil(fence.id) and not fence.deleted and
              (fence.repair_required or (fence.latest_revision > 0 and is_nil(s.id))),
          members: coalesce(preview.members, type(^[], {:array, :integer})),
          preview_revision: coalesce(preview.revision, 0),
          preview_pending:
            (not is_nil(progress.id) and progress.requested > progress.applied) or
              exists(subquery(pending))
        }
      )

    rows = query |> comment_author_state(dim) |> dimension_private(dim, viewer) |> Repo.all()
    people = rows |> Enum.flat_map(& &1.members) |> Enum.uniq() |> users()

    Enum.map(rows, fn row ->
      members = row.members |> Enum.map(&Map.get(people, &1)) |> Enum.reject(&is_nil/1)
      %{row | members: members}
    end)
  end

  defp comment_author_state(query, %{target_type: "comment", type: "upvote"}) do
    from([target: comment, stats: stats] in query,
      join: article in CMS.Model.Article,
      on: article.id == comment.article_id,
      join: author in CMS.Model.Author,
      on: author.id == article.author_id,
      select_merge: %{
        article_author_has_upvoted: RoaringBitmap.contains(stats.user_ids, author.user_id)
      }
    )
  end

  defp comment_author_state(query, _dim), do: query

  defp dimension_private(query, _dim, nil) do
    select_merge(query, %{viewer_has_reacted: false, published_viewer_has_reacted: false})
  end

  defp dimension_private(query, dim, %User{id: id}) do
    fact =
      from(f in dim.fact,
        where: field(f, ^dim.field) == parent_as(:target).id and f.user_id == ^id,
        select: 1
      )

    fact =
      if dim.type == "emotion",
        do: from(f in fact, where: f.emotion == parent_as(:dimension).emotion),
        else: fact

    select_merge(query, [stats: s], %{
      viewer_has_reacted: exists(subquery(fact)),
      published_viewer_has_reacted: RoaringBitmap.contains(s.user_ids, ^id)
    })
  end

  defp users([]), do: %{}

  defp users(ids) do
    Repo.all(
      from(u in User,
        where: u.id in ^ids and is_nil(u.interaction_detached_at),
        select: map(u, [:id, :login, :avatar, :nickname])
      )
    )
    |> Map.new(&{&1.id, Embeds.User.normalize(&1)})
  end
end
