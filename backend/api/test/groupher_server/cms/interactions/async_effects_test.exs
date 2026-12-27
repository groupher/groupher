defmodule GroupherServer.Test.CMS.Interactions.AsyncEffectsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, EventHub, Messaging, Repo}
  alias Accounts.Model.Achievement
  alias Messaging.Model.{Notice, NoticeActor}
  alias CMS.Interactions.Consumers.{Effects, Publications}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo}
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Outbox.{InteractionDispatcher, InteractionProgress, InteractionQueue}
  alias CMS.SearchArtiments.Model.DocumentKey

  setup do
    :ok = GroupherServer.Test.InteractionCacheFixture.configure!()
    :ok
  end

  for scopes <- [[], [:interaction]] do
    test "原领取过期后 Stats Preview Cache Ticket 与 Achievement 收敛 #{inspect(scopes)}" do
      previous = Application.get_env(:groupher_server, :event_hub_live_scopes, [])
      Application.put_env(:groupher_server, :event_hub_live_scopes, unquote(scopes))
      EventHub.install_registry!()

      on_exit(fn ->
        Application.put_env(:groupher_server, :event_hub_live_scopes, previous)
        EventHub.install_registry!()
      end)

      {_, post, _, author} = mock_article(:post)
      {:ok, actor} = db_insert(:user)
      assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
      assert {:ok, _} = InteractionDispatcher.dispatch()
      assert {:ok, [_]} = AsyncStats.publish([post.id])
      assert {:ok, _} = AsyncStats.repair(post.id)
      assert {:ok, _} = AsyncStats.run()

      assert {:ok, previews} = InteractionProgress.claim("preview")
      preview = Enum.find(previews, &(&1.target_ref == post.id))
      assert preview
      Repo.update!(Ecto.Changeset.change(preview, lease_until: ~U[2000-01-01 00:00:00Z]))

      assert {:ok, achievements} = InteractionQueue.claim("achievement")
      achievement = Enum.find(achievements, &(&1.target_ref == post.id))
      assert achievement
      Repo.update!(Ecto.Changeset.change(achievement, lease_until: ~U[2000-01-01 00:00:00Z]))

      assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
      assert {:ok, _} = Effects.run(:achievement)
      assert {:ok, _} = Effects.run(:ticket)
      assert %{status: :done} = Repo.get_by!(ConsumerTodo, target_ref: post.id, consumer: "ticket")
      flush_publications(:ticket_repair, post.id)
      flush_publications(:cache, post.id)

      assert %{members: [member]} =
               Repo.get_by!(CMS.Interactions.Model.MemberPreview,
                 article_id: post.id,
                 type: "upvote"
               )

      assert member == actor.id
      assert %{status: :done, generation: generation} = Repo.get!(ConsumerTodo, achievement.id)
      assert generation > achievement.generation

      assert %{applied: applied, requested: applied, claim_generation: generation} =
               Repo.get!(ConsumerProgress, preview.id)

      assert generation > preview.claim_generation

      assert {:error, :stale_interaction_progress} =
               InteractionProgress.confirm(preview, preview.requested)

      assert {:ok, _} = Effects.run(:achievement)
      assert Repo.get_by!(Achievement, user_id: author.id).articles_upvotes_count == 1
    end
  end

  test "真实点赞的成就和通知各自确认，发布后的外部键及缓存意图独立收敛" do
    {_community, post, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = Effects.run(:achievement)
    assert Repo.get_by!(Achievement, user_id: author.id).articles_upvotes_count == 1
    assert {:ok, _} = Effects.run(:notification)
    notice = Repo.get_by!(Notice, user_id: author.id, article_id: post.id, type: :upvote)
    assert notice.from_users_count == 1

    assert Repo.exists?(
             from(a in NoticeActor, where: a.notice_id == ^notice.id and a.user_id == ^actor.id)
           )

    assert 2 ==
             Repo.aggregate(
               from(t in ConsumerTodo,
                 where:
                   t.target_ref == ^post.id and t.consumer in ["achievement", "notification"] and
                     t.status == :done
               ),
               :count
             )

    assert {:ok, _} = Effects.run(:achievement)
    assert {:ok, _} = Effects.run(:notification)
    assert Repo.get_by!(Achievement, user_id: author.id).articles_upvotes_count == 1
    assert Repo.get!(Notice, notice.id).from_users_count == 1

    assert {:ok, _} = Effects.run(:ticket)
    assert %{status: :done} = Repo.get_by!(ConsumerTodo, target_ref: post.id, consumer: "ticket")
    assert {:ok, [_]} = AsyncStats.publish([post.id])
    flush_publications(:search, post.id)
    flush_publications(:cache, post.id)

    assert %{requested: 1, applied: 1} =
             Repo.get_by!(ConsumerProgress, target_ref: post.id, consumer: "search")

    assert %{requested: 1, applied: 1} =
             Repo.get_by!(ConsumerProgress,
               target_ref: post.id,
               consumer: "cache",
               scope_ref: "stable"
             )

    assert [%{latest_document_revision: 1, confirmed_revision: 1, deleted: false}] =
             Repo.all(from(k in DocumentKey, where: k.resource_identity == ^post.id))

    Repo.update_all(from(k in DocumentKey, where: k.resource_identity == ^post.id),
      set: [updated_at: ~U[1900-01-01 00:00:00Z]]
    )

    assert {:ok, _} = Publications.enqueue_due_reconciliations()

    assert %{requested: 2, applied: 1} =
             Repo.get_by!(ConsumerProgress, target_ref: post.id, consumer: "search")

    flush_publications(:search, post.id)

    assert %{requested: 2, applied: 2} =
             Repo.get_by!(ConsumerProgress, target_ref: post.id, consumer: "search")

    assert [%{latest_document_revision: 2, confirmed_revision: 2}] =
             Repo.all(from(k in DocumentKey, where: k.resource_identity == ^post.id))
  end

  test "Search 周期对账代次与后来 Stats 版本相遇，不丢失最新发布" do
    {community, post, _, _owner} = mock_article(:post)
    {:ok, first} = db_insert(:user)
    {:ok, later} = db_insert(:user)
    alias CMS.SearchArtiments.{Artiment, Indexer, Query}
    alias CMS.Outbox.InteractionProgress

    assert {:ok, _} = Indexer.upsert_article(:post, post.id)
    assert {:ok, _} = CMS.Interactions.upvote(post, first, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.publish([post.id])
    flush_publications(:search, post.id)

    key = Artiment.article_key(:post, post.id, community.slug)

    Repo.update_all(from(k in DocumentKey, where: k.resource_identity == ^post.id),
      set: [updated_at: ~U[1900-01-01 00:00:00Z]]
    )

    assert {:ok, _} = Publications.enqueue_due_reconciliations()

    Repo.update_all(
      from(p in ConsumerProgress, where: p.target_ref == ^post.id and p.consumer == "search"),
      set: [oldest_pending_at: ~U[1900-01-01 00:00:00Z]]
    )

    assert {:ok, claims} = InteractionProgress.claim("search")
    claim = Enum.find(claims, &(&1.target_ref == post.id))
    assert %{requested: 2, source_revision: 1} = claim

    assert {:ok, _} = CMS.Interactions.upvote(post, later, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.publish([post.id])
    assert %{requested: 3, applied: 1, source_revision: 2} = Repo.get!(ConsumerProgress, claim.id)

    assert {:ok, _} = CMS.SearchArtiments.platform().update_metrics([{key, %{upvotes_count: 1}}])

    assert {:ok, :confirmed} =
             Repo.transact_result(fn -> InteractionProgress.confirm(claim, claim.requested) end)

    assert %{requested: 3, applied: 2} = Repo.get!(ConsumerProgress, claim.id)
    flush_publications(:search, post.id)
    assert %{requested: 3, applied: 3, source_revision: 2} = Repo.get!(ConsumerProgress, claim.id)

    assert {:ok, query} = Query.new(%{text: post.title, scope: %{article_id: post.id}}, nil)

    assert {:ok, %{entries: [%{artiment: %{upvotes_count: 2}}]}} =
             CMS.SearchArtiments.search(query)
  end

  test "同文章独立维度的 Stats 与 Preview 缓存意图合并实际失效并逐代确认" do
    {community, post, _, actor} = mock_article(:post)
    :ok = GroupherServer.Test.InteractionCacheFixture.configure!(self())
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.collect(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.emotion(post, :heart, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()

    fixture =
      from(p in ConsumerProgress, where: p.consumer == "cache" and p.target_ref == ^post.id)

    assert Repo.aggregate(fixture, :count) == 6
    Repo.update_all(fixture, set: [oldest_pending_at: ~U[1900-01-01 00:00:00Z]])
    _ = captured_cache_requests([])
    assert {:ok, _} = Publications.run(:cache)
    requests = captured_cache_requests([])

    assert {:ok, expected} =
             GroupherServer.PublicCache.scope_tags(:article_content_changed, %{
               community: community.slug,
               thread: :post,
               inner_id: post.inner_id
             })

    assert Enum.count(requests, &MapSet.subset?(MapSet.new(expected), MapSet.new(&1))) == 1
    refute Repo.exists?(from(p in fixture, where: p.requested > p.applied))
  end

  test "同一收件人的通知头像保持有界并精确去重成员" do
    {_community, post, _, author} = mock_article(:post)

    actor_ids =
      for _ <- 1..7 do
        {:ok, actor} = db_insert(:user)
        assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
        actor.id
      end

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 7
    counters = :counters.new(1, [])
    pid = self()
    handler = make_ref()
    telemetry = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]

    :ok =
      :telemetry.attach(
        handler,
        telemetry,
        fn _, _, metadata, _ ->
          if self() == pid do
            params = Map.get(metadata, :params, []) || []
            query = metadata.query

            if author.id in params and query =~ ~s(UPDATE "accounts"."users") and
                 query =~ ~s("mailbox") do
              :counters.add(counters, 1, 1)
            end

            if query =~ ~s(INSERT INTO "messaging"."notice_actors") do
              send(pid, {handler, query, params})
            end
          end
        end,
        nil
      )

    try do
      assert {:ok, _} = Effects.run(:notification)
      assert :counters.get(counters, 1) == 1
    after
      :telemetry.detach(handler)
    end

    notice = Repo.get_by!(Notice, user_id: author.id, article_id: post.id, type: :upvote)
    batches = actor_batches(handler, notice.id)
    assert length(batches) == 2
    assert Enum.sort(List.flatten(batches)) == Enum.sort(actor_ids)
    assert length(notice.from_users) == 5
    assert notice.from_users_count == 7
    assert Repo.aggregate(from(a in NoticeActor, where: a.notice_id == ^notice.id), :count) == 7
    assert Repo.get!(Accounts.Model.User, author.id).mailbox.unread_notifications_count == 1
  end

  test "同一成员多次点赞合并通知并确认所有对应待办" do
    {_community, post, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)

    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 3
    assert {:ok, outcomes} = Effects.run(:notification)
    assert :delivered in outcomes
    notice = Repo.get_by!(Notice, user_id: author.id, article_id: post.id, type: :upvote)
    assert notice.from_users_count == 1

    assert 2 ==
             Repo.aggregate(
               from(t in ConsumerTodo,
                 where:
                   t.target_ref == ^post.id and t.consumer == "notification" and t.status == :done
               ),
               :count
             )
  end

  test "Ticket 已绑定来源的点赞追加可靠反馈意图并按当前事实收敛" do
    {community, post, _, _author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    publish_ticket(community, post)

    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = Effects.run(:ticket)
    assert {:ok, [_]} = AsyncStats.publish([post.id])
    drain_ticket(community.id)
    assert {:ok, feedback} = CMS.Tickets.post_feedback(community, post.id)
    assert feedback.metrics.upvotes == 1
  end

  test "人数不变的成员替换及维护修复推进 Stats Preview 与远端索引和 Ticket" do
    {community, post, _, _author} = mock_article(:post)
    {:ok, first} = db_insert(:user)
    {:ok, next} = db_insert(:user)
    publish_ticket(community, post)

    alias CMS.Interactions.MemberPreviews
    alias CMS.Interactions.Model.{InteractionEvent, MemberPreview, Publication}
    alias CMS.SearchArtiments.{Artiment, Indexer, Query}
    alias CMS.Tickets.Model.FeedbackMember

    :ok = GroupherServer.Test.InteractionCacheFixture.configure!(self())
    assert {:ok, _} = Indexer.upsert_article(:post, post.id)
    assert {:ok, _} = CMS.Interactions.upvote(post, first, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.publish([post.id])
    assert {:ok, _} = MemberPreviews.run()
    assert {:ok, _} = Effects.run(:ticket)
    drain_ticket(community.id)
    flush_publications(:search, post.id)
    flush_publications(:cache, post.id)

    assert {:ok, _} = CMS.Interactions.undo_upvote(post, first, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(post, next, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.publish([post.id])
    assert {:ok, _} = MemberPreviews.run()
    assert {:ok, _} = Effects.run(:ticket)
    drain_ticket(community.id)

    assert %{upvotes_count: 1, interaction_revision: 2, published_viewer_has_upvoted: false} =
             CMS.Interactions.viewer_state(post, first)

    assert %{upvotes_count: 1, interaction_revision: 2, published_viewer_has_upvoted: true} =
             CMS.Interactions.viewer_state(post, next)

    assert %{revision: 2, members: [member]} =
             Repo.get_by!(MemberPreview, article_id: post.id, type: "upvote")

    assert member == next.id

    source_count =
      Repo.aggregate(from(e in InteractionEvent, where: e.article_ref == ^post.id), :count)

    assert source_count == 3

    assert {:ok, _} = AsyncStats.repair(post.id)
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = MemberPreviews.schedule(post.id, {"article", "upvote", "fixed"})
    assert {:ok, _} = MemberPreviews.run()
    flush_publications(:ticket_repair, post.id)
    drain_ticket(community.id)

    assert %{upvotes_count: 1, interaction_revision: 3} = CMS.Interactions.public_state(post)
    assert %{event_refs: []} = Repo.get_by!(Publication, target_ref: post.id, revision: 3)

    assert Repo.aggregate(from(e in InteractionEvent, where: e.article_ref == ^post.id), :count) ==
             source_count

    assert [%{user_id: user}] =
             Repo.all(
               from(m in FeedbackMember,
                 where: m.community_id == ^community.id and m.scope == ^("post:" <> post.id)
               )
             )

    assert user == next.id
    assert {:ok, feedback} = CMS.Tickets.post_feedback(community, post.id)
    assert feedback.metrics.upvotes == 1

    flush_publications(:search, post.id)
    flush_publications(:cache, post.id)
    assert_receive {:interaction_cache_tags, tags}
    assert tags != []

    key = Artiment.article_key(:post, post.id, community.slug)
    assert {:ok, query} = Query.new(%{text: post.title, scope: %{article_id: post.id}}, nil)

    assert {:ok, %{entries: [%{artiment: %{upvotes_count: 1}}]}} =
             CMS.SearchArtiments.search(query)

    # A late unversioned external response can arrive after the latest write.
    assert {:ok, _} = CMS.SearchArtiments.platform().update_metrics([{key, %{upvotes_count: 0}}])

    assert {:ok, %{entries: [%{artiment: %{upvotes_count: 0}}]}} =
             CMS.SearchArtiments.search(query)

    Repo.update_all(from(k in DocumentKey, where: k.resource_identity == ^post.id),
      set: [updated_at: ~U[1900-01-01 00:00:00Z]]
    )

    assert {:ok, _} = Publications.enqueue_due_reconciliations()
    flush_publications(:search, post.id)

    assert {:ok, %{entries: [%{artiment: %{upvotes_count: 1}}]}} =
             CMS.SearchArtiments.search(query)
  end

  test "Ticket 对 25 个无引用来源一次集合读取并精确确认" do
    {community, first, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    articles = [first | for(_ <- 1..24, do: elem(mock_article(:post, community, owner), 1))]

    for article <- articles,
        do: assert({:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate()))

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 25
    ref = make_ref()
    pid = self()
    handler = {__MODULE__, ref}
    telemetry = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]

    :ok =
      :telemetry.attach(
        handler,
        telemetry,
        fn _, _, metadata, _ -> if self() == pid, do: send(pid, {ref, metadata.query}) end,
        nil
      )

    try do
      assert {:ok, [_]} = Effects.run(:ticket)
      queries = drain(ref, [])
      assert Enum.count(queries, &(&1 =~ "SELECT" and &1 =~ "ticket_feedback_paths")) == 1
      assert Enum.count(queries, &(&1 =~ "SELECT" and &1 =~ "ticket_interaction_intents")) == 1
    after
      :telemetry.detach(handler)
    end

    ids = Enum.map(articles, & &1.id)

    assert Repo.aggregate(
             from(t in ConsumerTodo,
               where: t.consumer == "ticket" and t.target_ref in ^ids and t.status == :done
             ),
             :count
           ) == 25
  end

  test "同批收藏新增和撤销只保留当前事实的通知和净成就" do
    {_community, article, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    assert {:ok, _} = CMS.Interactions.collect(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_collect(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.collect(article, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 3
    assert {:ok, _} = Effects.run(:achievement)
    assert {:ok, _} = Effects.run(:notification)

    assert %{articles_collects_count: 1} = Repo.get_by!(Achievement, user_id: owner.id)

    assert %{from_users_count: 1} =
             Repo.get_by!(Notice, user_id: owner.id, article_id: article.id, type: :collect)

    assert Repo.aggregate(
             from(t in ConsumerTodo,
               where:
                 t.target_ref == ^article.id and t.consumer in ["achievement", "notification"] and
                   t.status == :done
             ),
             :count
           ) == 6

    assert {:ok, _} = CMS.Interactions.undo_collect(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Effects.run(:achievement)
    assert {:ok, _} = Effects.run(:notification)
    assert %{articles_collects_count: 0} = Repo.get_by!(Achievement, user_id: owner.id)
    refute Repo.get_by(Notice, user_id: owner.id, article_id: article.id, type: :collect)
  end

  test "收藏撤销先于新增消费，净成就和通知不复活" do
    {_community, article, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    assert {:ok, _} = CMS.Interactions.collect(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_collect(article, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 2
    alias CMS.Interactions.Model.InteractionEvent

    add =
      Repo.get_by!(InteractionEvent, stable_target_ref: article.id, type: :collect, action: :add)

    Repo.update_all(
      from(t in ConsumerTodo,
        where: t.event_id == ^add.id and t.consumer in ["achievement", "notification"]
      ),
      set: [available_at: DateTime.add(DateTime.utc_now(:second), 60, :second)]
    )

    assert {:ok, _} = Effects.run(:achievement)
    assert {:ok, _} = Effects.run(:notification)

    removed =
      Repo.get_by!(InteractionEvent,
        stable_target_ref: article.id,
        type: :collect,
        action: :remove
      )

    assert %{status: :done} =
             Repo.get_by!(ConsumerTodo, event_id: removed.id, consumer: "achievement")

    assert %{status: :pending} =
             Repo.get_by!(ConsumerTodo, event_id: add.id, consumer: "achievement")

    Repo.update_all(from(t in ConsumerTodo, where: t.event_id == ^add.id),
      set: [available_at: DateTime.utc_now(:second)]
    )

    assert {:ok, _} = Effects.run(:achievement)
    assert {:ok, _} = Effects.run(:notification)

    count =
      Repo.one(
        from(a in Achievement, where: a.user_id == ^owner.id, select: a.articles_collects_count)
      ) || 0

    assert count == 0
    refute Repo.get_by(Notice, user_id: owner.id, article_id: article.id, type: :collect)
  end

  # notice_id 和 user_id 都是整数。按实际 INSERT 列序归属，避免其他通知的编号碰撞。
  defp actor_batches(ref, notice_id) do
    receive do
      {^ref, sql, params} ->
        [_, header] = Regex.run(~r/notice_actors" \(([^)]+)\) VALUES /, sql)
        columns = String.split(header, ",")
        notice_column = Enum.find_index(columns, &(&1 == ~s("notice_id")))
        user_column = Enum.find_index(columns, &(&1 == ~s("user_id")))

        actors =
          params
          |> Enum.chunk_every(length(columns))
          |> Enum.filter(&(Enum.fetch!(&1, notice_column) == notice_id))
          |> Enum.map(&Enum.fetch!(&1, user_column))

        if actors == [] do
          actor_batches(ref, notice_id)
        else
          [actors | actor_batches(ref, notice_id)]
        end
    after
      0 -> []
    end
  end

  defp captured_cache_requests(requests) do
    receive do
      {:interaction_cache_tags, tags} -> captured_cache_requests([tags | requests])
    after
      0 -> requests
    end
  end

  defp flush_publications(role, target_ref) do
    for _ <- 1..8 do
      assert {:ok, _} = Publications.run(role)
    end

    consumer = Atom.to_string(role)

    refute Repo.exists?(
             from(p in ConsumerProgress,
               where:
                 p.target_ref == ^target_ref and p.consumer == ^consumer and
                   p.requested > p.applied
             )
           )
  end

  defp drain(ref, queries) do
    receive do
      {^ref, query} -> drain(ref, [query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  defp publish_ticket(community, post) do
    {:ok, admin} = db_insert(:user)

    grant_community_permissions(
      community,
      admin,
      ~w(ticket.create ticket.link_source ticket.read_internal ticket.update ticket.transition ticket.assign ticket.manage_case ticket.manage_visibility)
    )

    assert {:ok, ticket} =
             CMS.Tickets.create_from_post(
               community,
               post.id,
               %{title: "Async feedback", digest: "Fixture"},
               admin,
               Ecto.UUID.generate()
             )

    assert {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, admin)

    assert {:ok, _} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Reviewed",
               draft.working_copy_revision,
               draft.lifecycle_version,
               draft.workflow_version,
               admin,
               Ecto.UUID.generate(),
               draft.publication_preview
             )

    drain_ticket(community.id)
  end

  defp grant_community_permissions(community, user, permissions) do
    grants = Map.new(permissions, &{&1, true})

    %CMS.Model.CommunityAdmin{}
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: user.id,
      community_id: community.id,
      permissions: grants
    })
    |> Repo.insert!()
  end

  defp drain_ticket(community_id) do
    alias CMS.Tickets.{InteractionIntents, Model.InteractionIntent}

    for id <-
          Repo.all(
            from(c in InteractionIntent,
              where: c.community_id == ^community_id,
              order_by: c.id,
              select: c.id
            )
          ) do
      assert {:ok, _} = InteractionIntents.consume(community_id, id)
    end
  end
end
