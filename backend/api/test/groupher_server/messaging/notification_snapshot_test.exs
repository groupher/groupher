defmodule GroupherServer.Test.Messaging.NotificationSnapshotTest do
  @moduledoc "独立首发快照、来源冻结和授权回读。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Messaging}
  alias CMS.Model.{ArticleBinding, CommunityAdmin}
  alias CMS.Outbox.Event
  alias Messaging.{NotificationRead, NotificationScan, NotificationSnapshot, NotificationStore}

  @prefix "messaging"
  @time ~U[2026-12-26 12:00:00.000000Z]

  test "只有社区通知行而无冻结名单时整批拒绝" do
    {:ok, owner} = db_insert(:user)
    {:ok, author} = db_insert(:user)

    assert {:ok, [:created]} =
             NotificationStore.create_batch([
               %{
                 recipient_id: owner.id,
                 actor_id: author.id,
                 scope: {:community, 1},
                 source: {:publication, Ecto.UUID.generate()},
                 occurred_at: @time,
                 proof: :confirmed
               }
             ])

    assert {:error, %{reason: :inbox_unavailable}} = Messaging.inbox_summary(owner.id)

    assert {:error, %{reason: :inbox_unavailable}} =
             Messaging.inbox_page(owner.id, :notification, 10, nil)
  end

  test "原作者去敏同事务撤回首发，原引用失效且重放保留终局" do
    {_, article, _, owner} = mock_article(:post)

    event =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    source = %{proof: :confirmed, occurrence_ref: Ecto.UUID.generate(), occurred_at: @time}
    assert {:ok, :captured} = NotificationSnapshot.persist_publication(event, source)
    authorize = Messaging.NotificationAccess.scoped_authorizer(owner.id)
    assert {:ok, 1, _} = Messaging.NotificationAccess.authorize(owner.id, [])

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             NotificationScan.page(owner.id, "notification", 1, 10, 10, nil, authorize)

    assert {:error, :probe} =
             Repo.transact_result(fn ->
               assert {:ok, 1} = NotificationSnapshot.redact_author(owner.id)
               assert {:ok, 2, _} = Messaging.NotificationAccess.authorize(owner.id, [])
               {:error, :probe}
             end)

    assert {:ok, 1, _} = Messaging.NotificationAccess.authorize(owner.id, [])
    assert {:ok, _} = NotificationSnapshot.publication(owner.id, event.id)
    assert {:ok, 1} = NotificationSnapshot.redact_author(owner.id)
    assert {:ok, 0} = NotificationSnapshot.redact_author(owner.id)
    assert {:ok, 2, _} = Messaging.NotificationAccess.authorize(owner.id, [])
    assert {:error, :unavailable} = NotificationRead.confirm(owner.id, ref, authorize)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(owner.id)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(owner.id)
    assert {:error, :redacted} = NotificationSnapshot.persist_publication(event, source)
    assert {:ok, []} = NotificationStore.page(owner.id, 10)
  end

  test "同一物理绑定开启新实例后，旧首发不能重新可见" do
    {community, article, _, owner} = mock_article(:post)

    intent =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    source = %{proof: :confirmed, occurrence_ref: Ecto.UUID.generate(), occurred_at: @time}
    assert {:ok, :captured} = NotificationSnapshot.persist_publication(intent, source)
    assert {:ok, [%{notice_id: id}]} = NotificationStore.page(owner.id, 10)

    assert {:ok, {:ok, visible}} =
             Repo.transaction(fn -> NotificationSnapshot.authorized(owner.id, [id]) end)

    assert MapSet.member?(visible, id)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    Repo.transaction(fn ->
      instances = CMS.Articles.BindingInstances
      assert {:ok, [original]} = instances.resolve_active_scopes_in_transaction([binding])

      assert {:ok, {:closed, _}} =
               instances.close_in_transaction([original], Ecto.UUID.generate(), :move)

      assert {:ok, _} = instances.open_in_transaction(binding, Ecto.UUID.generate())
    end)

    assert {:ok, {:ok, empty}} =
             Repo.transaction(fn -> NotificationSnapshot.authorized(owner.id, [id]) end)

    assert MapSet.size(empty) == 0
    assert {:error, :unavailable} = NotificationSnapshot.publication(owner.id, intent.id)
  end

  test "同一首发发生的业务时间跨批、同批及跨入口不可改写" do
    {_, article, _, owner} = mock_article(:post)

    intent =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    source = %{proof: :confirmed, occurrence_ref: Ecto.UUID.generate(), occurred_at: @time}
    assert {:ok, [fact]} = NotificationSnapshot.capture(intent, source.occurrence_ref, @time)
    fact = Map.put(fact, :proof, :confirmed)
    later = %{fact | occurred_at: DateTime.add(@time, 1)}
    assert {:error, :identity_conflict} = NotificationStore.create_batch([fact, later])
    assert {:ok, []} = NotificationStore.page(owner.id, 10)
    assert {:ok, [:created]} = NotificationStore.create_batch([fact])
    assert {:error, :identity_conflict} = NotificationStore.create_batch([later])

    assert {:error, :identity_conflict} =
             NotificationSnapshot.persist_publication(intent, %{
               source
               | occurred_at: later.occurred_at
             })

    assert {:ok, :captured} = NotificationSnapshot.persist_publication(intent, source)
    assert {:ok, :replayed} = NotificationSnapshot.persist_publication(intent, source)
    assert {:error, :identity_conflict} = NotificationStore.create_batch([later])
    assert {:ok, [%{activity_at: @time}]} = NotificationStore.page(owner.id, 10)
  end

  test "名单与原事实跨人、跨范围及错发生均被数据库拒绝" do
    {community, article, _, owner} = mock_article(:post)
    {:ok, other} = db_insert(:user)

    intent =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    source = %{proof: :confirmed, occurrence_ref: Ecto.UUID.generate(), occurred_at: @time}
    assert {:ok, :captured} = NotificationSnapshot.persist_publication(intent, source)

    row = %{
      event_id: Ecto.UUID.dump!(intent.id),
      recipient_id: other.id,
      community_id: community.id,
      scope_type: "community",
      occurrence_type: "publication",
      occurrence_ref: source.occurrence_ref,
      inserted_at: @time,
      updated_at: @time
    }

    for invalid <- [
          row,
          %{row | community_id: community.id + 1},
          %{row | occurrence_ref: Ecto.UUID.generate()}
        ] do
      error =
        assert_raise Postgrex.Error, fn ->
          Repo.insert_all("publication_recipients", [invalid], prefix: @prefix, mode: :savepoint)
        end

      assert error.postgres.code == :foreign_key_violation
    end

    assert {:ok, []} = NotificationStore.page(other.id, 10)
    assert {:ok, [_]} = NotificationStore.page(owner.id, 10)
  end

  test "首发名单和作者取自历史事件，绑定失效后拒绝打开" do
    {community, article, _, owner} = mock_article(:post)

    intent =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    {:ok, other} = db_insert(:user)
    original = intent.data["author"]
    Repo.update!(Ecto.Changeset.change(owner, nickname: "Changed owner"))
    admin = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: owner.id)
    admin = Repo.update!(Ecto.Changeset.change(admin, user_id: other.id))
    source = %{proof: :confirmed, occurrence_ref: Ecto.UUID.generate(), occurred_at: @time}
    assert {:ok, facts} = NotificationSnapshot.capture(intent, source.occurrence_ref, @time)
    assert Enum.map(facts, & &1.recipient_id) == intent.data["notify_user_ids"]
    assert Enum.all?(facts, &(&1.actor_id == owner.id))

    assert {:ok, :captured} = NotificationSnapshot.persist_publication(intent, source)
    assert {:ok, :replayed} = NotificationSnapshot.persist_publication(intent, source)

    assert {:ok, :replayed} =
             NotificationSnapshot.persist_publication(
               %{intent | id: Ecto.UUID.generate()},
               source
             )

    assert {:error, :snapshot_conflict} =
             NotificationSnapshot.persist_publication(
               %{intent | data: Map.put(intent.data, "notify_user_ids", [other.id])},
               source
             )

    assert {:ok, []} = NotificationStore.page(other.id, 10)

    assert {:error, :snapshot_conflict} =
             NotificationSnapshot.persist_publication(intent, %{
               source
               | occurrence_ref: intent.id
             })

    Repo.delete!(intent)
    assert {:error, :unavailable} = NotificationSnapshot.publication(owner.id, intent.id)
    Repo.update!(Ecto.Changeset.change(admin, user_id: owner.id))

    assert {:ok, %{"author" => ^original}} = NotificationSnapshot.publication(owner.id, intent.id)
    assert {:error, :unavailable} = NotificationSnapshot.publication(other.id, intent.id)
    own = Enum.find(facts, &(&1.recipient_id == owner.id))
    assert {:ok, :hidden} = NotificationStore.visibility(Map.put(own, :proof, :hidden))
    assert {:error, :unavailable} = NotificationSnapshot.publication(owner.id, intent.id)
    assert {:ok, :visible} = NotificationStore.visibility(Map.put(own, :proof, :visible))
    assert {:ok, %{"author" => ^original}} = NotificationSnapshot.publication(owner.id, intent.id)
    authorize = &NotificationSnapshot.authorized(owner.id, &1)

    verify = fn revision, ids ->
      with {:ok, visible} <- authorize.(ids), do: {:ok, revision, visible}
    end

    assert {:ok, %{notification: 1}} =
             NotificationRead.checked_summary(owner.id, 10, &verify.(1, &1))

    assert {:ok, %{entries: [_]}} =
             NotificationScan.page(owner.id, "notification", 1, 10, 10, nil, &verify.(1, &1))

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             NotificationRead.page(owner.id, "notification", 10, nil, 1, &verify.(1, &1))

    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    Repo.delete!(binding)
    assert {:error, :unavailable} = NotificationSnapshot.publication(owner.id, intent.id)
    assert {:error, :unavailable} = NotificationRead.confirm(owner.id, ref, &verify.(1, &1))

    assert {:error, :unavailable} =
             NotificationRead.page(owner.id, "notification", 10, nil, 1, &verify.(1, &1))

    assert {:error, :unavailable} =
             NotificationRead.all(owner.id, "notification", Ecto.UUID.generate(), &verify.(1, &1))

    assert {:ok, %{notification: 0}} =
             NotificationRead.checked_summary(owner.id, 10, &verify.(2, &1))

    assert {:ok, %{entries: [], complete: true}} =
             NotificationScan.page(owner.id, "notification", 2, 10, 10, nil, &verify.(2, &1))

    assert {:ok, 1} = NotificationSnapshot.redact_author(owner.id)
    assert {:error, :redacted} = NotificationSnapshot.persist_publication(intent, source)

    assert {nil, nil} ==
             Repo.one!(
               from(s in "publication_snapshots",
                 where: s.author_id == ^owner.id,
                 select: {s.title, s.author_snapshot}
               ),
               prefix: @prefix
             )
  end

  test "首发空名单也冻结，晚到新增管理员和缺时间证明均拒绝" do
    {_, article, _, owner} = mock_article(:post)

    intent =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    empty = %{intent | data: Map.put(intent.data, "notify_user_ids", [])}
    source = %{proof: :confirmed, occurrence_ref: Ecto.UUID.generate(), occurred_at: @time}

    assert {:error, :invalid_snapshot} =
             NotificationSnapshot.persist_publication(empty, Map.delete(source, :occurred_at))

    assert {:ok, :captured} = NotificationSnapshot.persist_publication(empty, source)

    assert {:ok, :replayed} =
             NotificationSnapshot.persist_publication(%{empty | id: Ecto.UUID.generate()}, source)

    assert {:error, :snapshot_conflict} = NotificationSnapshot.persist_publication(intent, source)
    assert {:ok, []} = NotificationStore.page(owner.id, 10)
    assert {:error, :unavailable} = NotificationSnapshot.publication(owner.id, intent.id)
  end
end
