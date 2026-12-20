defmodule GroupherServer.CMS.Interactions.Projection.AsyncRead do
  @moduledoc """
  读取 Post 点赞的公共统计、独立预览及本人当前事实。

      Article -> ReactionStats / MemberPreview -> GraphQL state
      ArticleUpvote -> 当前用户即时状态
  """

  import Ecto.Query
  require GroupherServer.CMS.Model.Interaction.RoaringBitmap

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Model.{Article, ArticleUpvote, Embeds, Interaction.RoaringBitmap}

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    InteractionEvent,
    MemberPreview,
    PublicationFence,
    ReactionStats
  }

  @doc "批量读公开计数、版本与待修复状态，不读取 Bitmap 本体。"
  def counts(ids) do
    from(a in Article,
      where: a.id in ^ids,
      left_join: s in ReactionStats,
      on: s.article_id == a.id and s.type == "upvote" and s.emotion == "fixed",
      left_join: fence in PublicationFence,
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
        left_join: fence in PublicationFence,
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

  defp users([]), do: %{}

  defp users(ids) do
    Repo.all(
      from(u in User, where: u.id in ^ids, select: map(u, [:id, :login, :avatar, :nickname]))
    )
    |> Map.new(&{&1.id, Embeds.User.normalize(&1)})
  end
end
