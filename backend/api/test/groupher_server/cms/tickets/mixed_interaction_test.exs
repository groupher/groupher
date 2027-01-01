defmodule GroupherServer.Test.CMS.Tickets.MixedInteractionTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{CMS, Repo, Test}
  alias Test.PostUpvoteFixture
  alias CMS.Model.{Article, CommunityAdmin}
  alias CMS.Model.Interaction.RoaringBitmap
  alias CMS.Tickets.{InteractionIntents, FeedbackProjection}
  alias CMS.Tickets.Model.{InteractionIntent, FeedbackSummary}

  require RoaringBitmap

  @diagnostic_key {__MODULE__, :diagnostic}

  setup tags do
    if Application.get_env(:groupher_server, :mixed_interaction_diagnostics, false) do
      owner = self()
      counters = :atomics.new(5, signed: false)
      handler = {__MODULE__, make_ref()}
      started = System.monotonic_time()
      Process.put(@diagnostic_key, counters)

      identity = %{
        test: Atom.to_string(tags.test),
        database: Repo.config()[:database],
        system_pid: System.pid()
      }

      IO.puts("MIXED_DIAG_START " <> JSON.encode!(identity))

      :ok =
        :telemetry.attach(
          handler,
          Repo.config()[:telemetry_prefix] ++ [:query],
          &__MODULE__.record_diagnostic_sql/4,
          {owner, counters}
        )

      on_exit(fn ->
        :telemetry.detach(handler)

        summary =
          diagnostic_snapshot(counters)
          |> Map.merge(identity)
          |> Map.put(
            :wall_us,
            System.convert_time_unit(System.monotonic_time() - started, :native, :microsecond)
          )

        IO.puts("MIXED_DIAG_CASE " <> JSON.encode!(summary))
      end)
    end

    :ok
  end

  @doc false
  def record_diagnostic_sql(_event, times, _metadata, {owner, counters}) do
    if self() == owner do
      :atomics.add(counters, 1, 1)

      for {key, index} <- [query_time: 2, queue_time: 3, decode_time: 4] do
        value = Map.get(times, key)
        if is_integer(value) and value >= 0, do: :atomics.add(counters, index, value)
      end

      value = Map.get(times, :query_time, 0) || 0

      if is_integer(value) and value >= 0 do
        :atomics.put(counters, 5, max(value, :atomics.get(counters, 5)))
      end
    end
  end

  defp diagnostic_snapshot(counters) do
    micros = fn index ->
      System.convert_time_unit(:atomics.get(counters, index), :native, :microsecond)
    end

    %{
      sql_count: :atomics.get(counters, 1),
      query_us: micros.(2),
      queue_us: micros.(3),
      decode_us: micros.(4),
      max_query_us: micros.(5)
    }
  end

  defp diagnostic_phase(phase, run) do
    case Process.get(@diagnostic_key) do
      nil ->
        run.()

      counters ->
        before = diagnostic_snapshot(counters)
        started = System.monotonic_time()
        IO.puts("MIXED_DIAG_PHASE " <> JSON.encode!(%{phase: phase, event: :start}))

        try do
          run.()
        after
          current = diagnostic_snapshot(counters)

          summary =
            Map.new(
              [:sql_count, :query_us, :queue_us, :decode_us],
              &{&1, current[&1] - before[&1]}
            )
            |> Map.merge(%{
              phase: phase,
              event: :finish,
              wall_us:
                System.convert_time_unit(System.monotonic_time() - started, :native, :microsecond)
            })

          IO.puts("MIXED_DIAG_PHASE " <> JSON.encode!(summary))
        end
    end
  end

  test "a Post and a Doc comment share current users across two cards and enforce each source's roster grant" do
    {community, post, _, post_author} = mock_article(:post)
    # mock_article 为发布夹具授予全局权限，本用例需要普通文章作者。
    Repo.delete_all(
      from(p in GroupherServer.Passport.Model.GlobalPassport, where: p.user_id == ^post_author.id)
    )

    {:ok, doc_author} = db_insert(:user)
    {_, doc, _, _} = mock_article(:doc, community, doc_author)
    {:ok, admin} = db_insert(:user)
    {:ok, lin} = db_insert(:user)
    {:ok, mei} = db_insert(:user)
    {:ok, yan} = db_insert(:user)
    {:ok, comment} = CMS.Comments.create_comment(:doc, doc, mock_comment(), doc_author, uuid())

    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      user_id: admin.id,
      community_id: community.id,
      permissions:
        Map.new(
          ~w(ticket.create ticket.link_source ticket.read_internal ticket.manage_visibility),
          &{&1, true}
        )
    })
    |> Repo.insert!()

    comment_path = %{
      parent_thread: :doc,
      parent_number: doc.inner_id,
      comment_number: comment.inner_id
    }

    both = publish_sources(community, post, comment_path, admin, true)
    only_comment = publish_sources(community, post, comment_path, admin, false)

    assert {:ok, _} = CMS.Interactions.upvote(post, lin, uuid())
    assert {:ok, _} = CMS.Interactions.upvote(comment, lin, uuid())
    assert {:ok, _} = CMS.Interactions.emotion(post, :heart, mei, uuid())
    assert {:ok, _} = CMS.Interactions.emotion(post, :heart, lin, uuid())
    assert {:ok, _} = CMS.Comments.reply_comment(comment, mock_comment("Doc reply"), yan, uuid())
    drain(community)

    assert_card(community, both, [lin, mei, yan], lin)
    assert_card(community, only_comment, [lin, yan], lin)

    assert {:ok, %{entries: entries}} =
             CMS.Tickets.feedback_page(
               :sources,
               community,
               %{ticket_number: both.inner_id},
               doc_author
             )

    assert [%{can_read_participants: false}] = Enum.filter(entries, &(&1.source_type == :post))

    assert [%{source_ref: ref, can_read_participants: true} = entry] =
             Enum.filter(entries, &(&1.source_type == :comment))

    assert ref == CMS.SearchArtiments.Artiment.comment_ref(:doc, doc.id, comment.inner_id)
    assert {entry.parent_number, entry.comment_number} == {doc.inner_id, comment.inner_id}

    post_roster = %{
      ticket_number: both.inner_id,
      source: %{source_type: :post, source_ref: to_string(post.inner_id)}
    }

    comment_roster = %{
      ticket_number: both.inner_id,
      source: %{source_type: :comment, source_ref: ref}
    }

    directory = fn args, actor ->
      CMS.Tickets.feedback_page(:participants, community, args, actor)
    end

    assert {:ok, %{entries: post_users}} = directory.(post_roster, post_author)
    assert MapSet.new(Enum.map(post_users, & &1.login)) == MapSet.new([lin.login, mei.login])
    assert Enum.find(post_users, &(&1.login == lin.login)).reasons == [:upvote, :emotion]
    assert {:error, _} = directory.(comment_roster, post_author)
    assert {:error, _} = directory.(post_roster, doc_author)
    assert {:error, _} = directory.(comment_roster, admin)
    assert {:ok, %{entries: comment_users}} = directory.(comment_roster, doc_author)

    assert Map.new(comment_users, &{&1.login, &1.reasons}) == %{
             lin.login => [:upvote],
             yan.login => [:comment]
           }

    # 撤回评论上的赞，同一账号只从没有另一项有效互动的卡片退出。
    assert {:ok, _} = CMS.Interactions.undo_upvote(comment, lin, uuid())
    drain(community)
    assert_card(community, both, [lin, mei, yan], lin)
    assert_card(community, only_comment, [yan], lin)
    assert {:ok, _} = CMS.Interactions.undo_upvote(post, lin, uuid())
    assert {:ok, _} = CMS.Interactions.undo_emotion(post, :heart, lin, uuid())
    drain(community)
    assert_card(community, both, [mei, yan], lin)

    # 再加一位评论点赞者，生成一个确实还有下一页的旧名单游标。
    assert {:ok, _} = CMS.Interactions.upvote(comment, mei, uuid())
    drain(community)
    paged = Map.put(comment_roster, :pagi, %{cursor: %{first: 1}})
    assert {:ok, %{page_info: %{end_cursor: cursor}}} = directory.(paged, doc_author)
    assert is_binary(cursor)
    next = put_in(paged, [:pagi, :cursor, :after], cursor)

    article = Repo.get!(Article, doc.id)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article) do
                 CMS.Articles.Lifecycle.apply_review_block(lifecycle, %{
                   operation_ref: uuid(),
                   type: :manual_hold,
                   scope_key: "community:#{community.id}",
                   source_ref: "mixed-ticket-#{doc.id}",
                   source: :human,
                   actor: admin,
                   applied_at: DateTime.utc_now(:second)
                 })
               end
             end)

    assert {:error, _} = directory.(next, doc_author)
    assert {:error, _} = CMS.Tickets.public_ticket(community, only_comment.inner_id)
    drain(community)
    assert_card(community, both, [mei], lin)
    assert {:error, _} = directory.(next, doc_author)
  end

  defp publish_sources(community, post, comment_path, admin, keep_post?) do
    diagnostic_phase(:publish_sources, fn ->
      do_publish_sources(community, post, comment_path, admin, keep_post?)
    end)
  end

  defp do_publish_sources(community, post, comment_path, admin, keep_post?) do
    assert {:ok, ticket} =
             CMS.Tickets.create_from_post(
               community,
               post.id,
               %{title: "Mixed #{uuid()}", digest: "Sources"},
               admin,
               uuid()
             )

    assert {:ok, linked} =
             CMS.Tickets.link_source(
               community,
               ticket.id,
               :comment,
               comment_path,
               ticket.workflow_version,
               admin,
               uuid()
             )

    if not keep_post? do
      post_link = Enum.find(linked.sources, &(&1.type == :post))

      assert {:ok, _} =
               CMS.Tickets.unlink_source(
                 community,
                 ticket.id,
                 post_link.id,
                 linked.workflow_version,
                 admin,
                 uuid()
               )
    end

    assert {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, admin)

    assert {:ok, _} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Approved",
               draft.working_copy_revision,
               draft.lifecycle_version,
               draft.workflow_version,
               admin,
               uuid(),
               draft.publication_preview
             )

    assert {:ok, published} = CMS.Tickets.internal_ticket(community, ticket.id, admin)
    published
  end

  defp assert_card(community, card, expected, checked_user) do
    scope = FeedbackProjection.ticket(card.id)
    expected_ids = MapSet.new(expected, & &1.id)

    {count, size, contains} =
      Repo.one!(
        from(s in FeedbackSummary,
          where: s.community_id == ^community.id and s.scope == ^scope,
          select:
            {s.participants_count, RoaringBitmap.cardinality(s.interaction_user_ids),
             RoaringBitmap.contains(s.interaction_user_ids, ^checked_user.id)}
        )
      )

    assert count == MapSet.size(expected_ids)
    assert size == count
    assert contains == MapSet.member?(expected_ids, checked_user.id)

    assert {:ok, summaries} =
             diagnostic_phase(:card_metrics, fn ->
               CMS.Tickets.feedback_summaries(community, [card.id])
             end)

    assert %{state: :ready, participants_count: ^count, preview_users: users} =
             summaries[card.id].participation

    assert MapSet.new(users, & &1.login) == MapSet.new(expected, & &1.login)
  end

  defp drain(community) do
    diagnostic_phase(:drain, fn -> do_drain(community) end)
  end

  defp do_drain(community) do
    PostUpvoteFixture.project!(community)

    from(c in InteractionIntent,
      where: c.community_id == ^community.id,
      order_by: c.id,
      select: c.id
    )
    |> Repo.all()
    |> Enum.each(fn id -> assert {:ok, :pass} = InteractionIntents.consume(community.id, id) end)
  end

  defp uuid, do: Ecto.UUID.generate()
end
