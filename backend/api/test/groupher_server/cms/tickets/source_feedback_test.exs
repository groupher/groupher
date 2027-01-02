defmodule GroupherServer.Test.CMS.Tickets.SourceFeedbackTest do
  @moduledoc false

  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"
  import Ecto.Query

  alias GroupherServer.{CMS, Repo, Test}
  alias Test.PostUpvoteFixture
  alias CMS.Gate.RateLimit.Publish.Model.PublishThrottle

  alias CMS.Model.{
    ArticleLifecycle,
    ArticleStats,
    CommentLifecycle,
    CommunityAdmin,
    TicketState
  }

  setup tags do
    {community, p1, _attrs, lin} = mock_article(:post, preload: [author: :user])
    prepare_fixture(tags[:fixture], community, p1, lin)
  end

  defp prepare_fixture(:post, _, p1, _), do: {:ok, %{p1: p1}}

  defp prepare_fixture(:reply, community, post, _) do
    {:ok, zhou} = db_insert(:user)
    {:ok, wu} = db_insert(:user)
    root1 = create_root(post, zhou)
    {:ok, _reply} = CMS.Comments.reply_comment(root1, mock_comment("P1 reply"), wu, uuid())
    {:ok, %{community: community, root1: root1, wu: wu}}
  end

  defp prepare_fixture(:first_reaction, community, _, lin) do
    {:ok, wu} = db_insert(:user)
    {:ok, admin} = db_insert(:user)
    grant_community_permissions(community, admin, ticket_permissions())
    {:ok, %{community: community, lin: lin, wu: wu, admin: admin}}
  end

  defp prepare_fixture(:linked, community, p1, _) do
    admin = ticket_admin(community)
    {:ok, wu} = db_insert(:user)
    {^community, p2, _attrs, ^wu} = mock_article(:post, community, wu)
    {:ok, create_linked_tickets(community, p1, admin, p2)}
  end

  defp prepare_fixture(:sources, community, p1, lin) do
    {:ok, prepare_sources(community, p1, lin, source_users())}
  end

  defp prepare_fixture(nil, community, p1, lin) do
    users = source_users()
    admin = ticket_admin(community)
    sources = prepare_sources(community, p1, lin, users)
    tickets = create_linked_tickets(community, p1, admin, sources.p2)
    {:ok, Map.merge(sources, tickets)}
  end

  defp ticket_admin(community) do
    {:ok, admin} = db_insert(:user)
    grant_community_permissions(community, admin, ticket_permissions())
    admin
  end

  defp source_users do
    {:ok, zhou} = db_insert(:user)
    {:ok, wu} = db_insert(:user)
    {:ok, chen} = db_insert(:user)
    {:ok, ye} = db_insert(:user)
    {:ok, zhao} = db_insert(:user)

    %{zhou: zhou, wu: wu, chen: chen, ye: ye, zhao: zhao}
  end

  defp prepare_sources(community, p1, lin, users) do
    %{zhou: zhou, wu: wu, chen: chen, ye: ye, zhao: zhao} = users
    {^community, p2, _attrs, ^wu} = mock_article(:post, community, wu)

    root1 = create_root(p1, zhou)

    {:ok, _root2} =
      CMS.Comments.create_comment(:post, p1, mock_comment("P1 root two"), zhou, uuid())

    {:ok, _reply} = CMS.Comments.reply_comment(root1, mock_comment("P1 reply"), wu, uuid())

    {:ok, _p2_comment} =
      CMS.Comments.create_comment(:post, p2, mock_comment("P2 comment"), lin, uuid())

    {:ok, hidden_comment} =
      CMS.Comments.create_comment(:post, p1, mock_comment("hidden"), zhao, uuid())

    hide_comment(hidden_comment)

    {:ok, _} = CMS.Interactions.upvote(p1, chen, uuid())
    {:ok, _} = CMS.Interactions.upvote(p1, zhou, uuid())
    {:ok, _} = CMS.Interactions.emotion(p1, :heart, chen, uuid())
    {:ok, _} = CMS.Interactions.upvote(p2, ye, uuid())
    {:ok, _} = CMS.Interactions.emotion(p2, :heart, ye, uuid())
    PostUpvoteFixture.project!(community)

    set_views(p1, 90)
    set_views(p2, 60)

    Map.merge(users, %{community: community, root1: root1, p1: p1, p2: p2, lin: lin})
  end

  defp create_linked_tickets(community, p1, admin, p2) do
    ticket_a = create_and_publish_ticket(community, p1, admin)
    link_second_source(community, ticket_a, p2, admin)
    ticket_b = create_and_publish_ticket(community, p1, admin)
    %{community: community, p1: p1, admin: admin, ticket_a: ticket_a, ticket_b: ticket_b}
  end

  defp link_second_source(community, ticket_a, p2, admin) do
    state = Repo.get!(TicketState, ticket_a.id)

    {:ok, _} =
      CMS.Tickets.link_source(
        community,
        ticket_a.id,
        :post,
        p2.id,
        state.workflow_version,
        admin,
        uuid()
      )
  end

  test "a new Post commenter stays pending through the handoff and changes only linked Tickets",
       ctx do
    drain(ctx.community)
    tickets = [ctx.ticket_a.id, ctx.ticket_b.id]
    {:ok, before} = CMS.Tickets.feedback_summaries(ctx.community, tickets)
    expected = before[ctx.ticket_a.id].participation.participants_count + 1

    {:ok, user} = db_insert(:user)

    {:ok, _} =
      CMS.Comments.create_comment(:post, ctx.p2, mock_comment("first interaction"), user, uuid())

    {:ok, submitted} = CMS.Tickets.feedback_summaries(ctx.community, tickets)
    assert submitted[ctx.ticket_a.id].participation.state == :pending
    assert submitted[ctx.ticket_b.id].participation == before[ctx.ticket_b.id].participation

    event =
      CMS.Comments.PostCreated.pending_ticket_changes()
      |> where([e], e.resource_id == ^ctx.p2.id)
      |> Repo.one!()

    assert {:ok, :applied} = CMS.Comments.PostCreated.project(event)
    assert {:ok, :already_applied} = CMS.Comments.PostCreated.project(event)
    {:ok, handed_off} = CMS.Tickets.feedback_summaries(ctx.community, tickets)
    assert handed_off[ctx.ticket_a.id].participation.state == :pending
    drain(ctx.community)

    {:ok, done} = CMS.Tickets.feedback_summaries(ctx.community, tickets)
    assert %{state: :ready, participants_count: ^expected} = done[ctx.ticket_a.id].participation
    assert done[ctx.ticket_b.id].participation == before[ctx.ticket_b.id].participation
  end

  @tag fixture: :first_reaction
  test "a source with views and comments stays visible before its first reaction", ctx do
    {_, post, _, _} = mock_article(:post, ctx.community, ctx.lin)
    assert {:ok, _} = CMS.Comments.create_comment(:post, post, mock_comment(), ctx.wu, uuid())
    set_views(post, 17)
    ticket = create_and_publish_ticket(ctx.community, post, ctx.admin)
    drain(ctx.community)

    refute Repo.exists?(from(r in CMS.Model.PostReactionInfo, where: r.article_id == ^post.id))

    assert {:ok, %{metrics: %{upvotes: 0, comments: 1, views: 17}}} =
             CMS.Tickets.post_feedback(ctx.community, post.id)

    assert {:ok, %{entries: [%{upvotes_count: 0, comments_count: 1, views: 17}]}} =
             CMS.Tickets.feedback_page(:sources, ctx.community, %{ticket_number: number(ticket)})

    assert_metrics(ctx.community, ticket, {0, 1, 17, 1})
  end

  @tag fixture: :sources
  test "P1 counts only commenters, replies, upvotes and emotions", %{
    community: community,
    p1: p1,
    lin: lin,
    zhou: zhou,
    wu: wu,
    chen: chen,
    zhao: zhao
  } do
    assert {:ok, source} = CMS.Tickets.post_feedback(community, p1.id)

    assert source.type == :post
    assert source.post_id == p1.id
    assert source.metrics == %{upvotes: 2, comments: 3, views: 90}

    reasons = participant_reasons(source)
    user_ids = Map.keys(reasons) |> Enum.sort()

    assert user_ids == Enum.sort([zhou.id, wu.id, chen.id])
    refute Map.has_key?(reasons, lin.id)
    assert reasons[zhou.id] == [:comment, :upvote]
    assert reasons[wu.id] == [:comment]
    assert reasons[chen.id] == [:upvote, :emotion]
    refute Map.has_key?(reasons, zhao.id)
  end

  @tag fixture: :sources
  test "P2 excludes authors without a public interaction", %{
    community: community,
    p2: p2,
    lin: lin,
    wu: wu,
    ye: ye
  } do
    assert {:ok, source} = CMS.Tickets.post_feedback(community, p2.id)

    assert source.metrics == %{upvotes: 1, comments: 1, views: 60}

    reasons = participant_reasons(source)

    refute Map.has_key?(reasons, wu.id)
    assert reasons[lin.id] == [:comment]
    assert reasons[ye.id] == [:upvote, :emotion]
  end

  test "Ticket A unions P1 and P2 and Ticket B remains on P1", %{
    community: community,
    ticket_a: ticket_a,
    ticket_b: ticket_b,
    lin: lin,
    zhou: zhou,
    wu: wu,
    chen: chen,
    ye: ye
  } do
    assert {:ok, a} = CMS.Tickets.ticket_feedback(community, ticket_a.id)
    assert a.source_count == 2
    assert a.metrics == %{upvotes: 3, comments: 4, views: 150}

    a_reasons = participant_reasons(a)

    assert a_reasons[lin.id] == [:comment]
    assert a_reasons[zhou.id] == [:comment, :upvote]
    assert a_reasons[wu.id] == [:comment]
    assert a_reasons[chen.id] == [:upvote, :emotion]
    assert a_reasons[ye.id] == [:upvote, :emotion]

    assert {:ok, b} = CMS.Tickets.ticket_feedback(community, ticket_b.id)
    assert b.source_count == 1
    assert b.metrics == %{upvotes: 2, comments: 3, views: 90}

    b_reasons = participant_reasons(b)

    refute Map.has_key?(b_reasons, lin.id)
    assert b_reasons[zhou.id] == [:comment, :upvote]
    assert b_reasons[wu.id] == [:comment]
    assert b_reasons[chen.id] == [:upvote, :emotion]
    refute Map.has_key?(b_reasons, ye.id)
  end

  @tag fixture: :linked
  test "the same Post is discoverable from both Tickets", %{
    community: community,
    p1: p1,
    ticket_a: ticket_a,
    ticket_b: ticket_b
  } do
    assert {:ok, tickets} = CMS.Tickets.linked_tickets(community, p1.id)
    assert MapSet.new(Enum.map(tickets, & &1.ticket_id)) == MapSet.new([ticket_a.id, ticket_b.id])
  end

  test "hiding one source removes it without changing Ticket B", %{
    community: community,
    p2: p2,
    ticket_a: ticket_a,
    ticket_b: ticket_b,
    zhou: zhou,
    wu: wu,
    chen: chen
  } do
    set_lifecycle(p2, :draft)

    assert {:ok, a} = CMS.Tickets.ticket_feedback(community, ticket_a.id)
    assert a.source_count == 1
    assert a.metrics == %{upvotes: 2, comments: 3, views: 90}

    assert Map.keys(participant_reasons(a)) |> Enum.sort() ==
             Enum.sort([zhou.id, wu.id, chen.id])

    assert {:ok, b} = CMS.Tickets.ticket_feedback(community, ticket_b.id)
    assert b.source_count == 1
    assert b.metrics == %{upvotes: 2, comments: 3, views: 90}

    set_lifecycle(p2, :published)
  end

  @tag fixture: :post
  test "a Post outside the Community cannot be read as feedback", %{p1: p1} do
    {other_community, _post, _attrs, _user} = mock_article(:post)

    assert {:error, _reason} = CMS.Tickets.post_feedback(other_community, p1.id)
  end

  test "a Post bound to another Community is readable there without leaking back", %{
    community: community,
    p1: p1,
    admin: admin
  } do
    {:ok, destination} = mock_community(admin)
    grant_community_permissions(destination, admin, ticket_permissions())

    article = Repo.get!(CMS.Model.Article, p1.id)

    assert {:ok, _binding} =
             Repo.transact_result(fn ->
               CMS.Articles.BindingPersist.mirror(article, destination, Ecto.UUID.generate())
             end)

    ticket = create_and_publish_ticket(destination, p1, admin)

    assert {:ok, source} = CMS.Tickets.post_feedback(destination, p1.id)
    assert source.metrics == %{upvotes: 2, comments: 3, views: 90}

    assert {:ok, feedback} = CMS.Tickets.ticket_feedback(destination, ticket.id)
    assert feedback.source_count == 1
    assert feedback.metrics == %{upvotes: 2, comments: 3, views: 90}

    assert {:ok, _source} = CMS.Tickets.post_feedback(community, p1.id)
  end

  test "the durable projection converges to the public facts and withdraws only the last reason",
       ctx do
    alias CMS.Tickets.FeedbackProjection
    alias CMS.Tickets.Model.{FeedbackMember, FeedbackSummary}

    count = fn scope ->
      Repo.get_by!(FeedbackSummary, community_id: ctx.community.id, scope: scope).participants_count
    end

    drain(ctx.community)
    a = FeedbackProjection.ticket(ctx.ticket_a.id)
    b = FeedbackProjection.ticket(ctx.ticket_b.id)
    assert {count.(a), count.(b), count.("board")} == {5, 3, 5}

    assert {:ok, _} = CMS.Interactions.undo_upvote(ctx.p1, ctx.chen, uuid())
    drain(ctx.community)
    assert count.(a) == 5

    assert Repo.get_by!(FeedbackMember,
             community_id: ctx.community.id,
             scope: FeedbackProjection.post(ctx.p1.id),
             user_id: ctx.chen.id
           ).reasons == ["emotion"]

    assert {:ok, _} = CMS.Interactions.undo_emotion(ctx.p1, :heart, ctx.chen, uuid())
    drain(ctx.community)
    assert {count.(a), count.(b), count.("board")} == {4, 2, 4}
  end

  test "withdrawing on a shared source only removes the voter from cards with no remaining reason",
       ctx do
    alias CMS.Model.Interaction.RoaringBitmap
    alias CMS.Tickets.{FeedbackProjection, Model.FeedbackSummary}
    require RoaringBitmap

    membership = fn ticket ->
      scope = FeedbackProjection.ticket(ticket.id)

      Repo.one!(
        from(s in FeedbackSummary,
          where: s.community_id == ^ctx.community.id and s.scope == ^scope,
          select:
            {s.participants_count, RoaringBitmap.contains(s.interaction_user_ids, ^ctx.chen.id),
             RoaringBitmap.cardinality(s.interaction_user_ids)}
        )
      )
    end

    assert {:ok, _} = CMS.Interactions.upvote(ctx.p2, ctx.chen, uuid())
    drain(ctx.community)
    assert membership.(ctx.ticket_a) == {5, true, 5}
    assert membership.(ctx.ticket_b) == {3, true, 3}
    assert {:ok, _} = CMS.Interactions.undo_upvote(ctx.p1, ctx.chen, uuid())
    assert {:ok, _} = CMS.Interactions.undo_emotion(ctx.p1, :heart, ctx.chen, uuid())
    drain(ctx.community)
    assert membership.(ctx.ticket_a) == {5, true, 5}
    assert membership.(ctx.ticket_b) == {2, false, 2}

    refute Repo.exists?(
             from(m in CMS.Tickets.Model.FeedbackMember,
               where: m.community_id == ^ctx.community.id and like(m.scope, "ticket:%")
             )
           )
  end

  @tag fixture: :reply
  test "direct replies count on their comment source and a hidden target contributes no users",
       ctx do
    facts = fn ->
      CMS.current_interaction_facts(
        ctx.community.id,
        {:comment, :post, ctx.root1.id}
      )
      |> Repo.all()
    end

    assert facts.() == [%{user_id: ctx.wu.id, method: "comment", emotion: nil}]
    hide_comment(ctx.root1)
    assert facts.() == []
  end

  test "directory cursors bind the community, Ticket, reason and member revision", ctx do
    c = ctx.community

    assert {:ok, %{tickets_count: 2, participation: %{state: :pending, participants_count: nil}}} =
             CMS.Tickets.board_feedback(c)

    drain(c)

    assert {:ok,
            %{
              source_count: 2,
              participation: %{state: :ready, participants_count: 5, preview_users: preview}
            }} = CMS.Tickets.board_feedback(c)

    assert length(preview) == 5

    assert {:ok, %{entries: [p1, _], total_count: 2}} =
             CMS.Tickets.feedback_page(:sources, c, %{})

    assert p1.participation.participants_count == 3
    assert p1.participation.preview_users == []
    assert p1.upvotes_count == 2
    source = %{source_type: :post, source_ref: p1.source_ref}

    assert {:ok, %{total_count: 2}} =
             CMS.Tickets.feedback_page(:source_tickets, c, %{source: source})

    args = %{source: source, reason: :comment, pagi: %{cursor: %{first: 1}}}

    assert {:error, %{reason: :permission_denied}} =
             CMS.Tickets.feedback_page(:participants, c, args)

    assert {:error, %{reason: :permission_denied}} =
             CMS.Tickets.feedback_page(:participants, c, args, ctx.admin)

    assert {:error, %{reason: :permission_denied}} =
             CMS.Tickets.feedback_page(:participant_sources, c, %{user_ref: "opaque"}, ctx.lin)

    assert {:ok, %{entries: [person], total_count: 2, page_info: %{end_cursor: cursor}}} =
             CMS.Tickets.feedback_page(:participants, c, args, ctx.lin)

    assert :comment in person.reasons
    next = %{args | pagi: %{cursor: %{first: 1, after: cursor}}}
    assert {:ok, %{entries: [other]}} = CMS.Tickets.feedback_page(:participants, c, next, ctx.lin)
    assert other.user_ref != person.user_ref

    assert {:error, _} =
             CMS.Tickets.feedback_page(:participants, c, %{next | reason: :upvote}, ctx.lin)

    assert {:ok, %{entries: personal}} =
             CMS.Tickets.feedback_page(
               :participant_sources,
               c,
               %{source: source, user_ref: person.user_ref},
               ctx.lin
             )

    assert Enum.any?(personal, &(&1.source_ref == p1.source_ref and :comment in &1.reasons))
  end

  test "source visibility is enforced before publication of new member projections", ctx do
    c = ctx.community
    drain(c)
    assert_board(c, 2, 5)
    first = %{ticket_number: number(ctx.ticket_a), pagi: %{cursor: %{first: 1}}}

    assert {:ok, %{page_info: %{end_cursor: cursor}}} =
             CMS.Tickets.feedback_page(:sources, c, first)

    after_first = put_in(first, [:pagi, :cursor, :after], cursor)

    assert {:ok, item} = CMS.Articles.trash(ctx.p1, ctx.lin, community: c)

    assert {:ok, %{state: :pending, entries: nil}} =
             CMS.Tickets.feedback_page(:sources, c, after_first)

    assert Repo.get_by!(ArticleLifecycle, article_id: ctx.ticket_b.id).state == :draft

    assert {:ok,
            %{entries: [remaining], scope_participation: %{state: :pending, preview_users: nil}}} =
             CMS.Tickets.feedback_page(:sources, c, %{})

    assert remaining.source_ref == to_string(ctx.p2.inner_id)
    assert {:error, _} = CMS.Tickets.public_ticket(c, number(ctx.ticket_b))
    drain(c)
    assert_board(c, 1, 2)

    assert {:error, %{reason: :cursor_query_mismatch}} =
             CMS.Tickets.feedback_page(:sources, c, after_first)

    assert_metrics(c, ctx.ticket_a, {1, 1, 60, 2})
    assert_metrics(c, ctx.ticket_b, {0, 0, 0, 0})
    assert {:ok, _} = CMS.Articles.restore_trashed(item.hash_id, ctx.lin)
    drain(c)
    assert_board(c, 1, 5)
    assert_metrics(c, ctx.ticket_a, {3, 4, 150, 5})
    assert {:error, _} = CMS.Tickets.public_ticket(c, number(ctx.ticket_b))
    republish(c, ctx.ticket_b, ctx.admin)
    drain(c)
    assert_board(c, 2, 5)
    assert_metrics(c, ctx.ticket_b, {2, 3, 90, 3})
  end

  test "relink after the final path is removed starts from current identities and reasons", ctx do
    c = ctx.community
    drain(c)
    unlink(c, ctx.ticket_b, ctx.p1, ctx.admin)
    drain(c)
    assert_board(c, 1, 5)
    assert_metrics(c, ctx.ticket_b, {0, 0, 0, 0})
    unlink(c, ctx.ticket_a, ctx.p1, ctx.admin)
    drain(c)
    assert_board(c, 1, 2)
    assert {:ok, _} = CMS.Interactions.undo_upvote(ctx.p1, ctx.chen, uuid())
    assert {:ok, _} = CMS.Interactions.undo_emotion(ctx.p1, :heart, ctx.chen, uuid())

    assert {:ok, _} =
             CMS.Comments.create_comment(
               :post,
               ctx.p1,
               mock_comment("after unlink"),
               ctx.ye,
               uuid()
             )

    state = Repo.get!(TicketState, ctx.ticket_b.id)

    assert {:ok, _} =
             CMS.Tickets.link_source(
               c,
               ctx.ticket_b.id,
               :post,
               ctx.p1.id,
               state.workflow_version,
               ctx.admin,
               uuid()
             )

    republish(c, ctx.ticket_b, ctx.admin)
    drain(c)
    assert_metrics(c, ctx.ticket_b, {1, 4, 90, 3})

    assert {:ok, %{entries: people}} =
             CMS.Tickets.feedback_page(
               :participants,
               c,
               %{
                 ticket_number: number(ctx.ticket_b),
                 source: %{source_type: :post, source_ref: to_string(ctx.p1.inner_id)}
               },
               ctx.lin
             )

    assert Enum.find(people, &(&1.login == ctx.ye.login)).reasons == [:comment]
    refute Enum.any?(people, &(&1.login == ctx.chen.login))
  end

  test "the last public reply is both one comment and one participant", ctx do
    c = ctx.community
    drain(c)

    assert {:ok, root} =
             CMS.Comments.create_comment(
               :post,
               ctx.p1,
               mock_comment("another root"),
               ctx.zhou,
               uuid()
             )

    assert {:ok, reply} =
             CMS.Comments.reply_comment(root, mock_comment("only contribution"), ctx.zhao, uuid())

    drain(c)
    assert_metrics(c, ctx.ticket_b, {2, 5, 90, 4})
    hide_comment(reply)
    drain(c)
    assert_metrics(c, ctx.ticket_b, {2, 4, 90, 3})
  end

  test "six preview users match the public first page, and revisions only follow this scope",
       ctx do
    c = ctx.community

    for _i <- 1..4 do
      {:ok, guest} = db_insert(:user)
      assert {:ok, _} = CMS.Interactions.upvote(ctx.p1, guest, uuid())
    end

    drain(c)
    b = number(ctx.ticket_b)

    args = %{
      ticket_number: b,
      source: %{source_type: :post, source_ref: to_string(ctx.p1.inner_id)},
      pagi: %{cursor: %{first: 6}}
    }

    assert {:ok, page} = CMS.Tickets.feedback_page(:participants, c, args, ctx.lin)
    assert length(page.entries) == 6
    assert page.total_count == 7
    refs = Enum.map(page.entries, & &1.user_ref)
    assert refs == Enum.sort(refs)
    assert {:ok, summaries} = CMS.Tickets.feedback_summaries(c, [ctx.ticket_b.id])
    preview = summaries[ctx.ticket_b.id].participation.preview_users

    assert refs ==
             Enum.map(preview, fn u ->
               {:ok, ref} = CMS.Snapshot.MemberRef.encode(u)
               ref
             end)

    next = put_in(args, [:pagi, :cursor, :after], page.page_info.end_cursor)
    assert {:ok, %{entries: [last]}} = CMS.Tickets.feedback_page(:participants, c, next, ctx.lin)
    refute last.user_ref in refs
    assert {:ok, _} = CMS.Interactions.upvote(ctx.p2, ctx.zhao, uuid())
    assert {:ok, per_card} = CMS.Tickets.feedback_summaries(c, [ctx.ticket_a.id, ctx.ticket_b.id])
    assert per_card[ctx.ticket_a.id].participation.state == :pending
    assert per_card[ctx.ticket_b.id].participation.state == :ready
    drain(c)
    assert {:ok, %{entries: [^last]}} = CMS.Tickets.feedback_page(:participants, c, next, ctx.lin)
    assert {:ok, _} = CMS.Interactions.upvote(ctx.p1, ctx.zhao, uuid())
    drain(c)

    assert {:error, %{reason: :cursor_query_mismatch}} =
             CMS.Tickets.feedback_page(:participants, c, next, ctx.lin)
  end

  test "replayed interaction and repeated coalesced delivery converge on the current source facts",
       ctx do
    alias CMS.Tickets.{InteractionIntents, Model.InteractionIntent}
    c = ctx.community
    drain(c)
    vote = uuid()
    remove = uuid()
    assert {:ok, _} = CMS.Interactions.upvote(ctx.p1, ctx.zhao, vote)
    assert {:ok, _} = CMS.Interactions.upvote(ctx.p1, ctx.zhao, vote)
    assert {:ok, _} = CMS.Interactions.undo_upvote(ctx.p1, ctx.zhao, remove)

    PostUpvoteFixture.project!(ctx.p1)

    jobs =
      Repo.all(
        from(e in InteractionIntent,
          where: e.community_id == ^c.id and e.user_id == ^ctx.zhao.id,
          order_by: [desc: e.id],
          select: e.id
        )
      )

    assert [id] = jobs
    assert {:ok, :pass} = InteractionIntents.consume(c.id, id)
    assert {:ok, :pass} = InteractionIntents.consume(c.id, id)

    assert_metrics(c, ctx.ticket_b, {2, 3, 90, 3})
    assert_board(c, 2, 5)

    assert {:ok, %{entries: people}} =
             CMS.Tickets.feedback_page(
               :participants,
               c,
               %{
                 ticket_number: number(ctx.ticket_b),
                 source: %{source_type: :post, source_ref: to_string(ctx.p1.inner_id)}
               },
               ctx.lin
             )

    refute Enum.any?(people, &(&1.login == ctx.zhao.login))
  end

  test "GraphQL checks source membership grants on every page and denies cross-source lookups",
       ctx do
    alias CMS.Articles.CoAuthors.Commands.{CreateRequest, DecideRequest, UpdatePermissions}
    alias GroupherServerWeb.Schema

    query = """
    query Roster($community: String!, $source: FeedbackSourceInput, $ticket: Int, $pagi: PagiInput) {
      ticketFeedbackParticipants(community: $community, source: $source, ticketNumber: $ticket, pagi: $pagi) {
        totalCount entries { login } pageInfo { ... on CursorPageInfo { endCursor } }
      }
    }
    """

    drain(ctx.community)

    variables = %{
      "community" => ctx.community.slug,
      "ticket" => number(ctx.ticket_b),
      "source" => %{"sourceType" => "POST", "sourceRef" => to_string(ctx.p1.inner_id)},
      "pagi" => %{"cursor" => %{"first" => 1}}
    }

    run = fn actor, vars ->
      context = if actor, do: %{cur_user: actor}, else: %{}
      assert {:ok, response} = Absinthe.run(query, Schema, variables: vars, context: context)
      response
    end

    {:ok, editor} = db_insert(:user)
    assert %{errors: [_ | _]} = run.(nil, variables)
    assert %{errors: [_ | _]} = run.(ctx.admin, variables)
    assert %{errors: [_ | _]} = run.(editor, variables)

    assert %{data: %{"ticketFeedbackParticipants" => %{"totalCount" => 3}}} =
             run.(ctx.lin, variables)

    assert %{errors: [_ | _]} = run.(ctx.lin, Map.put(variables, "source", nil))

    assert %{errors: [_ | _]} =
             run.(editor, put_in(variables, ["source", "sourceRef"], to_string(ctx.p2.inner_id)))

    article = Repo.get!(CMS.Model.Article, ctx.p1.id)

    grants = %{
      "article.read_draft" => true,
      "article.update" => true,
      "article.insights.delegated_read" => true,
      "article.insights.participants.read" => true
    }

    assert {:ok, request} =
             CreateRequest.execute(article, editor, :invite, grants, ctx.lin, uuid())

    assert {:ok, {_, member}} =
             DecideRequest.execute(
               article,
               request.id,
               request.revision,
               :accept,
               grants,
               editor,
               uuid()
             )

    assert %{data: %{"ticketFeedbackParticipants" => %{"pageInfo" => %{"endCursor" => cursor}}}} =
             run.(editor, variables)

    assert is_binary(cursor)

    assert {:ok, _} =
             UpdatePermissions.execute(
               article,
               member.id,
               member.revision,
               Map.delete(grants, "article.insights.participants.read"),
               ctx.lin,
               uuid()
             )

    assert %{errors: [_ | _]} =
             run.(editor, put_in(variables, ["pagi", "cursor", "after"], cursor))
  end

  test "one anonymous Kanban response isolates pending, failed and ready cards", ctx do
    alias CMS.Tickets.{InteractionIntents, Model.InteractionIntent}
    c = ctx.community
    {_, third_post, _, _} = mock_article(:post, c, ctx.lin)
    independent = create_and_publish_ticket(c, third_post, ctx.admin)
    drain(c)
    # A and B share P1. A also contains P2. Only the new Ticket owns the third Post.
    assert {:ok, _} = CMS.Interactions.upvote(ctx.p2, ctx.zhao, uuid())
    assert {:ok, _} = CMS.Interactions.upvote(third_post, ctx.zhao, uuid())

    PostUpvoteFixture.project!(third_post)

    failed =
      Repo.one!(
        from(e in InteractionIntent,
          where: e.community_id == ^c.id and e.post_id == ^third_post.id,
          select: min(e.id)
        )
      )

    assert {:ok, _} = InteractionIntents.failed(failed)

    query = """
    query TicketKanban($community: String!) {
      ticketKanban(community: $community) {
        todo { entries { innerId feedbackSummary { participation { state participantsCount previewUsers { ref } } } } }
      }
    }
    """

    %{"todo" => %{"entries" => rows}} = gq_query(simu_conn(:guest), query, %{community: c.slug})
    cards = Map.new(rows, &{&1["innerId"], &1["feedbackSummary"]["participation"]})

    assert %{"state" => "UNAVAILABLE", "participantsCount" => nil, "previewUsers" => nil} =
             cards[number(independent)]

    assert %{"state" => "PENDING", "participantsCount" => nil, "previewUsers" => nil} =
             cards[number(ctx.ticket_a)]

    assert %{"state" => "READY", "participantsCount" => 3} = cards[number(ctx.ticket_b)]
  end

  defp create_root(post, author) do
    {:ok, root} =
      CMS.Comments.create_comment(:post, post, mock_comment("P1 root one"), author, uuid())

    root
  end

  defp drain(community) do
    PostUpvoteFixture.project!(community)

    posts =
      from(binding in CMS.Model.ArticleBinding,
        where: binding.community_id == ^community.id,
        select: type(binding.article_id, :string)
      )

    CMS.Comments.PostCreated.pending_ticket_changes()
    |> where([e], e.resource_id in subquery(posts))
    |> Repo.all()
    |> Enum.each(fn event -> assert {:ok, _} = CMS.Comments.PostCreated.project(event) end)

    alias CMS.Tickets.{InteractionIntents, Model.InteractionIntent}

    ids =
      Repo.all(
        from(c in InteractionIntent,
          where: c.community_id == ^community.id,
          order_by: c.id,
          select: c.id
        )
      )

    Enum.each(ids, fn id ->
      assert {:ok, :pass} = InteractionIntents.consume(community.id, id)
    end)
  end

  defp assert_board(c, tickets, people) do
    assert {:ok,
            %{
              tickets_count: ^tickets,
              participation: %{state: :ready, participants_count: ^people}
            }} = CMS.Tickets.board_feedback(c)
  end

  defp assert_metrics(c, ticket, expected) do
    assert {:ok, summaries} = CMS.Tickets.feedback_summaries(c, [ticket.id])
    summary = Map.fetch!(summaries, ticket.id)
    assert summary.participation.state == :ready

    assert {summary.upvotes_count, summary.comments_count, summary.views,
            summary.participation.participants_count} == expected
  end

  defp number(ticket) do
    state = Repo.get!(TicketState, ticket.id)
    Repo.get!(CMS.Model.ArticleBinding, state.article_binding_id).inner_id
  end

  defp unlink(c, ticket, post, user) do
    link = Repo.get_by!(CMS.Tickets.Model.Source, ticket_id: ticket.id, post_id: post.id)
    state = Repo.get!(TicketState, ticket.id)

    assert {:ok, _} =
             CMS.Tickets.unlink_source(
               c,
               ticket.id,
               link.id,
               state.workflow_version,
               user,
               uuid()
             )
  end

  defp republish(c, ticket, user) do
    assert {:ok, current} = CMS.Tickets.internal_ticket(c, ticket.id, user)
    reset_publish_throttle(user)

    assert {:ok, _} =
             CMS.Tickets.publish(
               c,
               ticket.id,
               "Publish reviewed sources",
               current.working_copy_revision,
               current.lifecycle_version,
               current.workflow_version,
               user,
               uuid(),
               CMS.Tickets.Publication.preview_anchor(c, ticket.id)
             )
  end

  defp participant_reasons(%{participants: participants}) do
    Map.new(participants, &{&1.user_id, &1.reasons})
  end

  defp hide_comment(comment) do
    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment.id)

    assert {:ok, _restriction} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(lifecycle, %{
                 operation_ref: uuid(),
                 scope_key: "platform",
                 type: :manual_hold,
                 source_ref: "source-feedback-test-#{comment.id}",
                 source: :human,
                 applied_at: DateTime.utc_now(:second)
               })
             end)
  end

  defp set_views(post, views) do
    Repo.update_all(
      from(stats in ArticleStats,
        where: stats.article_id == ^post.id and stats.thread == :post
      ),
      set: [views: views]
    )
  end

  defp set_lifecycle(post, state) do
    Repo.update_all(
      from(lifecycle in ArticleLifecycle, where: lifecycle.article_id == ^post.id),
      set: [state: state]
    )
  end

  defp create_and_publish_ticket(community, post, actor) do
    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: "Feedback #{post.id}", digest: "Source feedback fixture"},
        actor,
        uuid()
      )

    {:ok, internal} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    reset_publish_throttle(actor)

    {:ok, _ticket_id} =
      CMS.Tickets.publish(
        community,
        ticket.id,
        "Reviewed feedback fixture",
        internal.working_copy_revision,
        internal.lifecycle_version,
        internal.workflow_version,
        actor,
        uuid(),
        CMS.Tickets.Publication.preview_anchor(community, ticket.id)
      )

    ticket
  end

  defp reset_publish_throttle(user) do
    if Repo.exists?(from(throttle in PublishThrottle, where: throttle.user_id == ^user.id)) do
      assert {:ok, _throttle} =
               CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
                 :last_publish_time,
                 user,
                 minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
               )
    else
      :ok
    end
  end

  defp grant_community_permissions(community, user, permissions) do
    grants = Map.new(permissions, &{&1, true})

    case Repo.get_by(CommunityAdmin, user_id: user.id, community_id: community.id) do
      %CommunityAdmin{} = member ->
        member
        |> CommunityAdmin.changeset(%{permissions: Map.merge(member.permissions || %{}, grants)})
        |> Repo.update!()

      nil ->
        %CommunityAdmin{}
        |> CommunityAdmin.changeset(%{
          user_id: user.id,
          community_id: community.id,
          permissions: grants
        })
        |> Repo.insert!()
    end
  end

  defp ticket_permissions do
    ~w(
      ticket.create
      ticket.link_source
      ticket.read_internal
      ticket.update
      ticket.transition
      ticket.assign
      ticket.manage_case
      ticket.manage_visibility
    )
  end

  defp uuid, do: Ecto.UUID.generate()
end
