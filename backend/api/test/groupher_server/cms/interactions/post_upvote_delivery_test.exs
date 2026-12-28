defmodule GroupherServer.Test.CMS.Interactions.PostUpvoteDeliveryTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Accounts, Analysis, CMS, Messaging}
  alias Accounts.Model.Achievement
  alias CMS.Articles.{BindingPersist, BindingTrashPersist}
  alias CMS.Interactions.{Consumers, MemberPreviews, Projection.AsyncStats}
  alias CMS.Interactions.Model.{ConsumerTodo, InteractionEvent, NoticeOrigin}
  alias CMS.Model.{Article, ArticlePublic, CommandReceipt, CommunitySubscriber}
  alias CMS.Outbox.InteractionDispatcher

  test "rolling back a local effect leaves its reliable todo pending; replay credits once" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    before = credits(owner)
    event = vote(post, actor)

    assert {event.identity_ref, event.community_ref, event.author_user_ref} ==
             {actor.id, community.id, owner.id}

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert credits(owner) == before

    assert {:error, :interrupted} =
             Repo.transact_result(fn ->
               assert {:ok, _} = Consumers.run(:achievement)
               assert credits(owner) == before + 1
               {:error, :interrupted}
             end)

    assert credits(owner) == before
    assert %{status: :pending} = todo(event, "achievement")
    assert {:ok, _} = Consumers.run(:achievement)
    assert {:ok, []} = Consumers.run(:achievement)
    assert {:ok, _} = Consumers.run(:notification)
    assert {:ok, []} = Consumers.run(:notification)
    assert %{status: :done} = todo(event, "notification")
    assert credits(owner) == before + 1
    refute Repo.get_by(CommunitySubscriber, community_id: community.id, user_id: actor.id)
    site = Repo.get!(CMS.Model.Community, community.id)
    profile = Repo.get!(Accounts.Model.User, actor.id)
    assert site.subscribers_count == 0
    assert site.meta.subscribed_user_ids == []
    assert profile.subscribed_communities_count == 0
    assert is_nil(profile.meta) or profile.meta.subscribed_communities_ids == []

    assert %{actor_id: actor_id, recipient_id: recipient_id, binding_ref: binding_ref} =
             Repo.get!(NoticeOrigin, event.fact_ref)

    assert {actor_id, recipient_id, binding_ref} == {actor.id, owner.id, event.binding_ref}
    assert [%{withdrawn_at: nil}] = notice_facts(owner, event)

    assert {:ok, %{entries: [%{id: display_id, actor_count: 1}]}} =
             Messaging.inbox_page(owner.id, :notification, 10, nil)

    assert {:ok, %{title: title}} = Messaging.inbox_detail(owner.id, to_string(display_id))
    assert title == Repo.get!(ArticlePublic, post.id).title
    refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
  end

  test "an author's own vote credits achievement without a self notice" do
    {_community, post, _, owner} = mock_article(:post)
    before = credits(owner)
    vote(post, owner)
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = Consumers.run(:achievement)
    assert {:ok, _} = Consumers.run(:notification)
    assert credits(owner) == before + 1
    refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
  end

  test "disabling the Post thread after a vote prevents delayed notification" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    event = vote(post, actor)
    dashboard = Repo.get_by!(CMS.Model.CommunityDashboard, community_id: community.id)

    dashboard
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(:enable, Ecto.Changeset.change(dashboard.enable, post: false))
    |> Repo.update!()

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = Consumers.run(:notification)
    assert %{status: :terminated} = todo(event, "notification")
    assert [] = notice_facts(owner, event)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(owner.id, :notification, 10, nil)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(owner.id)
    refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
  end

  test "unsupported threads and missing dashboard do not expose votes or fail unrelated reads" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, first} = db_insert(:user)
    {:ok, second} = db_insert(:user)
    first_event = vote(post, first)
    second_event = vote(post, second)
    first_origin = Repo.get_by!(NoticeOrigin, fact_ref: first_event.fact_ref)
    second_origin = Repo.get_by!(NoticeOrigin, fact_ref: second_event.fact_ref)
    Repo.update!(Ecto.Changeset.change(first_origin, thread: "unsupported"))

    candidates =
      for {id, origin} <- [{1, first_origin}, {2, second_origin}] do
        %{
          notice_id: id,
          occurrence: {"interaction", origin.fact_ref},
          actor_id: origin.actor_id,
          occurred_at: origin.occurred_at,
          scope: {to_string(origin.scope_type), origin.scope_ref},
          group: {to_string(origin.type), to_string(origin.target_type), origin.stable_target_ref}
        }
      end

    read = fn ->
      Repo.transact_result(fn ->
        case CMS.Interactions.InboxAccess.visible(owner.id, candidates) do
          {:ok, visible, proofs} -> {:ok, {visible, proofs}}
          {:error, _} = error -> error
        end
      end)
    end

    assert {:ok, {visible, _proofs}} = read.()
    assert visible == MapSet.new([2])

    dashboard = Repo.get_by!(CMS.Model.CommunityDashboard, community_id: community.id)
    Repo.delete!(dashboard)

    assert {:ok, {visible, _proofs}} = read.()
    assert MapSet.size(visible) == 0
  end

  test "undo before consumption preserves both actions and add-only credit" do
    {_community, post, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    before = credits(author)
    added = vote(post, actor)
    assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())

    assert %{viewer_has_upvoted: false, upvotes_count: 0} =
             CMS.Interactions.viewer_state(post, actor)

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 2
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = MemberPreviews.run()
    assert {:ok, _} = Consumers.run(:analysis)
    assert {:ok, _} = Consumers.run(:achievement)
    assert credits(author) == before + 1

    assert %{upvotes_count: 0, latest_upvoted_users: [], upvote_preview_pending: false} =
             CMS.Interactions.public_state(post)

    assert %{status: :done} = todo(added, "analysis")

    assert 2 ==
             Repo.aggregate(
               from(a in Analysis.Model.InteractionAction, where: a.article_id == ^post.id),
               :count
             )
  end

  test "undo through a hidden or missing binding keeps the global fact and emits no event" do
    {a, public, _, author} = mock_article(:post)
    {:ok, b} = mock_community(author)
    {:ok, actor} = db_insert(:user)
    post = Repo.get!(Article, public.id)
    added = vote(public, actor)
    target = Map.put(public, :community, b)
    assert {:error, _} = CMS.Interactions.undo_upvote(target, actor, Ecto.UUID.generate())

    assert {:ok, _} =
             Repo.transact(fn -> BindingPersist.mirror(post, b, Ecto.UUID.generate()) end)

    assert {:ok, _} = Repo.transact(fn -> BindingTrashPersist.hide(post, b, author) end)

    assert {:error, %{reason: :permission_denied}} =
             CMS.Interactions.undo_upvote(target, actor, Ecto.UUID.generate())

    assert %{viewer_has_upvoted: true} = CMS.Interactions.viewer_state(public, actor)

    refute Repo.exists?(
             from(e in InteractionEvent,
               where: e.stable_target_ref == ^post.id and e.action == :remove
             )
           )

    assert added.community_ref == a.id
  end

  for change <- [:hide, :unmirror] do
    test "withdrawn vote followed by #{change} credits the original owner and never redirects notification" do
      {original, public, _, owner} = mock_article(:post)
      {:ok, mirror} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      post = Repo.get!(Article, public.id)

      assert {:ok, _} =
               Repo.transact(fn -> BindingPersist.mirror(post, mirror, Ecto.UUID.generate()) end)

      target = Map.put(public, :community, mirror)
      before = credits(owner)
      event = vote(target, actor)
      %{scope_ref: original_scope} = Repo.get!(NoticeOrigin, event.fact_ref)
      assert {:ok, _} = CMS.Interactions.undo_upvote(target, actor, Ecto.UUID.generate())
      removed = Repo.get_by!(InteractionEvent, fact_ref: event.fact_ref, action: :remove)

      assert {:ok, _} =
               Repo.transact(fn ->
                 case unquote(change) do
                   :hide -> BindingTrashPersist.hide(post, mirror, owner)
                   :unmirror -> BindingPersist.unmirror(post, mirror, Ecto.UUID.generate())
                 end
               end)

      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count >= 2
      assert {:ok, _} = Consumers.run(:achievement)
      assert {:ok, _} = Consumers.run(:notification)
      assert credits(owner) == before + 1
      assert %{status: :done} = todo(event, "notification")
      assert %{status: :done} = todo(removed, "notification")

      assert %{scope_ref: ^original_scope, recipient_id: recipient, remove_event_id: removed_id} =
               Repo.get!(NoticeOrigin, event.fact_ref)

      assert recipient == owner.id and removed_id == removed.id
      assert [%{scope_ref: ^original_scope, withdrawn_at: withdrawn}] = notice_facts(owner, event)
      assert withdrawn
      assert {:ok, %{entries: []}} = Messaging.inbox_page(owner.id, :notification, 10, nil)
      assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(owner.id)
      refute Repo.get_by(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
      refute Repo.get_by(CommunitySubscriber, community_id: mirror.id, user_id: actor.id)
      refute Repo.get_by(CommunitySubscriber, community_id: original.id, user_id: actor.id)
      assert {:ok, _} = AsyncStats.run()
      assert {:ok, _} = MemberPreviews.run()
      assert %{upvotes_count: 0, latest_upvoted_users: []} = CMS.Interactions.public_state(public)
    end
  end

  defp notice_facts(owner, event) do
    Repo.all(
      from(n in "notice_facts",
        where:
          n.recipient_id == ^owner.id and n.occurrence_type == "interaction" and
            n.occurrence_ref == ^event.fact_ref,
        select: map(n, [:scope_ref, :withdrawn_at])
      ),
      prefix: "messaging"
    )
  end

  defp todo(event, consumer) do
    Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: consumer)
  end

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

    Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
  end
end
