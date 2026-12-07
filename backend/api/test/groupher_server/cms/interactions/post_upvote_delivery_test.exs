defmodule GroupherServer.Test.CMS.Interactions.PostUpvoteDeliveryTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, Analysis, CMS, Messaging}
  alias Accounts.Model.Achievement
  alias CMS.Articles.{BindingPersist, BindingTrashPersist}
  alias CMS.Interactions.{Effects, MemberPreviews, Model.MemberPreviewBatch, PostUpvoteDelivery}
  alias CMS.Model.{Article, ArticlePublic, CommandReceipt, CommunitySubscriber, PostReactionInfo}
  alias CMS.Outbox.{Event, Workflow.Interaction}

  test "rolling back local effects leaves the whole projection pending and replay credits it once" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    before_count = credits(owner)
    event = vote(post, actor)
    pending = where(Effects.pending_post_upvotes(), [e], e.id == ^event.id)
    assert Repo.exists?(pending)

    assert %{
             "actor_id" => actor_id,
             "community_id" => community_id,
             "author_user_id" => owner_id,
             "operation" => "add"
           } = event.data

    assert {actor_id, community_id, owner_id} == {actor.id, community.id, owner.id}
    assert credits(owner) == before_count
    refute Repo.get_by(MemberPreviewBatch, article_id: post.id, type: :upvote)

    assert {:error, :interrupted} =
             Repo.transact(fn ->
               assert {:ok, :applied} = PostUpvoteDelivery.project(event)
               assert credits(owner) == before_count + 1
               {:error, :interrupted}
             end)

    assert Repo.exists?(pending)
    refute Repo.get_by(MemberPreviewBatch, article_id: post.id, type: :upvote)
    assert credits(owner) == before_count

    # The process can also stop after local commit and before Outbox completion.
    assert {:ok, :applied} = PostUpvoteDelivery.project(event)
    refute Repo.exists?(pending)
    first = Repo.get_by!(MemberPreviewBatch, article_id: post.id, type: :upvote)
    assert {:ok, :already_applied} = PostUpvoteDelivery.project(event)
    assert {:ok, :pass} = Interaction.perform(job(event))
    assert {:ok, :pass} = Interaction.perform(job(event))
    assert Repo.get!(Event, event.id).status == :done

    assert Repo.get_by!(MemberPreviewBatch, article_id: post.id, type: :upvote).batch_id ==
             first.batch_id

    assert credits(owner) == before_count + 1
    assert Repo.get_by(CommunitySubscriber, community_id: community.id, user_id: actor.id)
    public = Repo.get_by!(ArticlePublic, article_id: post.id)
    notice = Repo.get_by!(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
    assert notice.title == public.title
  end

  test "an author's own vote credits the achievement and completes without a self notification" do
    {_community, post, _, owner} = mock_article(:post)
    before_count = credits(owner)
    event = vote(post, owner)
    assert {:ok, :pass} = Interaction.perform(job(event))
    done = Repo.get!(Event, event.id)
    assert done.status == :done
    assert done.projections_applied_at
    assert credits(owner) == before_count + 1
  end

  test "disabling the Post thread after a vote skips the notice and completes delivery" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    event = vote(post, actor)
    dashboard = Repo.get_by!(CMS.Model.CommunityDashboard, community_id: community.id)

    dashboard
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(:enable, Ecto.Changeset.change(dashboard.enable, post: false))
    |> Repo.update!()

    assert {:ok, :pass} = Interaction.perform(job(event))
    assert Repo.get!(Event, event.id).status == :done
    refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
  end

  test "undo preserves the Post history and out-of-order delivery reads the final vote set" do
    {community, post, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    before_count = credits(author)
    added = vote(post, actor)
    undo_command = Ecto.UUID.generate()

    assert {:ok, %{reaction_outcome: :changed}} =
             CMS.Interactions.undo_upvote(post, actor, undo_command)

    receipt =
      Repo.get_by!(CommandReceipt, initiator_key: to_string(actor.id), command_id: undo_command)

    removed = Repo.get_by!(Event, operation_ref: receipt.operation_ref)
    assert removed.event == "interaction.post_upvote_removed"
    assert removed.data["operation"] == "remove"
    assert removed.wakeup_pending
    assert Repo.exists?(where(Effects.pending_post_upvotes(), [e], e.id == ^removed.id))

    assert %{viewer_has_upvoted: false, interaction_revision: 2} =
             CMS.Interactions.Projection.viewer_state(post, actor)

    metrics =
      from(m in Analysis.Model.MetricEvent,
        where: m.article_id == ^post.id,
        order_by: m.interaction_revision,
        select: {m.metric, m.fact_id, m.total_after, m.interaction_revision, m.community_id}
      )

    assert [{:upvote_added, fact_id, 1, 1, site}, {:upvote_removed, fact_id, 0, 2, site}] =
             Repo.all(metrics)

    assert site == community.id
    assert fact_id != nil

    assert {:ok, %{reaction_outcome: :changed}} =
             CMS.Interactions.undo_upvote(post, actor, undo_command)

    assert {:ok, %{reaction_outcome: :unchanged}} =
             CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())

    assert Repo.aggregate(metrics |> exclude(:select) |> exclude(:order_by), :count) == 2

    assert Repo.aggregate(
             from(e in Event,
               where: e.resource_id == ^post.id and e.event == "interaction.post_upvote_removed"
             ),
             :count
           ) == 1

    assert {:error, %{reason: :interaction_target_invalid}} =
             Effects.validate_post_upvote(%{
               removed
               | data: Map.put(removed.data, "operation", "add")
             })

    assert {:ok, :pass} = Interaction.perform(job(removed))
    assert {:ok, :pass} = Interaction.perform(job(removed))
    assert credits(author) == before_count
    refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: author.id)
    assert {:ok, :pass} = Interaction.perform(job(added))
    assert {:ok, :pass} = Interaction.perform(job(added))
    assert credits(author) == before_count + 1
    refute Repo.exists?(where(Effects.pending_post_upvotes(), [e], e.resource_id == ^post.id))
    pending = Repo.get_by!(MemberPreviewBatch, article_id: post.id, type: :upvote)
    Repo.update!(Ecto.Changeset.change(pending, available_at: DateTime.utc_now()))
    assert {:ok, _} = MemberPreviews.refresh(pending.batch_id)

    assert {0, []} =
             Repo.one!(
               from(r in PostReactionInfo,
                 where: r.article_id == ^post.id,
                 select: {r.upvotes_count, r.latest_upvoted_users}
               )
             )
  end

  test "undo through a hidden or missing binding keeps the global vote and emits no removal" do
    {a, public, _, author} = mock_article(:post)
    {:ok, b} = mock_community(author)
    {:ok, actor} = db_insert(:user)
    post = Repo.get!(Article, public.id)
    added = vote(public, actor)
    target = Map.put(public, :community, b)
    assert {:error, _} = CMS.Interactions.undo_upvote(target, actor, Ecto.UUID.generate())
    assert {:ok, _} = Repo.transact(fn -> BindingPersist.mirror(post, b) end)
    assert {:ok, _} = Repo.transact(fn -> BindingTrashPersist.hide(post, b, author) end)

    assert {:error, %{reason: :permission_denied}} =
             CMS.Interactions.undo_upvote(target, actor, Ecto.UUID.generate())

    assert %{viewer_has_upvoted: true, interaction_revision: 1} =
             CMS.Interactions.Projection.viewer_state(public, actor)

    assert Repo.aggregate(
             from(e in Event,
               where: e.resource_id == ^post.id and e.event == "interaction.post_upvote_removed"
             ),
             :count
           ) == 0

    assert Repo.get!(Event, added.id).data["community_id"] == a.id
  end

  for change <- [:hide, :unmirror] do
    test "withdrawn vote followed by #{change} credits the original owner and never redirects the notification" do
      {original, public, _, owner} = mock_article(:post)
      {:ok, mirror} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      post = Repo.get!(Article, public.id)
      assert {:ok, _} = Repo.transact(fn -> BindingPersist.mirror(post, mirror) end)
      target = Map.put(public, :community, mirror)
      before_count = credits(owner)
      event = vote(target, actor)
      assert {:ok, _} = CMS.Interactions.undo_upvote(target, actor, Ecto.UUID.generate())

      assert {:ok, _} =
               Repo.transact(fn ->
                 case unquote(change) do
                   :hide -> BindingTrashPersist.hide(post, mirror, owner)
                   :unmirror -> BindingPersist.unmirror(post, mirror)
                 end
               end)

      assert {:ok, :pass} = Interaction.perform(job(event))
      assert credits(owner) == before_count + 1
      assert Repo.get!(Event, event.id).status == :done
      refute Repo.get_by(CommunitySubscriber, community_id: mirror.id, user_id: actor.id)
      refute Repo.get_by(CommunitySubscriber, community_id: original.id, user_id: actor.id)
      batch = Repo.get_by!(MemberPreviewBatch, article_id: post.id, type: :upvote)
      Repo.update!(Ecto.Changeset.change(batch, available_at: DateTime.utc_now()))
      assert {:ok, _} = MemberPreviews.refresh(batch.batch_id)

      assert {0, []} =
               Repo.one!(
                 from(r in PostReactionInfo,
                   where: r.article_id == ^post.id,
                   select: {r.upvotes_count, r.latest_upvoted_users}
                 )
               )
    end
  end

  defp job(event), do: %Oban.Job{args: %{"event_id" => event.id}, attempt: 1, max_attempts: 8}

  defp credits(owner) do
    Repo.one(
      from(a in Achievement, where: a.user_id == ^owner.id, select: a.articles_upvotes_count)
    ) || 0
  end

  defp vote(post, actor) do
    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, command)

    receipt =
      Repo.get_by!(CommandReceipt, initiator_key: to_string(actor.id), command_id: command)

    Repo.get_by!(Event,
      event: "interaction.post_upvote_added",
      operation_ref: receipt.operation_ref
    )
  end
end
