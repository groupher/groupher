defmodule GroupherServer.Test.Mutation.CMS.CommunitySubscriptionTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Messaging, Performance}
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

      assert_projection(conn, community, actor, expected)

      assert %{"viewerHasSubscribed" => false} =
               gq_query(simu_conn(:user, owner), @detail, %{slug: slug})
    end
  end

  test "notification delivery preserves the actor's active subscription and direct notice" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    conn = simu_conn(:user, actor)
    variables = %{community: community.slug, commandId: Ecto.UUID.generate()}
    assert %{"slug" => _} = gq_mutation(conn, S.Community.m(:subscribe_community), variables)
    membership = Repo.get_by!(CommunitySubscriber, community_id: community.id, user_id: actor.id)

    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Consumers.run(:notification)
    assert {:ok, []} = CMS.Interactions.Consumers.run(:notification)

    assert Repo.get!(CommunitySubscriber, membership.id) == membership
    assert_projection(conn, community, actor, true)
    assert Repo.get_by!(Messaging.Model.Notice, article_id: post.id, user_id: owner.id)
  end

  defp assert_projection(conn, community, actor, expected) do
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
      gq_query(conn, S.Community.q(:paged_communities), %{pagi: %{offset: %{page: 1, size: 20}}})

    assert %{"viewerHasSubscribed" => ^expected} =
             Enum.find(list["entries"], &(&1["slug"] == community.slug))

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
