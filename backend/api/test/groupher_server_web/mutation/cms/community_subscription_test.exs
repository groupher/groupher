defmodule GroupherServer.Test.Mutation.CMS.CommunitySubscriptionTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Messaging, Performance}
  alias CMS.Communities.Categories.Persist, as: CategoriesPersist
  alias CMS.Interactions.Model.{ConsumerTodo, InteractionEvent}
  alias Messaging.Model.Notice
  alias CMS.Model.{CommandReceipt, CommunitySubscriber}
  alias Performance.SqlCapture

  @detail """
  query($slug: String!) {
    community(slug: $slug) { subscribersCount viewerHasSubscribed }
  }
  """

  test "active subscription and removal replay once and agree across readers" do
    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    filter = category_filter(community)
    conn = simu_conn(:user, actor)

    for {operation, expected} <- [subscribe_community: true, unsubscribe_community: false] do
      variables = %{community: community.slug, commandId: Ecto.UUID.generate()}
      query = S.Community.m(operation)
      call = fn -> gq_mutation(conn, query, variables) end

      assert {%{"slug" => slug}, first} = capture(operation, call)
      assert slug == community.slug
      receipt = Repo.get_by!(CommandReceipt, command_id: variables.commandId)

      assert {%{"slug" => ^slug}, replay} = capture("#{operation}_replay", call)

      assert Repo.get_by!(CommandReceipt, command_id: variables.commandId).confirmation ==
               receipt.confirmation

      verb = if expected, do: "INSERT", else: "DELETE"
      assert Enum.any?(first, &(&1.source == "communities_subscribers" and &1.verb == verb))

      refute Enum.any?(
               replay,
               &(&1.verb in ~w(INSERT UPDATE DELETE) and
                   &1.source in ~w(communities_subscribers communities users))
             )

      assert_projection(conn, community, actor, filter, expected)

      assert %{"viewerHasSubscribed" => false} =
               gq_query(simu_conn(:user, owner), @detail, %{slug: slug})
    end
  end

  test "notification delivery preserves the actor's active subscription and direct notice" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    filter = category_filter(community)
    conn = simu_conn(:user, actor)
    variables = %{community: community.slug, commandId: Ecto.UUID.generate()}
    assert %{"slug" => _} = gq_mutation(conn, S.Community.m(:subscribe_community), variables)
    membership = Repo.get_by!(CommunitySubscriber, community_id: community.id, user_id: actor.id)

    command_id = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, command_id)

    receipt =
      Repo.get_by!(CommandReceipt, initiator_key: to_string(actor.id), command_id: command_id)

    event = Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
    deliver_notification!(event.id)

    assert [{member_id, message_id, actor_id}] = delivered_members(event, owner)
    assert actor_id == actor.id

    assert {:ok, %{entries: [%{id: ^message_id, activity_type: "upvote", actor_count: 1}]}} =
             Messaging.inbox_page(owner.id, :notification, 10, nil)

    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(owner.id)
    refute Repo.get_by(Notice, article_id: post.id, user_id: owner.id, type: :upvote)

    assert {:ok, _} = CMS.Interactions.upvote(post, actor, command_id)
    assert {:ok, _} = CMS.Interactions.Consumers.run(:notification)
    assert delivered_members(event, owner) == [{member_id, message_id, actor.id}]

    assert {:ok, %{entries: [%{id: ^message_id, actor_count: 1}]}} =
             Messaging.inbox_page(owner.id, :notification, 10, nil)

    assert Repo.get!(CommunitySubscriber, membership.id) == membership
    assert_projection(conn, community, actor, filter, true)
  end

  defp delivered_members(event, recipient) do
    Repo.all(
      from(n in "notice_facts",
        join: m in "message_members",
        on: m.notice_id == n.id and m.recipient_id == n.recipient_id,
        where: n.recipient_id == ^recipient.id and n.occurrence_type == "interaction",
        where: n.occurrence_ref == ^event.fact_ref and is_nil(n.withdrawn_at),
        where: m.active and m.visible,
        select: {m.id, m.message_id, m.actor_id}
      ),
      prefix: "messaging"
    )
  end

  # 只推进到本次点赞的通知完成，避免依赖首批容量或等待整条队列清空。
  defp deliver_notification!(event_id, remaining \\ 20)

  defp deliver_notification!(event_id, 0) do
    flunk("notification #{event_id} exceeded 20 batches")
  end

  defp deliver_notification!(event_id, remaining) do
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Consumers.run(:notification)

    case Repo.get_by(ConsumerTodo, event_id: event_id, consumer: "notification") do
      %{status: :done} ->
        :ok

      %{status: status} when status in [:failed, :terminated] ->
        flunk("notification #{event_id} ended with #{status}")

      _ ->
        deliver_notification!(event_id, remaining - 1)
    end
  end

  defp category_filter(community) do
    {:ok, category} = db_insert(:category)
    assert {:ok, _} = CategoriesPersist.set_category(community, category)
    %{category: category.slug}
  end

  defp assert_projection(conn, community, actor, filter, expected) do
    count = if expected, do: 1, else: 0

    assert Repo.exists?(
             from(s in CommunitySubscriber,
               where: s.user_id == ^actor.id and s.community_id == ^community.id
             )
           ) == expected

    current = Repo.get!(Community, community.id)
    user = Repo.get!(User, actor.id)
    assert current.subscribers_count == count
    assert actor.id in current.meta.subscribed_user_ids == expected
    assert user.subscribed_communities_count == count
    assert community.id in user.meta.subscribed_communities_ids == expected

    assert %{"subscribersCount" => ^count, "viewerHasSubscribed" => ^expected} =
             gq_query(conn, @detail, %{slug: community.slug})

    list =
      gq_query(conn, S.Community.q(:paged_communities), %{
        filter: filter,
        pagi: %{offset: %{page: 1, size: 1}}
      })

    assert [%{"slug" => slug, "viewerHasSubscribed" => ^expected}] = list["entries"]
    assert slug == community.slug

    page =
      gq_query(conn, S.Community.q(:paged_community_subscribers), %{community: community.slug})

    assert Enum.any?(page["entries"], &(&1["login"] == actor.login)) == expected
  end

  defp capture(operation, call) do
    {result, sample} =
      SqlCapture.capture("subs-s0", to_string(operation), fn ->
        %{"data" => call.()}
      end)

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      IO.inspect({operation, sample.elapsedUs, SqlCapture.counts(sample.queries)},
        label: "Subs S0"
      )
    end

    assert sample.status == "collected"
    {result["data"], sample.queries}
  end
end
