defmodule GroupherServer.Test.Query.Accounts.InboxDetailTest do
  @moduledoc "站内详情的真实原发生、登录边界及撤权回读。"

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, CMS, Messaging, Performance}
  alias Accounts.Fans.Fact
  alias Accounts.Model.UserFollower
  alias CMS.Outbox.Event
  alias CMS.Communities.Admins.Requests.Commands.Create
  alias CMS.Model.CommunityAdmin
  alias Performance.SqlCapture
  alias Messaging.NotificationSnapshot

  @query """
  query MailboxDetail($id: ID!) {
    mailboxDetail(id: $id) {
      id actor { nickname login avatar } activityAt activityType actorCount read title url requestStatus
    }
  }
  """

  test "只向本人展示原关注者公开资料，取消及重新关注均不能恢复已撤回的原发生" do
    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    ctx = %{owner: owner, actor: actor}
    follow(ctx)
    id = display_id(owner)

    assert %{
             "id" => ^id,
             "actor" => %{"login" => login},
             "actorCount" => 1,
             "read" => false,
             "title" => nil,
             "url" => nil
           } = gq_query(simu_conn(:user, owner), @query, %{id: id})

    assert login == actor.login
    assert {:ok, _} = measure(owner, id, "follow")

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(owner.id, :notification, 10, nil)

    assert {:ok, _} = Messaging.confirm_inbox(owner.id, ref)
    assert {:ok, %{read: true, actor_count: 1}} = Messaging.inbox_detail(owner.id, id)

    for conn <- [simu_conn(:guest), simu_conn(:user, other)] do
      denied(conn, id)
    end

    for invalid <- ["0", "01", "-1", "9223372036854775808", "unknown"] do
      assert {:error, %{reason: :inbox_unavailable}} = Messaging.inbox_detail(owner.id, invalid)
    end

    assert {:ok, _} = Accounts.unfollow_user(actor, owner)
    denied(simu_conn(:user, owner), id)
    follow(ctx)

    assert {:ok, %{actor_count: 1, actor: %{login: ^login}}} =
             Messaging.inbox_detail(owner.id, display_id(owner))
  end

  test "分组中失权的成员不再计数或展示" do
    {:ok, owner} = db_insert(:user)
    {:ok, first} = db_insert(:user)
    {:ok, second} = db_insert(:user)
    follow(%{owner: owner, actor: first})
    follow(%{owner: owner, actor: second})
    id = display_id(owner)
    assert {:ok, %{actor_count: 2}} = Messaging.inbox_detail(owner.id, id)
    assert {:ok, _} = Accounts.unfollow_user(second, owner)
    assert {:ok, %{actor_count: 1, actor: %{login: login}}} = Messaging.inbox_detail(owner.id, id)
    assert login == first.login
    assert {:ok, _} = Accounts.unfollow_user(first, owner)
    denied(simu_conn(:user, owner), id)
  end

  test "超过一批的真实活跃关注与列表一致，末批的可见成员计入人数" do
    {:ok, owner} = db_insert(:user)

    actors =
      for _ <- 1..501 do
        {:ok, actor} = db_insert(:user)
        follow(%{owner: owner, actor: actor})
        actor
      end

    assert {:ok, %{entries: [], pending: true, continuation: cursor}} =
             Messaging.inbox_page(owner.id, :notification, 10, nil)

    assert {:ok, %{entries: [%{id: id, actor_count: 501, read: false}]}} =
             Messaging.inbox_page(owner.id, :notification, 10, cursor)

    assert {:ok, %{id: ^id, actor_count: 501, read: false}} =
             measure(owner, to_string(id), "follow-501")

    assert {:ok, _} = Accounts.unfollow_user(hd(actors), owner)

    assert {:ok, %{id: ^id, actor_count: 500, read: false}} =
             Messaging.inbox_detail(owner.id, to_string(id))
  end

  test "请求仅展示当前状态，错误社区和外部账号拒绝读取" do
    {:ok, owner} = db_insert(:user)
    {:ok, subject} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    lord = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: owner.id)
    lord |> Ecto.Changeset.change(is_lord: true) |> Repo.update!()
    {:ok, request} = Create.execute(community, subject, :invite, %{}, owner, Ecto.UUID.generate())

    fact = %{
      recipient_id: subject.id,
      actor_id: owner.id,
      scope: {:community, community.id},
      source: {:request, :community_admin, request.id, request.revision, :created, :invite},
      proof: :confirmed,
      occurred_at: DateTime.utc_now()
    }

    assert {:ok, [:created]} = Messaging.NotificationStore.create_batch([fact])
    id = display_id(subject)

    assert %{"requestStatus" => "pending", "url" => nil, "title" => nil} =
             gq_query(simu_conn(:user, subject), @query, %{id: id})

    denied(simu_conn(:user, owner), id)

    assert {:ok, [:created]} =
             Messaging.NotificationStore.create_batch([
               %{fact | scope: {:community, community.id + 1}}
             ])

    assert {:ok, [bad, _]} = Messaging.NotificationStore.page(subject.id, 10)
    denied(simu_conn(:user, subject), to_string(bad.id))
  end

  test "首发只返回授权社区的文章地址，作者去敏后原展示失效" do
    {community, article, _, owner} = mock_article(:post)

    event =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    source = %{
      proof: :confirmed,
      occurrence_ref: Ecto.UUID.generate(),
      occurred_at: ~U[2026-12-26 12:00:00.000000Z]
    }

    assert {:ok, :captured} = NotificationSnapshot.persist_publication(event, source)
    id = display_id(owner)
    assert {:ok, %{title: title, url: url}} = measure(owner, id, "publication")
    assert is_binary(title) and title != ""
    assert url =~ ~r{^/[^/]+/post/[0-9]+$}
    lifecycle = CMS.Communities.Lifecycle

    assert {:ok, _} =
             lifecycle.apply_blocker(
               community.slug,
               %{blocker_type: :moderation_suspend, cause_code: "candidate_inbox"},
               operation_ref: Ecto.UUID.generate()
             )

    denied(simu_conn(:user, owner), id)

    assert {:ok, _} =
             lifecycle.release_blocker(community.slug, :moderation_suspend, nil,
               operation_ref: Ecto.UUID.generate()
             )

    assert {:ok, %{title: ^title, url: ^url}} = Messaging.inbox_detail(owner.id, id)
    assert {:ok, 1} = NotificationSnapshot.redact_author(owner.id)
    denied(simu_conn(:user, owner), id)
  end

  defp measure(owner, id, source) do
    {result, data} =
      SqlCapture.capture("inbox-detail", source, fn ->
        Messaging.inbox_detail(owner.id, id)
      end)

    IO.inspect({source, SqlCapture.counts(data.queries), data.elapsedUs, data.unattributed},
      label: "Detail SQL"
    )

    result
  end

  defp display_id(owner) do
    assert {:ok, %{entries: [%{id: id}]}} = Messaging.inbox_page(owner.id, :notification, 10, nil)
    to_string(id)
  end

  defp denied(conn, id) do
    response = conn |> post("/graphql", query: @query, variables: %{id: id}) |> json_response(200)
    assert %{"errors" => [_ | _]} = response
    assert get_in(response, ["data", "mailboxDetail"]) == nil
  end

  defp follow(ctx) do
    assert {:ok, _} = Accounts.follow_user(ctx.actor, ctx.owner)
    row = Repo.get_by!(UserFollower, user_id: ctx.owner.id, follower_id: ctx.actor.id)
    assert {:ok, source} = Fact.capture(:user_followed, row, Ecto.UUID.generate())

    event = %{
      recipient_id: ctx.owner.id,
      actor_id: ctx.actor.id,
      scope: {:none, 0},
      source: {:follow, source.payload.relation_ref},
      proof: :confirmed,
      occurred_at: source.meta.occurred_at
    }

    assert {:ok, {:ok, :created}} =
             Repo.transaction(fn ->
               Messaging.record_follow_fact_in_transaction(event, source.payload)
             end)
  end
end
