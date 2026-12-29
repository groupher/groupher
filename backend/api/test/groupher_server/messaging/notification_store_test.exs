defmodule GroupherServer.Test.Messaging.NotificationStoreTest do
  @moduledoc "MSG2.1 已确认事实的隔离写入和回读。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging}
  alias Accounts.Fans.Fact
  alias Accounts.Model.UserFollower
  alias CMS.Articles.CoAuthors.Commands.CreateRequest
  alias CMS.Communities.Admins.Requests.Commands.{Create, Expire}
  alias CMS.Model.{Article, ArticleBinding, CommunityAdmin}
  alias CMS.Outbox.Event

  alias Messaging.{
    NotificationRead,
    NotificationRequest,
    NotificationScan,
    NotificationStore,
    NotificationWait
  }

  @prefix "messaging"
  @time ~U[2026-12-26 12:00:00.000000Z]

  defp article_uuid(index), do: Ecto.UUID.load!(<<index::128>>)

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user)
    {:ok, other} = db_insert(:user)

    %{
      event: %{
        recipient_id: owner.id,
        proof: :confirmed,
        actor_id: actor.id,
        scope: {:none, 0},
        source: {:follow, 42},
        occurred_at: @time
      },
      other: other.id
    }
  end

  test "按原互动发生批量终止，先撤后的新动作独立入组", %{event: event, other: other} do
    target = Ecto.UUID.generate()

    first = %{
      event
      | scope: {:binding, 3},
        source: {:upvote, "article_upvote/1", :article, target}
    }

    second = %{first | source: {:upvote, "article_upvote/2", :article, target}}

    additional = %{
      second
      | actor_id: other,
        source: {:upvote, "article_upvote/3", :article, target}
    }

    withdrawn = %{first | proof: :withdrawn}

    assert {:ok, :delivered} =
             Repo.transact_result(fn ->
               NotificationStore.interaction_batch([first, withdrawn, second, additional])
             end)

    assert {:ok, [%{actor_count: 2, unread: true}]} =
             NotificationStore.page(event.recipient_id, 10)

    assert {:ok, %{notification: 1}} = NotificationRead.summary(event.recipient_id)

    assert {:ok, :delivered} =
             Repo.transact_result(fn ->
               NotificationStore.interaction_batch([withdrawn, first, second])
             end)

    assert {:ok, [%{actor_count: 2}]} = NotificationStore.page(event.recipient_id, 10)

    assert {:ok, :delivered} =
             Repo.transact_result(fn ->
               NotificationStore.interaction_batch([
                 %{additional | proof: :withdrawn},
                 %{second | proof: :withdrawn}
               ])
             end)

    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(event.recipient_id)
  end

  test "互动身份退出清除原参与者与扫描引用，其他组员保留", %{event: event, other: other} do
    target = Ecto.UUID.generate()
    first = %{event | scope: {:binding, 17}, source: {:upvote, "u1", :article, target}}
    next = %{first | actor_id: other, source: {:upvote, "u2", :article, target}}
    recipient = event.recipient_id
    actor = event.actor_id
    assert {:ok, [:created, :created]} = NotificationStore.create_batch([first, next])

    authorize = fn ids ->
      {:ok, revision, _} = Messaging.NotificationAccess.authorize(recipient, [])
      {:ok, revision, MapSet.new(ids)}
    end

    assert {:ok, 1, _} = authorize.([])

    assert {:ok, %{entries: [%{read_ref: ref, actor_count: 2}]}} =
             NotificationScan.page(recipient, "notification", 1, 10, 10, nil, authorize)

    assert {:error, :probe} =
             Repo.transact_result(fn ->
               assert {:ok, :pass} = Accounts.retire_interaction_identity(actor)
               assert {:ok, 2, _} = authorize.([])
               {:error, :probe}
             end)

    assert {:ok, 1, _} = authorize.([])
    assert {:ok, :pass} = Accounts.retire_interaction_identity(actor)
    assert {:ok, :pass} = Accounts.retire_interaction_identity(actor)
    assert {:ok, 2, _} = authorize.([])
    assert {:error, :unavailable} = NotificationRead.confirm(recipient, ref, authorize)
    assert {:ok, [%{actor_count: 1, unread: true}]} = NotificationStore.page(recipient, 10)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(recipient)
    assert {:error, :interaction_actor_unavailable} = NotificationStore.create_batch([first])

    assert {:error, :interaction_actor_unavailable} =
             NotificationStore.create_batch([
               %{first | source: {:upvote, "u3", :article, target}}
             ])

    assert {nil, false, false} ==
             Repo.one!(
               from(m in "message_members",
                 join: n in "notice_facts",
                 on: n.id == m.notice_id,
                 where: n.recipient_id == ^recipient and n.occurrence_ref == "u1",
                 select: {m.actor_id, m.active, m.visible}
               ),
               prefix: "messaging"
             )

    assert {:ok, :pass} = Accounts.retire_interaction_identity(other)
    assert {:ok, []} = NotificationStore.page(recipient, 10)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(recipient)
  end

  test "文章 UUID 与父评论 ID 分组独立，读取原目标并按各组上界确认", %{event: event} do
    {_, post, _, _} = mock_article(:post)
    owner = event.recipient_id
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {2, 2}, email: nil}

    fact = fn id, role, target ->
      %{
        event
        | scope: {:binding, 1},
          source: {:comment, id, role, target, %{{role, "direct-#{id}"} => proof}}
      }
    end

    first = fact.(1, :comment, post.id)
    second = fact.(2, :comment, post.id)
    reply = fact.(3, :reply, 1)

    assert {:ok, [:created, :created, :created]} =
             NotificationStore.create_batch([first, second, reply])

    assert {:ok, [:replayed]} = NotificationStore.create_batch([first])

    for invalid <- [
          fact.(4, :comment, 1),
          fact.(4, :comment, String.upcase(post.id)),
          fact.(4, :reply, post.id),
          fact.(4, :reply, "1"),
          fact.(4, :reply, 0)
        ] do
      assert {:error, :invalid_fact} = NotificationStore.create_batch([invalid])
    end

    assert {:error, :identity_conflict} =
             NotificationStore.create_batch([fact.(1, :comment, Ecto.UUID.generate())])

    assert {:ok, %{entries: entries}} =
             NotificationRead.page(owner, "notification", 10, nil, 1, &access/1)

    by_group = Map.new(entries, &{&1.group_type, &1})
    assert %{target_ref: article, read_ref: ref} = by_group["comment"]
    assert article == post.id
    assert %{target_ref: "1", unread: true} = by_group["reply"]
    assert {:ok, 1} = NotificationRead.confirm(owner, ref, &access/1)
    assert {:ok, 0} = NotificationRead.confirm(owner, ref, &access/1)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(owner)

    assert {:ok, displays} = NotificationStore.page(owner, 10)
    assert Map.new(displays, &{&1.target_ref, &1.unread}) == %{"1" => true, article => false}
  end

  test "首发按名单逐人认领，系统过期与请求修订独立展示", %{event: event, other: other} do
    first = %{event | source: {:publication, Ecto.UUID.generate()}, scope: {:community, 1}}
    second = %{first | recipient_id: other}
    ref = Ecto.UUID.generate()
    request = %{first | source: {:request, :community_admin, ref, 1, :created, :invite}}

    expired = %{
      request
      | actor_id: nil,
        source: {:request, :community_admin, ref, 2, :expired, :result}
    }

    assert {:ok, [:created, :created, :created, :created, :replayed]} =
             NotificationStore.create_batch([first, second, request, expired, first])

    assert {:ok, [%{shape: "single"}, %{shape: "single"}, %{shape: "single"}] = rows} =
             NotificationStore.page(event.recipient_id, 10)

    assert {:ok, [%{notice_id: id}]} = NotificationStore.page(other, 10)
    refute id in Enum.map(rows, & &1.notice_id)
    assert unread(event.recipient_id) == 3
    assert unread(other) == 1
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{first | proof: :withdrawn})
    assert {:ok, [:withdrawn]} = NotificationStore.create_batch([first])
    assert unread(event.recipient_id) == 2
    assert unread(other) == 1

    refute Repo.exists?(from(n in "notices", where: n.user_id == ^event.recipient_id),
             prefix: @prefix
           )
  end

  test "先撤后建、跨日重放及旧关系撤销不会污染新组", %{event: event} do
    owner = event.recipient_id
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{event | proof: :withdrawn})
    newer = %{event | source: {:follow, 43}, occurred_at: DateTime.add(@time, 1, :day)}
    late = %{event | source: {:follow, 44}}

    assert {:ok, [:withdrawn, :created, :created, :replayed]} =
             NotificationStore.create_batch([event, newer, late, newer])

    assert {:ok, [%{id: id, activity_at: time, shape: "group"}]} =
             NotificationStore.page(owner, 10)

    assert DateTime.compare(time, newer.occurred_at) == :eq
    assert unread(owner) == 1
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{newer | proof: :withdrawn})
    assert {:ok, [%{id: ^id, activity_at: @time}]} = NotificationStore.page(owner, 10)
    assert {:ok, :replayed} = NotificationStore.withdraw(%{newer | proof: :withdrawn})
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{late | proof: :withdrawn})
    assert {:ok, []} = NotificationStore.page(owner, 10)
    assert unread(owner) == 0

    assert {:ok, [:created, :withdrawn]} =
             NotificationStore.create_batch([%{event | source: {:follow, 45}}, late])

    assert {:ok, [%{id: next}]} = NotificationStore.page(owner, 10)
    refute next == id
    assert unread(owner) == 1
  end

  test "点赞和收藏按真实资源分组，旧发生撤销不影响同目标新发生", %{event: event} do
    {_, post, _, _} = mock_article(:post)

    first = %{
      event
      | scope: {:binding, 1},
        source: {:upvote, "article_upvote/1", :article, post.id}
    }

    next = %{first | source: {:upvote, "article_upvote/2", :article, post.id}}
    comment = %{first | source: {:upvote, "comment_upvote/1", :comment, 1}}
    collect = %{first | source: {:collect, "article_collect/1", :article, post.id}}

    assert {:ok, [:created, :created, :created, :created]} =
             NotificationStore.create_batch([first, next, comment, collect])

    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{first | proof: :withdrawn})
    assert {:ok, [:withdrawn, :replayed]} = NotificationStore.create_batch([first, next])
    assert {:ok, rows} = NotificationStore.page(event.recipient_id, 10)
    targets = Enum.map(rows, &{&1.group_type, &1.target_ref})

    assert Enum.sort(targets) ==
             Enum.sort([{"upvote", post.id}, {"upvote", "1"}, {"collect", post.id}])

    for target <- [{:article, 1}, {:comment, post.id}, {:article, String.upcase(post.id)}] do
      {type, id} = target

      assert {:error, :invalid_fact} =
               NotificationStore.create_batch([%{first | source: {:upvote, "invalid", type, id}}])
    end
  end

  test "互动按逻辑范围和类型隔离，缺证整批拒绝", %{event: event} do
    first = %{event | scope: {:binding, 11}, source: {:upvote, "a1", :article, article_uuid(1)}}
    second = %{first | scope: {:binding, 12}}
    third = %{first | source: {:collect, "b1", :article, article_uuid(1)}}

    assert {:error, :invalid_fact} =
             NotificationStore.create_batch([first, Map.delete(second, :proof)])

    assert {:error, :invalid_fact} = NotificationStore.withdraw(first)

    assert {:error, :identity_conflict} =
             NotificationStore.create_batch([
               first,
               %{first | source: {:collect, "a1", :article, article_uuid(2)}}
             ])

    assert {:error, :invalid_fact} =
             NotificationStore.create_batch([first, %{second | scope: {:binding, 0}}])

    assert {:error, :missing_recipient} =
             NotificationStore.create_batch([
               first,
               %{second | recipient_id: 9_223_372_036_854_775_807}
             ])

    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10)

    assert {:ok, [:created, :created, :created]} =
             NotificationStore.create_batch([first, second, third])

    assert {:ok, rows} = NotificationStore.page(event.recipient_id, 10)
    assert Enum.sort(Enum.map(rows, & &1.group_type)) == ["collect", "upvote", "upvote"]

    assert unread(event.recipient_id) == 3
  end

  test "请求生命周期独立，详情逐次复验当前资格", %{event: event, other: other} do
    ref = Ecto.UUID.generate()

    request = %{
      event
      | scope: {:binding, 1},
        source: {:request, :article_co_author, ref, 1, :created, :apply}
    }

    decided = %{request | source: {:request, :article_co_author, ref, 2, :decided, :result}}
    cancelled = %{request | source: {:request, :article_co_author, ref, 2, :cancelled, :result}}

    assert {:ok, [:created, :created, :created]} =
             NotificationStore.create_batch([request, decided, cancelled])

    assert {:ok, rows} = NotificationStore.page(event.recipient_id, 10)
    assert length(rows) == 3

    authorize = fn owner, data ->
      if owner == event.recipient_id, do: {:ok, data}, else: {:error, :denied}
    end

    assert {:ok, %{action: "apply", id: ^ref}} =
             NotificationStore.request_detail(event.recipient_id, List.last(rows).id, authorize)

    assert {:error, :unavailable} =
             NotificationStore.request_detail(event.recipient_id, List.last(rows).id, fn _, _ ->
               {:error, :denied}
             end)

    assert {:error, :unavailable} =
             NotificationStore.request_detail(other, List.last(rows).id, authorize)
  end

  test "同一发生多依据只占一个成员，真实新回复追加代次", %{event: event} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    evidence = %{{:reply, "r1"} => proof, {:subscription, "s1"} => proof}
    reply = %{event | scope: {:binding, 1}, source: {:comment, 1, :reply, 9, evidence}}
    next = %{reply | source: {:comment, 2, :reply, 9, %{{:reply, "r2"} => proof}}}
    first = %{reply | source: {:comment, 1, :reply, 9, %{{:reply, "r1"} => proof}}}
    assert {:ok, [:created, :replayed]} = NotificationStore.create_batch([first, first])
    assert {:ok, [:created, :replayed]} = NotificationStore.create_batch([next, reply])
    assert {:ok, [%{id: id}]} = NotificationStore.page(event.recipient_id, 10)
    assert unread(event.recipient_id) == 1

    assert [1, 2] ==
             Repo.all(
               from(m in "message_members",
                 where: m.message_id == ^id,
                 order_by: m.generation,
                 select: m.generation
               ),
               prefix: @prefix
             )

    assert 3 ==
             Repo.aggregate(
               from(r in "notice_reasons",
                 join: m in "message_members",
                 on: m.notice_id == r.notice_id,
                 where: m.message_id == ^id
               ),
               :count,
               prefix: @prefix
             )

    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{first | proof: :withdrawn})
    assert {:ok, [:withdrawn]} = NotificationStore.create_batch([reply])
    assert unread(event.recipient_id) == 1
  end

  test "真实社区请求按当前身份查详情，过期名单和错误社区均拒绝", %{event: event, other: other} do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    lord = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: owner.id)
    lord |> Ecto.Changeset.change(is_lord: true) |> Repo.update!()
    subject = Repo.get!(GroupherServer.Accounts.Model.User, event.recipient_id)
    {:ok, request} = Create.execute(community, subject, :invite, %{}, owner, Ecto.UUID.generate())

    fact = %{
      event
      | actor_id: owner.id,
        scope: {:community, community.id},
        source: {:request, :community_admin, request.id, request.revision, :created, :invite}
    }

    wrong = %{fact | scope: {:community, community.id + 1}}

    assert {:ok, [:created, :created, :created]} =
             NotificationStore.create_batch([fact, wrong, %{fact | recipient_id: other}])

    assert {:ok, [bad, good]} = NotificationStore.page(subject.id, 10)
    assert {:ok, %{id: id}} = NotificationRequest.detail(subject.id, good.id)
    assert id == request.id
    assert {:error, :unavailable} = NotificationRequest.detail(subject.id, bad.id)
    assert {:ok, [outside]} = NotificationStore.page(other, 10)
    assert {:error, :unavailable} = NotificationRequest.detail(other, outside.id)

    assert {:ok, [:created]} = NotificationStore.create_batch([%{fact | recipient_id: owner.id}])
    assert {:ok, [creator]} = NotificationStore.page(owner.id, 10)
    Repo.update!(Ecto.Changeset.change(lord, user_id: other))
    successor = Repo.get!(GroupherServer.Accounts.Model.User, other)
    assert {:ok, false} = CMS.Communities.Admins.management_allowed(community.ref, owner)
    assert {:ok, true} = CMS.Communities.Admins.management_allowed(community.ref, successor)
    assert {:ok, %{id: ^id}} = CMS.community_admin_request_detail(request.id, community.id, owner)

    assert {:ok, %{id: ^id}} =
             CMS.community_admin_request_detail(request.id, community.id, successor)

    assert {:error, :unavailable} = NotificationRequest.detail(owner.id, creator.id)
    assert {:error, :unavailable} = NotificationRequest.detail(other, outside.id)
    assert {:error, :unavailable} = NotificationRequest.detail(other, creator.id)
  end

  test "共同作者真实请求以原文章为准，拒绝未证明的 Binding 和非参与人", %{event: event, other: other} do
    {community, post, _, owner} = mock_article(:post)
    article = Repo.get!(Article, post.id)
    subject = Repo.get!(GroupherServer.Accounts.Model.User, event.recipient_id)

    {:ok, request} =
      CreateRequest.execute(
        article,
        subject,
        :invite,
        %{"article.read_draft" => true},
        owner,
        Ecto.UUID.generate()
      )

    intent = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:ok, [fact]} = NotificationRequest.capture(intent)
    assert fact.scope == {:shared, 0}

    assert {:ok, [:created, :created, :created]} =
             NotificationStore.create_batch([
               Map.put(fact, :proof, :confirmed),
               Map.merge(fact, %{scope: {:binding, 11}, proof: :confirmed}),
               Map.merge(fact, %{recipient_id: other, proof: :confirmed})
             ])

    assert {:ok, [unproven, valid]} = NotificationStore.page(subject.id, 10)
    assert {:ok, %{id: id}} = NotificationRequest.detail(subject.id, valid.id)
    assert id == request.id
    assert {:error, :unavailable} = NotificationRequest.detail(subject.id, unproven.id)
    assert {:ok, [outside]} = NotificationStore.page(other, 10)
    assert {:error, :unavailable} = NotificationRequest.detail(other, outside.id)
    Repo.delete!(Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id))
    assert {:error, :unavailable} = NotificationRequest.detail(subject.id, valid.id)
  end

  test "系统过期使用实际事件，不合成真人操作方" do
    {:ok, owner} = db_insert(:user)
    {:ok, subject} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    lord = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: owner.id)
    lord |> Ecto.Changeset.change(is_lord: true) |> Repo.update!()

    {:ok, request} =
      Create.execute(community, subject, :apply, %{}, subject, Ecto.UUID.generate())

    now = DateTime.utc_now(:second)
    request |> Ecto.Changeset.change(expires_at: DateTime.add(now, -1)) |> Repo.update!()
    assert {:ok, _} = Expire.execute(request.id, now)

    intents =
      Repo.all(
        from(e in Event,
          where: e.resource_id == ^request.id and e.data["event_type"] == "expired"
        )
      )

    facts =
      Enum.map(intents, fn intent ->
        assert {:ok, [%{actor_id: nil} = fact]} = NotificationRequest.capture(intent)
        Map.put(fact, :proof, :confirmed)
      end)

    assert Enum.sort(Enum.map(facts, & &1.recipient_id)) == Enum.sort([subject.id, owner.id])
    assert {:ok, [:created, :created]} = NotificationStore.create_batch(facts)
    assert {:ok, [:replayed, :replayed]} = NotificationStore.create_batch(facts)
  end

  test "四次跨日回复的全部到达顺序都只形成一个未读组", %{event: event} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    times = [0, 13, 26, 39]

    orders =
      for a <- times,
          b <- times -- [a],
          c <- times -- [a, b],
          d <- times -- [a, b, c],
          do: [a, b, c, d]

    assert length(orders) == 24

    facts =
      for {order, scope} <- Enum.with_index(orders, 1), hour <- order do
        id = hour + 1
        evidence = %{{:reply, "r#{id}"} => proof}

        %{
          event
          | scope: {:binding, scope},
            source: {:comment, id, :reply, 8, evidence},
            occurred_at: DateTime.add(@time, hour, :hour)
        }
      end

    assert {:ok, results} = NotificationStore.create_batch(facts)
    assert results == List.duplicate(:created, 96)
    assert {:ok, rows} = NotificationStore.page(event.recipient_id, 100)
    assert length(rows) == 24
    latest = DateTime.add(@time, 39, :hour)

    assert Enum.all?(
             rows,
             &(&1.actor_count == 1 and &1.unread and
                 DateTime.compare(&1.activity_at, latest) == :eq)
           )

    assert unread(event.recipient_id) == 24
    assert {:ok, replays} = NotificationStore.create_batch(Enum.reverse(facts))
    assert replays == List.duplicate(:replayed, 96)
    assert unread(event.recipient_id) == 24
    assert {:ok, ^rows} = NotificationStore.page(event.recipient_id, 100)
  end

  test "部分撤销订阅保留已读互动，重放不恢复撤销依据", %{event: event} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    evidence = %{{:reply, "r1"} => proof, {:subscription, "s1"} => proof}
    fact = %{event | scope: {:binding, 1}, source: {:comment, 1, :reply, 9, evidence}}
    assert {:ok, [:created]} = NotificationStore.create_batch([fact])
    assert {:ok, [%{id: id}]} = NotificationStore.page(event.recipient_id, 10)
    assert {:ok, token} = NotificationRead.reference(event.recipient_id, id, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(event.recipient_id, token, &access/1)
    revoke = %{fact | proof: :subscription_withdrawn}
    assert {:ok, :withdrawn} = NotificationStore.withdraw_subscription(revoke, "s1")
    assert {:ok, :unchanged} = NotificationStore.withdraw_subscription(revoke, "s1")
    assert {:ok, [:replayed]} = NotificationStore.create_batch([fact])
    assert {:ok, [%{id: ^id, unread: false}]} = NotificationStore.page(event.recipient_id, 10)
    assert unread(event.recipient_id) == 0

    assert 1 ==
             Repo.aggregate(
               from(r in "notice_reasons",
                 join: m in "message_members",
                 on: m.notice_id == r.notice_id,
                 where:
                   m.message_id == ^id and r.type == "subscription" and not is_nil(r.revoked_at)
               ),
               :count,
               prefix: @prefix
             )
  end

  test "单条及分类快照只覆盖可见上界，隐藏尾部留在原组", %{event: event, other: other} do
    for mode <- [:single, :all] do
      owner = if mode == :single, do: event.recipient_id, else: other

      [a, b, c, d, e] =
        for id <- 1..5,
            do: %{
              event
              | recipient_id: owner,
                source: {:follow, id},
                occurred_at: DateTime.add(@time, id)
            }

      assert {:ok, _} = NotificationStore.create_batch([a, b, c, d])

      for fact <- [b, d],
          do: assert({:ok, :hidden} = NotificationStore.visibility(%{fact | proof: :hidden}))

      assert {:ok, [%{id: id, activity_at: time}]} = NotificationStore.page(owner, 10)
      assert DateTime.compare(time, c.occurred_at) == :eq
      assert {:ok, ref} = NotificationRead.reference(owner, id, &access/1)

      assert {:error, :invalid_reference} =
               NotificationRead.confirm(event.actor_id, ref, &access/1)

      assert {:error, :invalid_reference} = NotificationRead.confirm(owner, "invalid", &access/1)
      operation = Ecto.UUID.generate()

      read = fn ->
        if mode == :single do
          NotificationRead.confirm(owner, ref, &access/1)
        else
          NotificationRead.all(owner, "notification", operation, &access/1)
        end
      end

      assert {:ok, 1} = read.()
      assert unread(owner) == 0
      assert {:ok, [:created]} = NotificationStore.create_batch([e])
      assert {:ok, _} = read.()

      if mode == :all do
        assert(
          {:error, :operation_conflict} =
            NotificationRead.all(owner, "mention", operation, &access/1)
        )
      end

      assert {:ok, :visible} = NotificationStore.visibility(%{b | proof: :visible})
      assert {:ok, :visible} = NotificationStore.visibility(%{d | proof: :visible})
      assert {:ok, [%{id: ^id, unread: true}]} = NotificationStore.page(owner, 10)
      assert unread(owner) == 1

      assert {3, 5} ==
               Repo.one!(
                 from(m in "messages",
                   where: m.id == ^id,
                   select: {m.read_through, m.latest_generation}
                 ),
                 prefix: @prefix
               )
    end
  end

  test "整组隐藏跳过标读，恢复不重开已终止事实", %{event: event} do
    assert {:ok, [:created]} = NotificationStore.create_batch([event])
    assert {:ok, :hidden} = NotificationStore.visibility(%{event | proof: :hidden})
    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10)

    assert {:ok, 0} =
             NotificationRead.all(
               event.recipient_id,
               "notification",
               Ecto.UUID.generate(),
               &access/1
             )

    assert unread(event.recipient_id) == 0
    assert {:ok, :visible} = NotificationStore.visibility(%{event | proof: :visible})
    assert unread(event.recipient_id) == 1
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{event | proof: :withdrawn})
    assert {:ok, :unavailable} = NotificationStore.visibility(%{event | proof: :visible})
    assert unread(event.recipient_id) == 0
  end

  test "双设备按所见上界确认，旧确认和撤销不改变后续活动", %{event: event, other: other} do
    owner = event.recipient_id
    {:ok, carol} = db_insert(:user)

    facts =
      for id <- 1..105 do
        actor =
          cond do
            id > 100 -> carol.id
            rem(id, 2) == 0 -> other
            true -> event.actor_id
          end

        %{event | actor_id: actor, source: {:follow, id}, occurred_at: DateTime.add(@time, id)}
      end

    assert {:ok, _} = NotificationStore.create_batch(Enum.take(facts, 98))
    assert {:ok, [%{id: id, actor_count: 2}]} = NotificationStore.page(owner, 10)
    assert {:ok, older} = NotificationRead.reference(owner, id, &access/1)
    assert {:ok, _} = NotificationStore.create_batch(Enum.slice(facts, 98, 2))
    assert {:ok, first} = NotificationRead.reference(owner, id, &access/1)
    assert {:ok, _} = NotificationStore.create_batch(Enum.drop(facts, 100))
    assert {:ok, [%{actor_count: 3}]} = NotificationStore.page(owner, 10)
    assert {:ok, latest} = NotificationRead.reference(owner, id, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(owner, first, &access/1)
    assert {:ok, 0} = NotificationRead.confirm(owner, older, &access/1)
    assert {:ok, [%{actor_count: 1, unread: true}]} = NotificationStore.page(owner, 10)

    for idx <- [1, 103],
        do:
          assert(
            {:ok, :withdrawn} =
              NotificationStore.withdraw(%{Enum.at(facts, idx - 1) | proof: :withdrawn})
          )

    assert 4 ==
             Repo.aggregate(
               from(m in "message_members",
                 where: m.message_id == ^id and m.active and m.generation > 100
               ),
               :count,
               prefix: @prefix
             )

    assert unread(owner) == 1
    assert {:ok, 1} = NotificationRead.confirm(owner, latest, &access/1)
    assert {:ok, 0} = NotificationRead.confirm(owner, first, &access/1)
    assert {:ok, [%{actor_count: 3, unread: false}]} = NotificationStore.page(owner, 10)
    assert unread(owner) == 0
    assert {:ok, [:created]} = NotificationStore.create_batch([%{event | source: {:follow, 106}}])
    assert {:ok, rows} = NotificationStore.page(owner, 10)
    assert length(rows) == 2
    assert unread(owner) == 1
  end

  test "先撤 Mention 留终局凭据，迟到确认只允许独立 Reply 入组", %{event: event} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    mention = {:mention, Ecto.UUID.generate()}

    fact = %{
      event
      | scope: {:binding, 1},
        source:
          {:comment, 1, :reply, 9,
           %{mention => %{proof | revoked: true, authorized: false, inbox: nil}}}
    }

    assert {:ok, :withdrawn} = NotificationStore.reconcile(fact)
    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10, "mention")

    late = %{
      fact
      | source: {:comment, 1, :reply, 9, %{mention => proof, {:reply, "r1"} => proof}}
    }

    assert {:ok, :notification} = NotificationStore.reconcile(late)
    assert {:ok, :notification} = NotificationStore.reconcile(late)
    assert {:ok, [%{shape: "group"}]} = NotificationStore.page(event.recipient_id, 10)
    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10, "mention")
    assert unread(event.recipient_id) == 1

    assert {nil, nil, true} ==
             Repo.one!(
               from(r in "notice_reasons",
                 join: n in "notice_facts",
                 on: n.id == r.notice_id,
                 where: n.recipient_id == ^event.recipient_id and r.type == "mention",
                 select: {r.confirmed_at, r.inbox_generation, not is_nil(r.revoked_at)}
               ),
               prefix: @prefix
             )
  end

  test "Mention 换流保留展示和阅读，独立迟到依据不恢复原提及", %{event: event} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    mention = {:mention, Ecto.UUID.generate()}
    evidence = %{mention => proof, {:reply, "r1"} => proof}
    fact = %{event | scope: {:binding, 1}, source: {:comment, 1, :reply, 9, evidence}}
    assert {:ok, :mention} = NotificationStore.reconcile(fact)

    assert {:ok, [%{id: id, shape: "single"}]} =
             NotificationStore.page(event.recipient_id, 10, "mention")

    assert {:ok, reference} = NotificationRead.reference(event.recipient_id, id, &access/1)

    remove = %{
      fact
      | source: {:comment, 1, :reply, 9, Map.put(evidence, mention, %{proof | revoked: true})}
    }

    assert {:ok, :notification} = NotificationStore.reconcile(remove)
    assert {:ok, [%{id: ^id, unread: true}]} = NotificationStore.page(event.recipient_id, 10)
    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10, "mention")
    assert {:ok, 1} = NotificationRead.confirm(event.recipient_id, reference, &access/1)
    assert {:ok, :notification} = NotificationStore.reconcile(fact)
    assert {:ok, [%{id: ^id, unread: false}]} = NotificationStore.page(event.recipient_id, 10)
    assert unread(event.recipient_id) == 0

    assert 0 ==
             Repo.one!(
               from(s in "unread_summaries",
                 where: s.recipient_id == ^event.recipient_id and s.stream == "mention",
                 select: s.visible_unread_count
               ),
               prefix: @prefix
             )
  end

  test "已读组转 Mention 后仍已读，归零再补独立订阅复用原行", %{event: event} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}
    evidence = %{{:reply, "r1"} => proof}
    fact = %{event | scope: {:binding, 1}, source: {:comment, 1, :reply, 9, evidence}}
    assert {:ok, [:created]} = NotificationStore.create_batch([fact])

    assert {:ok, 1} =
             NotificationRead.all(
               event.recipient_id,
               "notification",
               Ecto.UUID.generate(),
               &access/1
             )

    full = Map.put(evidence, {:mention, Ecto.UUID.generate()}, proof)

    assert {:ok, :mention} =
             NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 9, full}})

    assert {:ok, [%{id: id, unread: false}]} =
             NotificationStore.page(event.recipient_id, 10, "mention")

    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10)
    revoked = Map.new(full, fn {key, reason} -> {key, %{reason | revoked: true}} end)

    assert {:ok, :withdrawn} =
             NotificationStore.reconcile(%{fact | source: {:comment, 1, :reply, 9, revoked}})

    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10, "mention")
    assert {:error, :unavailable} = NotificationStore.visibility(%{fact | proof: :visible})

    assert {:ok, :notification} =
             NotificationStore.reconcile(%{
               fact
               | source: {:comment, 1, :reply, 9, %{{:subscription, "s1"} => proof}}
             })

    assert {:ok, [%{id: ^id, unread: false}]} = NotificationStore.page(event.recipient_id, 10)
    assert unread(event.recipient_id) == 0
    assert {:ok, :withdrawn} = NotificationStore.withdraw(%{fact | proof: :withdrawn})
    assert {:ok, :withdrawn} = NotificationStore.reconcile(fact)
    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10)
  end

  test "滞后投影整页失权后继续扫描，按最近合法活动重排，不重复组", %{event: event, other: other} do
    owner = event.recipient_id

    facts =
      for id <- 1..8 do
        target = if id in [1, 4, 8], do: 1, else: id

        %{
          event
          | source: {:upvote, "a#{id}", :article, article_uuid(target)},
            scope: {:binding, 1},
            occurred_at: DateTime.add(@time, id)
        }
      end

    assert {:ok, _} = NotificationStore.create_batch(facts)

    hidden =
      Repo.all(
        from(n in "notice_facts",
          where: n.recipient_id == ^owner and n.occurrence_ref in ["a8", "a7", "a6", "a4"],
          select: n.id
        ),
        prefix: @prefix
      )

    authorize = fn ids -> {:ok, 1, MapSet.new(ids -- hidden)} end

    read = fn cursor ->
      NotificationScan.page(owner, "notification", 1, 2, 3, cursor, authorize)
    end

    assert {:ok, %{entries: [], complete: false, continuation: first}} = read.(nil)

    assert {:error, :unavailable} =
             NotificationScan.page(other, "notification", 1, 2, 3, first, authorize)

    assert {:error, :unavailable} =
             NotificationScan.page(owner, "notification", 2, 2, 3, first, authorize)

    assert {:ok, %{entries: [], complete: false, continuation: second}} = read.(first)
    assert {:ok, %{entries: [five, three], complete: false, continuation: next}} = read.(second)
    assert {:ok, %{entries: [two, one], complete: true, continuation: nil}} = read.(next)

    assert Enum.map([five, three, two, one], &DateTime.diff(&1.activity_at, @time)) == [
             5,
             3,
             2,
             1
           ]

    assert {:ok, %{entries: [latest | _]}} =
             NotificationScan.page(owner, "notification", 2, 2, 10, nil, fn ids ->
               {:ok, 2, MapSet.new(ids)}
             end)

    assert latest.id == one.id
    assert DateTime.diff(latest.activity_at, @time) == 8
  end

  test "统一列表按分类和本人分页，标读引用只覆盖当页快照", %{event: event, other: other} do
    owner = event.recipient_id
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: nil}

    mention = %{
      event
      | scope: {:binding, 1},
        source: {:comment, 1, :reply, 9, %{{:mention, Ecto.UUID.generate()} => proof}}
    }

    singles =
      for _ <- 1..3,
          do: %{event | scope: {:community, 1}, source: {:publication, Ecto.UUID.generate()}}

    group = %{event | occurred_at: DateTime.add(@time, 1)}
    assert {:ok, _} = NotificationStore.create_batch([group | singles])
    assert {:ok, :mention} = NotificationStore.reconcile(mention)
    assert {:ok, %{mention: 1, notification: 4}} = NotificationRead.summary(owner)

    assert {:ok, %{entries: [first, second], continuation: cursor}} =
             NotificationRead.page(owner, "notification", 2, nil, 1, &access/1)

    assert first.shape == "group"
    refute Map.has_key?(first, :boundary)
    refute Map.has_key?(first, :notice_id)

    assert {:error, :invalid_cursor} =
             NotificationRead.page(owner, "mention", 2, cursor, 1, &access/1)

    assert {:error, :invalid_cursor} =
             NotificationRead.page(other, "notification", 2, cursor, 1, &access/1)

    assert {:error, :invalid_cursor} =
             NotificationRead.page(owner, "notification", 2, cursor, 2, &access/1)

    assert {:ok, %{entries: tail, continuation: nil}} =
             NotificationRead.page(owner, "notification", 2, cursor, 1, &access/1)

    assert length(Enum.uniq_by([first, second | tail], & &1.id)) == 4
    assert {:ok, [:created]} = NotificationStore.create_batch([%{group | source: {:follow, 43}}])
    assert {:ok, 1} = NotificationRead.confirm(owner, first.read_ref, &access/1)
    assert {:ok, 1} = NotificationRead.confirm(owner, second.read_ref, &access/1)
    assert {:ok, %{mention: 1, notification: 3}} = NotificationRead.summary(owner)
    assert {:ok, 3} = NotificationRead.all(owner, "notification", Ecto.UUID.generate(), &access/1)
    assert {:ok, %{mention: 1, notification: 0}} = NotificationRead.summary(owner)

    assert {:ok, %{entries: [entry]}} =
             NotificationRead.page(owner, "mention", 1, nil, 1, &access/1)

    assert {:ok, 1} = NotificationRead.confirm(owner, entry.read_ref, &access/1)
    assert {:ok, %{mention: 0, notification: 0}} = NotificationRead.summary(owner)
  end

  test "E5 原生关注事实以 relation_ref 定位原关系，迟到取消不影响重建", %{event: event} do
    actor = Repo.get!(Accounts.Model.User, event.actor_id)
    recipient = Repo.get!(Accounts.Model.User, event.recipient_id)

    assert {:ok, _} = Accounts.follow_user(actor, recipient)
    original = Repo.get_by!(UserFollower, follower_id: actor.id, user_id: recipient.id)
    assert {:ok, created} = Fact.capture(:user_followed, original, Ecto.UUID.generate())
    assert {:ok, _} = Accounts.unfollow_user(actor, recipient)
    assert {:ok, removed} = Fact.capture(:user_unfollowed, original, Ecto.UUID.generate())
    assert created.payload == removed.payload

    assert {:ok, _} = Accounts.follow_user(actor, recipient)
    replacement = Repo.get_by!(UserFollower, follower_id: actor.id, user_id: recipient.id)
    assert {:ok, newer} = Fact.capture(:user_followed, replacement, Ecto.UUID.generate())
    refute created.payload.relation_ref == newer.payload.relation_ref

    assert {:ok, _} =
             Repo.transaction(fn ->
               for {fact, proof, result} <- [
                     {created, :confirmed, :created},
                     {newer, :confirmed, :created},
                     {removed, :withdrawn, :withdrawn},
                     {created, :confirmed, :withdrawn},
                     {newer, :confirmed, :replayed}
                   ] do
                 payload = fact.payload
                 source = {:follow, payload.relation_ref}
                 time = DateTime.from_unix!(payload.created)
                 notice = %{event | source: source, occurred_at: time, proof: proof}

                 assert {:ok, ^result} =
                          Messaging.record_follow_fact_in_transaction(notice, payload)
               end
             end)

    assert {:ok, [%{actor_count: 1}]} = NotificationStore.page(recipient.id, 10)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(recipient.id)
  end

  test "E5 只接受原创建凭据，先撤后到与新关系隔离", %{event: event, other: other} do
    original = %{
      actor: event.actor_id,
      recipient: event.recipient_id,
      relation_ref: 42,
      created: DateTime.to_unix(@time)
    }

    assert {:error, :transaction_required} =
             Messaging.record_follow_fact_in_transaction(event, original)

    assert {:ok, _} =
             Repo.transaction(fn ->
               assert {:ok, :withdrawn} =
                        Messaging.record_follow_fact_in_transaction(
                          %{event | proof: :withdrawn},
                          original
                        )

               assert {:ok, :withdrawn} =
                        Messaging.record_follow_fact_in_transaction(event, original)

               assert {:ok, :replayed} =
                        Messaging.record_follow_fact_in_transaction(
                          %{event | proof: :withdrawn},
                          original
                        )

               assert {:error, :identity_conflict} =
                        Messaging.record_follow_fact_in_transaction(
                          %{event | actor_id: other},
                          original
                        )

               assert {:error, :identity_conflict} =
                        Messaging.record_follow_fact_in_transaction(
                          %{event | recipient_id: other},
                          original
                        )

               assert {:error, :identity_conflict} =
                        Messaging.record_follow_fact_in_transaction(
                          %{event | occurred_at: DateTime.add(@time, 1)},
                          original
                        )

               assert {:error, :identity_conflict} =
                        Messaging.record_follow_fact_in_transaction(event, %{})

               newer = %{event | source: {:follow, 43}}

               assert {:ok, :created} =
                        Messaging.record_follow_fact_in_transaction(newer, %{
                          original
                          | relation_ref: 43
                        })

               assert {:ok, :replayed} =
                        Messaging.record_follow_fact_in_transaction(newer, %{
                          original
                          | relation_ref: 43
                        })

               assert {:ok, :replayed} =
                        Messaging.record_follow_fact_in_transaction(
                          %{event | proof: :withdrawn},
                          original
                        )
             end)

    assert {:ok, [%{actor_count: 1}]} = NotificationStore.page(event.recipient_id, 10)
    assert {:ok, []} = NotificationStore.page(other, 10)
    assert unread(event.recipient_id) == 1
  end

  test "缺证待查不生成虚构依据，旧授权代次与过期工作拒绝恢复", %{event: event, other: other} do
    proof = %{role: :proven, authorized: true, revoked: false, inbox: {3, 3}, email: nil}
    now = DateTime.utc_now()

    wait = %{
      recipient_id: event.recipient_id,
      scope: {:binding, 11},
      occurrence: {:comment, 1},
      occurred_at: DateTime.add(now, -60),
      generation: 3,
      state: :pending,
      due_at: now,
      expires_at: DateTime.add(now, 1, :hour)
    }

    fact = %{
      event
      | scope: wait.scope,
        occurred_at: wait.occurred_at,
        source: {:comment, 1, :reply, 8, %{{:reply, "1"} => proof}}
    }

    assert {:error, :invalid_wait} = NotificationWait.defer(%{wait | occurrence: :unknown})
    assert {:ok, id} = NotificationWait.defer(wait)
    assert {:ok, ^id} = NotificationWait.defer(wait)
    assert {:ok, []} = NotificationStore.page(event.recipient_id, 10)

    assert {:error, :unavailable} =
             NotificationWait.recover(other, id, fn _ -> {:ok, :pending} end)

    assert {:ok, :pending} =
             NotificationWait.recover(event.recipient_id, id, fn _ -> {:ok, :pending} end)

    assert {:ok, :suspended} =
             NotificationWait.recover(event.recipient_id, id, fn _ -> {:ok, :suspended} end)

    assert {:ok, :pending} =
             NotificationWait.recover(event.recipient_id, id, fn _ ->
               {:ok, {:pending, DateTime.add(now, 10, :minute)}}
             end)

    assert {:error, :identity_conflict} =
             NotificationWait.recover(event.recipient_id, id, fn _ ->
               {:ok, %{generation: 3, event: %{fact | scope: {:binding, 12}}}}
             end)

    assert {:ok, :notification} =
             NotificationWait.recover(event.recipient_id, id, fn _ ->
               {:ok, %{generation: 3, event: fact}}
             end)

    assert {:ok, [%{shape: "group"}]} = NotificationStore.page(event.recipient_id, 10)
    assert unread(event.recipient_id) == 1

    assert {:error, :unavailable} =
             NotificationWait.recover(event.recipient_id, id, fn _ -> {:ok, :pending} end)

    suspended = %{wait | occurrence: {:comment, 2}, state: :suspended, due_at: nil}
    assert {:ok, second} = NotificationWait.defer(suspended)

    assert {:ok, :isolated} =
             NotificationWait.recover(event.recipient_id, second, fn _ ->
               {:ok,
                %{
                  generation: 4,
                  event: %{fact | source: {:comment, 2, :reply, 8, %{{:reply, "2"} => proof}}}
                }}
             end)

    assert {:ok, :isolated} = NotificationWait.defer(suspended)
    expired = %{suspended | occurrence: {:comment, 3}, expires_at: DateTime.add(now, -1)}
    assert {:ok, third} = NotificationWait.defer(expired)

    assert {:ok, :isolated} =
             NotificationWait.recover(event.recipient_id, third, fn _ -> flunk("expired") end)

    assert unread(event.recipient_id) == 1
  end

  defp access(ids), do: {:ok, 1, MapSet.new(ids)}

  defp unread(owner) do
    Repo.one!(
      from(s in "unread_summaries",
        where: s.recipient_id == ^owner and s.stream == "notification",
        select: s.visible_unread_count
      ),
      prefix: @prefix
    )
  end
end
