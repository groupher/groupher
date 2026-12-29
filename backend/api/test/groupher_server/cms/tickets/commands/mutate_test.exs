defmodule GroupherServer.Test.CMS.Tickets.Commands.MutateTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Activity, CMS, Messaging, PublicCache}

  alias CMS.Model.{
    Article,
    ArticleLifecycle,
    ArticlePublic,
    ArticleSnapshot,
    ArticleWorkingCopy,
    CommunityAdmin,
    TicketState,
    TicketTag,
    TicketUpdate,
    CommandReceipt
  }

  alias CMS.Tickets.Model.Source
  alias CMS.Model.TicketCaseWorker
  alias Activity.Model.TicketLog
  alias Activity.Model.PostLog
  alias Messaging.Notices.Dedup
  alias CMS.Outbox.Event
  alias PublicCache.Tags

  setup do
    key = :ticket_notice_joint
    previous = Application.fetch_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    {community, post, _attrs, actor} = mock_article(:post)
    actor = grant_community_permissions(community, actor, ticket_permissions())

    ticket = create_and_publish_ticket(community, post, actor)
    {:ok, %{community: community, post: post, actor: actor, ticket: ticket}}
  end

  test "publishing without an active binding instance leaves a Ticket in draft", %{
    community: community,
    actor: actor
  } do
    reset_publish_throttle(actor)
    {^community, post, _attrs, ^actor} = mock_article(:post, community, actor)
    ticket = create_ticket(community, post, actor)
    {:ok, internal} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    preview = CMS.Tickets.Publication.preview_anchor(community, ticket.id)
    Repo.delete!(Repo.get_by!(CMS.Model.BindingInstance, article_id: ticket.id))

    assert {:error, :binding_instance_unverified} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Reviewed initial publication",
               internal.working_copy_revision,
               internal.lifecycle_version,
               internal.workflow_version,
               actor,
               Ecto.UUID.generate(),
               preview
             )

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id).state == :draft
    assert is_nil(Repo.get_by!(CMS.Model.ArticleBinding, article_id: ticket.id).inner_id)
    refute Repo.get_by(ArticlePublic, article_id: ticket.id)
  end

  test "a Ticket can publish with a single independently linked Doc comment; hiding it withdraws the card",
       ctx do
    reset_publish_throttle(ctx.actor)
    {_, doc, _, _} = mock_article(:doc, ctx.community, ctx.actor)

    {:ok, comment} =
      CMS.Comments.create_comment(
        :doc,
        doc,
        mock_comment("Doc reply"),
        ctx.actor,
        Ecto.UUID.generate()
      )

    id = ctx.ticket.id
    cmd = Ecto.UUID.generate()

    assert {:ok, linked} =
             CMS.Tickets.link_source(
               ctx.community,
               id,
               :comment,
               to_string(comment.id),
               ctx.ticket.workflow_version,
               ctx.actor,
               cmd
             )

    assert {:ok, _} =
             CMS.Tickets.link_source(
               ctx.community,
               id,
               :comment,
               to_string(comment.id),
               ctx.ticket.workflow_version,
               ctx.actor,
               cmd
             )

    [origin] = Enum.filter(linked.sources, &(&1.type == :post))
    [row] = Enum.filter(linked.sources, &(&1.type == :comment))
    assert row.is_public and row.parent_thread == :doc
    assert row.parent_number == doc.inner_id and row.comment_number == comment.inner_id

    assert {:ok, only} =
             CMS.Tickets.unlink_source(
               ctx.community,
               id,
               origin.id,
               linked.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert [%{type: :comment}] = only.sources
    assert {:ok, public} = CMS.Tickets.public_ticket(ctx.community, only.inner_id)
    assert [%{id: source_id, type: :comment}] = public.sources
    assert source_id == row.id

    assert {:ok, draft} =
             CMS.Tickets.move_to_draft(
               ctx.community,
               id,
               "Review doc comment",
               only.lifecycle_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Tickets.publish(
               ctx.community,
               id,
               "Doc comment approved",
               draft.working_copy_revision,
               draft.lifecycle_version,
               draft.workflow_version,
               ctx.actor,
               Ecto.UUID.generate(),
               draft.publication_preview
             )

    {:ok, _} =
      Repo.transact_result(fn ->
        CMS.Comments.Lifecycle.apply_review_block(
          Repo.get_by!(CMS.Model.CommentLifecycle, comment_id: comment.id),
          %{
            operation_ref: Ecto.UUID.generate(),
            scope_key: "platform",
            type: :manual_hold,
            source_ref: "typed-comment-#{comment.id}",
            source: :human,
            applied_at: DateTime.utc_now(:second)
          }
        )
      end)

    assert {:error, _} = CMS.Tickets.public_ticket(ctx.community, only.inner_id)
    assert {:ok, hidden} = CMS.Tickets.internal_ticket(ctx.community, id, ctx.actor)
    assert hidden.publication_state == :draft
    assert [%{is_public: false}] = hidden.sources
  end

  test "purging a Doc removes direct and comment links before deleting its binding", ctx do
    reset_publish_throttle(ctx.actor)
    {_, doc, _, _} = mock_article(:doc, ctx.community, ctx.actor)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               :doc,
               doc,
               mock_comment(),
               ctx.actor,
               Ecto.UUID.generate()
             )

    card =
      Enum.reduce([{:doc, doc.id}, {:comment, comment.id}], ctx.ticket, fn {type, target},
                                                                           ticket ->
        assert {:ok, linked} =
                 CMS.Tickets.link_source(
                   ctx.community,
                   ticket.id,
                   type,
                   target,
                   ticket.workflow_version,
                   ctx.actor,
                   Ecto.UUID.generate()
                 )

        linked
      end)

    assert length(card.sources) == 3
    assert {:ok, _} = CMS.Seeds.Docs.delete(ctx.community, doc.id, ctx.actor)
    assert {:ok, refreshed} = CMS.Tickets.internal_ticket(ctx.community, card.id, ctx.actor)
    assert [%{type: :post, is_public: true}] = refreshed.sources
    assert refreshed.publication_state == :published
  end

  test "blog, changelog, doc and public Ticket are typed sources and self links are rejected",
       ctx do
    sources =
      for type <- [:blog, :changelog, :doc] do
        reset_publish_throttle(ctx.actor)
        {_, article, _, _} = mock_article(type, ctx.community, ctx.actor)
        {type, article.id}
      end

    other = create_and_publish_ticket(ctx.community, ctx.post, ctx.actor)

    linked =
      Enum.reduce([{:ticket, other.id} | sources], ctx.ticket, fn {type, target}, ticket ->
        assert {:ok, result} =
                 CMS.Tickets.link_source(
                   ctx.community,
                   ticket.id,
                   type,
                   target,
                   ticket.workflow_version,
                   ctx.actor,
                   Ecto.UUID.generate()
                 )

        result
      end)

    assert Enum.sort(Enum.map(linked.sources, & &1.type)) == [
             :blog,
             :changelog,
             :doc,
             :post,
             :ticket
           ]

    assert {:error, _} =
             CMS.Tickets.link_source(
               ctx.community,
               linked.id,
               :ticket,
               linked.id,
               linked.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )
  end

  test "endpoint dependencies allow nested work, reject cycles and replay edits", ctx do
    a = ctx.ticket
    b = create_and_publish_ticket(ctx.community, ctx.post, ctx.actor)
    id = Ecto.UUID.generate()

    attrs = %{
      predecessor_id: a.id,
      predecessor_endpoint: :start,
      successor_endpoint: :start,
      present: true
    }

    edit = fn target, version, attrs, cmd ->
      CMS.set_ticket_dependency(ctx.community, target.id, attrs, version, ctx.actor, cmd)
    end

    assert {:error, reason} = edit.(a, a.workflow_version, attrs, Ecto.UUID.generate())
    assert reason == CMS.Tickets.ErrorCat.dependency_cycle()

    assert {:ok, _} =
             edit.(a, a.workflow_version, %{attrs | present: false}, Ecto.UUID.generate())

    assert {:ok, _} = edit.(b, b.workflow_version, attrs, id)
    assert {:ok, _} = edit.(b, b.workflow_version, attrs, id)

    assert {:ok, [%{waiting: true}]} =
             CMS.list_ticket_dependencies(ctx.community, a.id, ctx.actor)

    nested = %{
      attrs
      | predecessor_id: b.id,
        predecessor_endpoint: :finish,
        successor_endpoint: :finish
    }

    assert {:ok, _} = edit.(a, a.workflow_version, nested, Ecto.UUID.generate())
    cycle = %{nested | successor_endpoint: :start}
    assert {:error, reason} = edit.(a, a.workflow_version + 1, cycle, Ecto.UUID.generate())
    assert reason == CMS.Tickets.ErrorCat.dependency_cycle()

    assert {:ok, _} =
             edit.(b, b.workflow_version + 1, %{attrs | present: false}, Ecto.UUID.generate())

    assert {:ok, [remaining]} = CMS.list_ticket_dependencies(ctx.community, b.id, ctx.actor)
    assert remaining.predecessor_id == b.id
  end

  test "multiple incoming edges resolve separately at each successor endpoint", ctx do
    a = ctx.ticket
    b = create_and_publish_ticket(ctx.community, ctx.post, ctx.actor)
    c = create_and_publish_ticket(ctx.community, ctx.post, ctx.actor)

    constraints = [
      {a, :finish, :start},
      {c, :start, :start},
      {a, :start, :finish},
      {c, :finish, :finish}
    ]

    for {{pred, p, s}, version} <- Enum.with_index(constraints, b.workflow_version) do
      attrs = %{
        predecessor_id: pred.id,
        predecessor_endpoint: p,
        successor_endpoint: s,
        present: true
      }

      assert {:ok, _} =
               CMS.set_ticket_dependency(
                 ctx.community,
                 b.id,
                 attrs,
                 version,
                 ctx.actor,
                 Ecto.UUID.generate()
               )
    end

    window = %{
      window_start: ~U[2026-12-01 00:00:00Z],
      window_end: ~U[2027-01-01 00:00:00Z],
      unscheduled: true
    }

    pending = fn ->
      {:ok, page} = CMS.page_ticket_timeline(ctx.community, window)

      page.dependencies
      |> Enum.filter(& &1.waiting)
      |> Enum.frequencies_by(& &1.successor_endpoint)
    end

    assert pending.() == %{start: 2, finish: 2}
    Repo.update_all(from(t in TicketState, where: t.article_id == ^a.id), set: [status: :done])
    assert pending.() == %{start: 1, finish: 1}
    Repo.update_all(from(t in TicketState, where: t.article_id == ^c.id), set: [status: :wip])
    assert pending.() == %{finish: 1}
    Repo.update_all(from(t in TicketState, where: t.article_id == ^c.id), set: [status: :done])
    assert pending.() == %{}

    for {page, more} <- [{1, true}, {2, true}, {3, false}] do
      args = Map.put(window, :pagi, %{offset: %{page: page, size: 1}})

      assert {:ok, %{entries: [_], has_next_page: ^more}} =
               CMS.page_ticket_timeline(ctx.community, args)
    end
  end

  test "timeline selects overlapping windows, partial schedules and only public endpoint facts",
       ctx do
    a = ctx.ticket
    b = create_and_publish_ticket(ctx.community, ctx.post, ctx.actor)
    hidden = create_ticket(ctx.community, ctx.post, ctx.actor)

    assert {:ok, _} =
             CMS.update_ticket(
               ctx.community,
               b.id,
               %{
                 planned_start_at: ~U[2026-11-01 00:00:00Z],
                 planned_end_at: ~U[2027-01-01 00:00:00Z]
               },
               b.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.update_ticket(
               ctx.community,
               a.id,
               %{planned_start_at: ~U[2026-12-01 00:00:00Z]},
               a.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    Enum.with_index([a, hidden], b.workflow_version + 1)
    |> Enum.each(fn {pred, version} ->
      attrs = %{
        predecessor_id: pred.id,
        predecessor_endpoint: :finish,
        successor_endpoint: :start,
        present: true
      }

      assert {:ok, _} =
               CMS.set_ticket_dependency(
                 ctx.community,
                 b.id,
                 attrs,
                 version,
                 ctx.actor,
                 Ecto.UUID.generate()
               )
    end)

    window = %{window_start: ~U[2026-12-01 00:00:00Z], window_end: ~U[2026-12-15 00:00:00Z]}

    assert {:ok, %{entries: [row], dependencies: [edge]}} =
             CMS.page_ticket_timeline(ctx.community, window)

    assert row.id == b.inner_id

    assert {edge.predecessor_id, edge.successor_id, edge.waiting} ==
             {a.inner_id, b.inner_id, true}

    assert {:ok, %{entries: [unscheduled]}} =
             CMS.page_ticket_timeline(ctx.community, Map.put(window, :unscheduled, true))

    assert unscheduled.id == a.inner_id
    # Normal lifecycle checks remain active; the dependency itself is advisory.
    {:ok, ready} = CMS.internal_ticket(ctx.community, b.id, ctx.actor)

    assert {:ok, _worker} =
             CMS.create_ticket_worker(
               ctx.community,
               b.id,
               %{title: "Implement", digest: "Execution"},
               ready.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    {:ok, ready} = CMS.internal_ticket(ctx.community, b.id, ctx.actor)

    assert {:ok, _} =
             CMS.transition_ticket(
               ctx.community,
               b.id,
               :wip,
               ready.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, %{dependencies: [%{waiting: false}]}} =
             CMS.page_ticket_timeline(ctx.community, window)
  end

  test "internal Ticket page applies integer tag IDs and creation dates", ctx do
    {:ok, tag} = db_insert(:community_tag, %{community: ctx.community})

    %TicketTag{}
    |> TicketTag.changeset(%{ticket_id: ctx.ticket.id, community_tag_id: tag.id})
    |> Repo.insert!()

    assert {:ok, %{entries: [_]}} =
             CMS.Tickets.Query.page_internal(ctx.community, ctx.actor, %{tag_ids: [tag.id]})

    assert {:ok, %{entries: []}} =
             CMS.Tickets.Query.page_internal(ctx.community, ctx.actor, %{tag_ids: [tag.id + 1]})

    before_creation = DateTime.add(DateTime.utc_now(:second), -86_400, :second)

    assert {:ok, %{entries: [_]}} =
             CMS.Tickets.Query.page_internal(ctx.community, ctx.actor, %{
               created_after: before_creation
             })

    assert {:ok, %{entries: []}} =
             CMS.Tickets.Query.page_internal(ctx.community, ctx.actor, %{
               created_before: before_creation
             })
  end

  test "set_tags replaces tags once and replays the same command", ctx do
    {:ok, tag} = db_insert(:community_tag, %{community: ctx.community})
    command_id = Ecto.UUID.generate()

    assert {:ok, _ticket} =
             CMS.Tickets.set_tags(
               ctx.community,
               ctx.ticket.id,
               [tag.id],
               ctx.ticket.workflow_version,
               ctx.actor,
               command_id
             )

    assert {:ok, _ticket} =
             CMS.Tickets.set_tags(
               ctx.community,
               ctx.ticket.id,
               [tag.id],
               ctx.ticket.workflow_version,
               ctx.actor,
               command_id
             )

    assert Repo.get!(TicketState, ctx.ticket.id).workflow_version ==
             ctx.ticket.workflow_version + 1

    assert Repo.get_by!(TicketTag, ticket_id: ctx.ticket.id).community_tag_id == tag.id
  end

  test "set_assignees accepts Community Admin logins and exposes the shared user shape", ctx do
    {:ok, assignee} = db_insert(:user)
    grant_community_permissions(ctx.community, assignee, ticket_permissions())

    assert {:ok, %{assignees: [%{user: %{login: login}}]}} =
             CMS.Tickets.set_assignees(
               ctx.community,
               ctx.ticket.id,
               [assignee.login],
               ctx.ticket.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert login == assignee.login

    assert {:ok, %{entries: [filtered_ticket]}} =
             CMS.Tickets.Query.page_internal(ctx.community, ctx.actor, %{
               assignee_login: assignee.login
             })

    assert filtered_ticket.id == ctx.ticket.id

    assert {:error, _reason} =
             CMS.Tickets.set_assignees(
               ctx.community,
               ctx.ticket.id,
               ["missing-admin"],
               ctx.ticket.workflow_version + 1,
               ctx.actor,
               Ecto.UUID.generate()
             )
  end

  test "add_case_worker links only a member-owned Worker and replays once", ctx do
    %{community: community, actor: actor, ticket: ticket} = ctx

    case_body =
      mock_body_bag(
        Jason.encode!([%{"type" => "p", "children" => [%{"text" => "Case details"}]}])
      )

    assert {:ok, case_ticket} =
             CMS.Tickets.create_case(
               community,
               %{title: "Shared fix", member_ticket_id: ticket.id, body_bag: case_body},
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, worker} =
             CMS.Tickets.create_worker(
               community,
               ticket.id,
               %{title: "Shared Worker"},
               ticket.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    command_id = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Tickets.add_case_worker(
               community,
               case_ticket.id,
               worker.id,
               case_ticket.workflow_version,
               actor,
               command_id
             )

    assert {:ok, _} =
             CMS.Tickets.add_case_worker(
               community,
               case_ticket.id,
               worker.id,
               case_ticket.workflow_version,
               actor,
               command_id
             )

    assert Repo.aggregate(
             from(relation in TicketCaseWorker,
               where:
                 relation.case_ticket_id == ^case_ticket.id and
                   relation.worker_ticket_id == ^worker.id
             ),
             :count
           ) == 1

    assert Repo.get!(TicketState, case_ticket.id).workflow_version ==
             case_ticket.workflow_version + 1

    assert {:error, _} =
             CMS.Tickets.add_case_worker(
               community,
               ticket.id,
               worker.id,
               ticket.workflow_version + 1,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, unrelated_case} =
             CMS.Tickets.create_case(
               community,
               %{title: "Unrelated case", body_bag: case_body},
               actor,
               Ecto.UUID.generate()
             )

    assert {:error, _} =
             CMS.Tickets.add_case_worker(
               community,
               unrelated_case.id,
               worker.id,
               unrelated_case.workflow_version,
               actor,
               Ecto.UUID.generate()
             )
  end

  test "a completed parent prevents a Worker from reopening", ctx do
    assert {:ok, worker} =
             CMS.Tickets.create_worker(
               ctx.community,
               ctx.ticket.id,
               %{title: "Parent lock Worker"},
               ctx.ticket.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} = transition(ctx, ctx.ticket.id, :wip)
    assert {:ok, _} = transition(ctx, worker.id, :wip)
    assert {:ok, _} = transition(ctx, worker.id, :done)
    assert {:ok, _} = transition(ctx, ctx.ticket.id, :done)
    assert {:error, _} = transition(ctx, worker.id, :wip)
    assert Repo.get!(TicketState, worker.id).status == :done
  end

  defp transition(ctx, ticket_id, status) do
    version = Repo.get!(TicketState, ticket_id).workflow_version

    CMS.Tickets.transition(
      ctx.community,
      ticket_id,
      status,
      version,
      ctx.actor,
      Ecto.UUID.generate()
    )
  end

  @tag :b3_independent
  test "creating a User Ticket records a Post Activity target", %{
    community: community,
    post: post,
    ticket: ticket
  } do
    activity = Repo.get_by!(PostLog, article_id: post.id, action: :ticket_created)

    assert activity.target_type == "ticket"
    assert activity.target_ref == ticket.id

    scoped_post = Map.put(post, :community, community)

    assert {:ok, %{entries: entries}} =
             GroupherServer.Activity.list_article_logs(scoped_post, nil)

    projected = Enum.find(entries, &(&1.action == :ticket_created))

    assert projected.target.type == :ticket
    assert projected.target.ref == ticket.id
    assert projected.target.inner_id == ticket.inner_id
    assert projected.target.url == "/#{community.slug}/ticket/#{ticket.inner_id}"
    assert projected.target.title == ticket.published_content.title

    assert {:ok, %{entries: unscoped_entries}} =
             GroupherServer.Activity.list_article_logs(post, nil)

    assert Enum.any?(unscoped_entries, &(&1.action == :ticket_created))
  end

  @tag :b3_independent
  test "ArticleLog hides a Ticket target when the Ticket is no longer public", %{
    community: community,
    post: post,
    ticket: ticket
  } do
    Repo.update_all(
      from(lifecycle in ArticleLifecycle, where: lifecycle.article_id == ^ticket.id),
      set: [state: :draft]
    )

    scoped_post = Map.put(post, :community, community)

    assert {:ok, %{entries: entries}} =
             GroupherServer.Activity.list_article_logs(scoped_post, nil)

    ticket_event = Enum.find(entries, &(&1.action == :ticket_created))

    assert is_nil(ticket_event.target)
  end

  @tag :b3_independent
  test "Post Ticket link Activity records only new relations and survives receipt replay", %{
    community: community,
    actor: actor,
    ticket: ticket
  } do
    reset_publish_throttle(actor)
    {^community, linked_post, _attrs, ^actor} = mock_article(:post, community, actor)
    command_id = Ecto.UUID.generate()
    state = Repo.get!(TicketState, ticket.id)

    assert {:ok, _ticket_id} =
             CMS.Tickets.link_source(
               community,
               ticket.id,
               :post,
               linked_post.id,
               state.workflow_version,
               actor,
               command_id
             )

    assert {:ok, dev_intent} =
             CMS.Command.IntentCodec.encode(:ticket_link_source, %{
               command_params: %{
                 "type" => "link_source",
                 "ticket_id" => ticket.id,
                 "source_type" => "post",
                 "post_id" => linked_post.id,
                 "expected_version" => state.workflow_version
               }
             })

    assert Repo.get_by!(CommandReceipt,
             initiator_key: to_string(actor.id),
             command_id: command_id
           ).intent_params ==
             dev_intent

    assert Repo.aggregate(
             from(log in PostLog,
               where:
                 log.article_id == ^linked_post.id and log.action == :ticket_linked and
                   log.target_ref == ^ticket.id
             ),
             :count
           ) == 1

    assert {:ok, _ticket_id} =
             CMS.Tickets.link_source(
               community,
               ticket.id,
               :post,
               linked_post.id,
               state.workflow_version,
               actor,
               command_id
             )

    current = Repo.get!(TicketState, ticket.id)

    assert {:ok, _ticket_id} =
             CMS.Tickets.link_source(
               community,
               ticket.id,
               :post,
               linked_post.id,
               current.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    assert Repo.aggregate(
             from(log in PostLog,
               where:
                 log.article_id == ^linked_post.id and log.action == :ticket_linked and
                   log.target_ref == ^ticket.id
             ),
             :count
           ) == 1

    source = Repo.get_by!(Source, ticket_id: ticket.id, post_id: linked_post.id)

    assert {:ok, _ticket_id} =
             CMS.Tickets.unlink_source(
               community,
               ticket.id,
               source.id,
               current.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    after_unlink = Repo.get!(TicketState, ticket.id)

    assert {:ok, _ticket_id} =
             CMS.Tickets.link_source(
               community,
               ticket.id,
               :post,
               linked_post.id,
               after_unlink.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    assert Repo.aggregate(
             from(log in PostLog,
               where:
                 log.article_id == ^linked_post.id and log.action == :ticket_linked and
                   log.target_ref == ^ticket.id
             ),
             :count
           ) == 2
  end

  @tag :b3_independent
  test "Ticket creation replay does not append another Post Activity event", %{
    community: community,
    actor: actor
  } do
    reset_publish_throttle(actor)
    {^community, post, _attrs, ^actor} = mock_article(:post, community, actor)
    command_id = Ecto.UUID.generate()
    attrs = %{title: "Replay-safe Ticket", digest: "One creation event"}

    assert {:ok, first} =
             CMS.Tickets.create_from_post(community, post.id, attrs, actor, command_id)

    assert {:ok, replayed} =
             CMS.Tickets.create_from_post(community, post.id, attrs, actor, command_id)

    instance = Repo.get_by!(CMS.Model.BindingInstance, article_id: first.id)
    receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command_id)
    assert instance.open_operation_ref == receipt.operation_ref
    assert instance.community_ref == community.ref
    assert is_nil(instance.closed_at)
    assert replayed.id == first.id

    assert Repo.aggregate(
             from(log in PostLog,
               where:
                 log.article_id == ^post.id and log.action == :ticket_created and
                   log.target_ref == ^first.id
             ),
             :count
           ) == 1
  end

  test "User Ticket starts Draft and Publish selects its current Article Snapshot", context do
    %{community: community, post: post, actor: actor} = context

    {:ok, draft} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: "Drafted ticket", digest: "Draft summary"},
        actor,
        Ecto.UUID.generate()
      )

    assert draft.publication_state == :draft
    assert is_nil(draft.inner_id)
    refute Repo.get(ArticlePublic, draft.id)

    {:ok, internal} = CMS.Tickets.internal_ticket(community, draft.id, actor)
    publish_command_id = Ecto.UUID.generate()

    assert {:ok, _ticket_id} =
             CMS.Tickets.publish(
               community,
               draft.id,
               "Reviewed first publication",
               internal.working_copy_revision,
               internal.lifecycle_version,
               internal.workflow_version,
               actor,
               publish_command_id,
               CMS.Tickets.Publication.preview_anchor(community, draft.id)
             )

    {:ok, published} = CMS.Tickets.internal_ticket(community, draft.id, actor)
    assert published.publication_state == :published
    assert is_integer(published.inner_id)
    assert published.published_content.title == "Drafted ticket"
    assert Repo.get_by!(ArticleLifecycle, article_id: draft.id).first_published_at

    public = Repo.get!(ArticlePublic, draft.id)
    publish_operation_ref = receipt_operation(actor, publish_command_id)

    publish_log =
      Repo.get_by!(TicketLog, article_id: draft.id, operation_ref: publish_operation_ref)

    assert public.snapshot_id == publish_log.payload["snapshot_id"]
    refute Map.has_key?(publish_log.payload, "revision_id")

    refute Repo.get_by(Event, operation_ref: publish_operation_ref, event: "mention.notify")

    refute Repo.get_by(CMS.Model.Mentions.Endpoint, article_id: draft.id)
    refute Repo.get_by(CMS.Model.Mentions.Relation, source_article_id: draft.id)
  end

  test "public Ticket URLs resolve to a stable User Ticket target", %{
    community: community,
    ticket: ticket
  } do
    url = "https://groupher.com/#{community.slug}/ticket/#{ticket.inner_id}"

    ast = [
      %{
        "type" => "p",
        "id" => "ticket-link",
        "children" => [%{"type" => "a", "url" => url, "children" => [%{"text" => "Ticket"}]}]
      }
    ]

    assert {:ok, written} = CMS.ArtimentMentions.Parser.mentions(ast)

    assert {:ok, [%{mentioned_scope: :internal, mentioned_type: :ticket, mentioned_id: id}]} =
             CMS.ArtimentMentions.Capture.target_mentions(written, community.id)

    assert id == ticket.id
  end

  test "single-source Post ReviewBlock downgrades a Ticket and never auto republishes", context do
    %{community: community, post: post, actor: actor, ticket: ticket} = context
    article = Repo.get!(Article, post.id)
    operation_ref = Ecto.UUID.generate()

    assert {:ok, restriction} =
             Repo.transaction(fn ->
               with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article),
                    {:ok, restriction} <-
                      CMS.Articles.Lifecycle.apply_review_block(lifecycle, %{
                        operation_ref: operation_ref,
                        scope_key: "community:#{community.id}",
                        type: :manual_hold,
                        source_ref: "ticket-review:#{operation_ref}",
                        source: :human,
                        actor: actor,
                        applied_at: DateTime.utc_now(:second)
                      }) do
                 restriction
               else
                 {:error, reason} -> Repo.rollback(reason)
               end
             end)

    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket)
    assert lifecycle.state == :draft
    visibility_activity = Repo.get_by!(TicketLog, article_id: ticket.id, action: :moved_to_draft)
    assert Map.get(visibility_activity.metadata, "source_type") == "post"
    assert Map.get(visibility_activity.metadata, "visibility_cause") == "post_review_block"
    assert Repo.get(ArticlePublic, ticket.id)
    assert {:error, _reason} = CMS.Tickets.public_ticket(community, ticket.inner_id)

    assert {:ok, internal} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    assert hd(internal.sources).is_public == false
    assert hd(internal.sources).review_block_types == ["manual_hold"]

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article) do
                 CMS.Articles.Lifecycle.end_review_blocks(
                   lifecycle,
                   "community:#{community.id}",
                   [restriction.id],
                   Ecto.UUID.generate(),
                   "review_approved"
                 )
               end
             end)

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state == :draft
    assert {:ok, internal} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    assert hd(internal.sources).is_public

    assert {:ok, _ticket_id} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Explicitly reviewed after source recovery",
               internal.working_copy_revision,
               internal.lifecycle_version,
               internal.workflow_version,
               actor,
               Ecto.UUID.generate(),
               CMS.Tickets.Publication.preview_anchor(community, ticket.id)
             )

    assert {:ok, _published} = CMS.Tickets.public_ticket(community, ticket.inner_id)
  end

  test "Ticket ai_review_hold hides public reads, purges cache and suppresses queued notifications",
       context do
    %{community: community, post: post, actor: actor, ticket: ticket} = context
    article = Repo.get!(Article, ticket.id)
    {:ok, commenter} = db_insert(:user)

    {:ok, _comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment(),
        commenter,
        Ecto.UUID.generate()
      )

    {:ok, current} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:ok, _ticket_id} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Queued before review hold",
               :public,
               nil,
               current.lifecycle_version,
               current.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    queued_update =
      Repo.get_by!(TicketUpdate, ticket_id: ticket.id, body: "Queued before review hold")

    notification_event =
      Enum.find(Repo.all(Event), fn event ->
        event.event == "ticket.notification" and event.resource_id == ticket.id and
          event.data["source_id"] == queued_update.id
      end)

    refute notification_event

    assert {:ok, restriction} =
             Repo.transaction(fn ->
               with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article),
                    {:ok, restriction} <-
                      CMS.Articles.Lifecycle.apply_review_block(lifecycle, %{
                        operation_ref: Ecto.UUID.generate(),
                        scope_key: "community:#{community.id}",
                        type: :ai_review_hold,
                        source_ref: "ticket-review:#{Ecto.UUID.generate()}",
                        source: :human,
                        actor: actor,
                        applied_at: DateTime.utc_now(:second)
                      }) do
                 restriction
               else
                 {:error, reason} -> Repo.rollback(reason)
               end
             end)

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state ==
             :published

    assert {:ok, review_blocked_ticket} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    refute review_blocked_ticket.can_publish_public_updates
    assert {:error, _reason} = CMS.Tickets.public_ticket(community, ticket.inner_id)

    assert Enum.any?(Repo.all(Event), fn event ->
             event.event == "ticket.cache_invalidation" and event.resource_id == ticket.id and
               Tags.ticket_list(community.slug) in event.data["cache_tags"] and
               Tags.ticket_detail(community.slug, ticket.inner_id) in event.data["cache_tags"]
           end)

    assert {:error, _reason} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Blocked while review is active",
               :public,
               nil,
               review_blocked_ticket.lifecycle_version,
               review_blocked_ticket.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    refute Repo.get_by(TicketUpdate,
             ticket_id: ticket.id,
             body: "Blocked while review is active"
           )

    assert_raise Postgrex.Error, fn ->
      Repo.query!(
        """
        INSERT INTO cms.ticket_updates (id, ticket_id, body, visibility, author_id, published_at, inserted_at)
        VALUES ($1, $2, 'blocked by review', 'public', $3, now(), now())
        """,
        [Ecto.UUID.dump!(Ecto.UUID.generate()), Ecto.UUID.dump!(ticket.id), actor.id]
      )
    end

    assert {:error, %{reason: :ticket_notice_original_audience_missing, retryable: false}} =
             CMS.Tickets.Notifications.deliver(%{
               event: "ticket.notification",
               data: %{"source_type" => "ticket_update", "source_id" => queued_update.id}
             })

    refute Repo.get_by(Dedup,
             delivery_key: "ticket:#{queued_update.id}:#{commenter.id}:notification"
           )

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article) do
                 CMS.Articles.Lifecycle.end_review_blocks(
                   lifecycle,
                   "community:#{community.id}",
                   [restriction.id],
                   Ecto.UUID.generate(),
                   "ai_review_complete"
                 )
               end
             end)

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state ==
             :published

    assert {:ok, unblocked_ticket} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    assert unblocked_ticket.can_publish_public_updates

    assert Enum.count(Repo.all(Event), fn event ->
             event.event == "ticket.cache_invalidation" and event.resource_id == ticket.id and
               Tags.ticket_list(community.slug) in event.data["cache_tags"] and
               Tags.ticket_detail(community.slug, ticket.inner_id) in event.data["cache_tags"]
           end) >= 2
  end

  test "Ticket ReviewBlock other than ai_review_hold moves publication to Draft", context do
    %{community: community, actor: actor, ticket: ticket} = context
    article = Repo.get!(Article, ticket.id)

    assert {:ok, restriction} =
             Repo.transaction(fn ->
               with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article),
                    {:ok, restriction} <-
                      CMS.Articles.Lifecycle.apply_review_block(lifecycle, %{
                        operation_ref: Ecto.UUID.generate(),
                        scope_key: "community:#{community.id}",
                        type: :manual_hold,
                        source_ref: "ticket-review:#{Ecto.UUID.generate()}",
                        source: :human,
                        actor: actor,
                        applied_at: DateTime.utc_now(:second)
                      }) do
                 restriction
               else
                 {:error, reason} -> Repo.rollback(reason)
               end
             end)

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state == :draft
    assert {:error, _reason} = CMS.Tickets.public_ticket(community, ticket.inner_id)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article) do
                 CMS.Articles.Lifecycle.end_review_blocks(
                   lifecycle,
                   "community:#{community.id}",
                   [restriction.id],
                   Ecto.UUID.generate(),
                   "review_approved"
                 )
               end
             end)

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state == :draft
    assert {:error, _reason} = CMS.Tickets.public_ticket(community, ticket.inner_id)
  end

  test "Community becoming non public downgrades a single source and recovery requires explicit Publish",
       context do
    %{community: community, actor: actor, ticket: ticket} = context
    post = context.post

    assert {:ok, _blocker} =
             CMS.Communities.Lifecycle.apply_blocker(
               community.slug,
               %{blocker_type: :moderation_suspend, cause_code: "ticket-source-review"},
               operation_ref: Ecto.UUID.generate()
             )

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state == :draft

    assert Enum.any?(Repo.all(Event), fn event ->
             event.event == "ticket.cache_invalidation" and event.resource_id == ticket.id and
               Tags.ticket_detail(community.slug, ticket.inner_id) in event.data["cache_tags"] and
               Tags.article_detail(community.slug, :post, post.inner_id) in event.data[
                 "cache_tags"
               ]
           end)

    assert {:ok, _released} =
             CMS.Communities.Lifecycle.release_blocker(
               community.slug,
               :moderation_suspend,
               nil,
               operation_ref: Ecto.UUID.generate()
             )

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state == :draft

    assert Enum.any?(Repo.all(Event), fn event ->
             event.event == "ticket.cache_invalidation" and event.resource_id == ticket.id and
               Tags.ticket_detail(community.slug, ticket.inner_id) in event.data["cache_tags"] and
               Tags.article_detail(community.slug, :post, post.inner_id) in event.data[
                 "cache_tags"
               ]
           end)

    assert {:ok, internal} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:ok, _ticket_id} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Reviewed after Community recovery",
               internal.working_copy_revision,
               internal.lifecycle_version,
               internal.workflow_version,
               actor,
               Ecto.UUID.generate(),
               CMS.Tickets.Publication.preview_anchor(community, ticket.id)
             )
  end

  test "multi source Ticket remains Published when every Post reference is hidden", context do
    %{community: community, actor: actor, ticket: ticket, post: first_post} = context
    reset_publish_throttle(actor)
    {^community, second_post, _attrs, ^actor} = mock_article(:post, community, actor)

    assert {:ok, _ticket_id} =
             CMS.Tickets.link_source(
               community,
               ticket.id,
               :post,
               second_post.id,
               ticket.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    for post <- [first_post, second_post] do
      article = Repo.get!(Article, post.id)

      assert {:ok, _restriction} =
               Repo.transaction(fn ->
                 with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article),
                      {:ok, restriction} <-
                        CMS.Articles.Lifecycle.apply_review_block(lifecycle, %{
                          operation_ref: Ecto.UUID.generate(),
                          scope_key: "community:#{community.id}",
                          type: :manual_hold,
                          source_ref: "ticket-review:#{Ecto.UUID.generate()}",
                          source: :human,
                          actor: actor,
                          applied_at: DateTime.utc_now(:second)
                        }) do
                   restriction
                 else
                   {:error, reason} -> Repo.rollback(reason)
                 end
               end)
    end

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state ==
             :published

    assert {:ok, public_ticket} = CMS.Tickets.public_ticket(community, ticket.inner_id)
    assert public_ticket.sources == []
  end

  test "report threshold hold moves a single-source Ticket to Draft", context do
    %{community: community, post: post, ticket: ticket} = context
    ticket_state = Repo.get_by!(TicketState, article_id: ticket.id)

    for _ <- 1..3 do
      {:ok, reporter} = db_insert(:user)

      assert {:ok, report} =
               GroupherServer.AlertWall.Commands.SubmitReport.execute(
                 %{
                   owner: :cms,
                   target_type: :article,
                   target_id: post.id,
                   community_id: community.id,
                   observed_version:
                     GroupherServer.CMS.Review.SnapshotVersion.from_id(
                       Repo.get!(ArticlePublic, post.id).snapshot_id
                     )
                 },
                 :spam,
                 "Please review this Post",
                 reporter,
                 Ecto.UUID.generate()
               )

      assert {:ok, _} = GroupherServer.AlertWall.evaluate_report_threshold(report.id)
    end

    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: ticket.id)
    assert lifecycle.state == :draft

    updated_ticket_state = Repo.get_by!(TicketState, article_id: ticket.id)
    assert updated_ticket_state.workflow_version > ticket_state.workflow_version

    assert %TicketLog{action: :moved_to_draft, metadata: metadata} =
             Repo.one!(
               from(log in TicketLog,
                 where: log.article_id == ^ticket.id and log.action == :moved_to_draft,
                 order_by: [desc: log.recorded_at],
                 limit: 1
               )
             )

    assert metadata["visibility_cause"] == "post_review_block"
    assert Repo.exists?(from(event in Event, where: event.event == "ticket.cache_invalidation"))
  end

  test "TicketSource deletion requires the controlled database role", context do
    %{ticket: ticket} = context
    source = Repo.get_by!(Source, ticket_id: ticket.id)

    assert_raise Postgrex.Error, fn ->
      Repo.query!("DELETE FROM cms.ticket_sources WHERE id = $1", [Ecto.UUID.dump!(source.id)])
    end
  end

  test "TicketSource database guards reject unsupported type and identity changes", context do
    %{community: community, actor: actor, ticket: ticket, post: post} = context
    source = Repo.get_by!(Source, ticket_id: ticket.id, post_id: post.id)
    reset_publish_throttle(actor)
    {^community, second_post, _attrs, ^actor} = mock_article(:post, community, actor)

    assert_raise Postgrex.Error, fn ->
      Repo.query!(
        "INSERT INTO cms.ticket_sources (ticket_id, type, post_id) VALUES ($1, 'email', $2)",
        [Ecto.UUID.dump!(ticket.id), Ecto.UUID.dump!(post.id)]
      )
    end

    assert_raise Postgrex.Error, fn ->
      Repo.query!(
        "UPDATE cms.ticket_sources SET post_id = $2 WHERE id = $1",
        [Ecto.UUID.dump!(source.id), Ecto.UUID.dump!(second_post.id)]
      )
    end

    assert Repo.get!(Source, source.id).post_id == post.id
  end

  test "TicketSource database scope guard rejects hidden and cross Community Posts", context do
    %{community: community, actor: actor, ticket: ticket} = context
    reset_publish_throttle(actor)
    {^community, hidden_post, _attrs, ^actor} = mock_article(:post, community, actor)
    {_other_community, foreign_post, _attrs, _other_actor} = mock_article(:post)
    hidden_article = Repo.get!(Article, hidden_post.id)

    assert {:ok, _restriction} =
             Repo.transaction(fn ->
               with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(hidden_article),
                    {:ok, restriction} <-
                      CMS.Articles.Lifecycle.apply_review_block(lifecycle, %{
                        operation_ref: Ecto.UUID.generate(),
                        scope_key: "community:#{community.id}",
                        type: :manual_hold,
                        source_ref: "ticket-source-review:#{Ecto.UUID.generate()}",
                        source: :human,
                        actor: actor,
                        applied_at: DateTime.utc_now(:second)
                      }) do
                 restriction
               else
                 {:error, reason} -> Repo.rollback(reason)
               end
             end)

    assert_raise Postgrex.Error, fn ->
      Repo.query!(
        "INSERT INTO cms.ticket_sources (ticket_id, type, post_id) VALUES ($1, 'post', $2)",
        [Ecto.UUID.dump!(ticket.id), Ecto.UUID.dump!(hidden_post.id)]
      )
    end

    assert_raise Postgrex.Error, fn ->
      Repo.query!(
        "INSERT INTO cms.ticket_sources (ticket_id, type, post_id) VALUES ($1, 'post', $2)",
        [Ecto.UUID.dump!(ticket.id), Ecto.UUID.dump!(foreign_post.id)]
      )
    end
  end

  test "unlink uses the controlled role, captures old Post cache refs and downgrades zero-source Ticket",
       context do
    %{community: community, actor: actor, ticket: ticket, post: post} = context
    source = Repo.get_by!(Source, ticket_id: ticket.id, post_id: post.id)

    assert {:ok, _ticket_id} =
             CMS.Tickets.unlink_source(
               community,
               ticket.id,
               source.id,
               ticket.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    refute Repo.get(Source, source.id)
    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state == :draft

    assert Enum.any?(Repo.all(Event), fn event ->
             event.event == "ticket.cache_invalidation" and
               Tags.article_detail(community.slug, :post, post.inner_id) in event.data[
                 "cache_tags"
               ]
           end)
  end

  test "Ticket cache effects use distinct list and detail tags", context do
    %{community: community, ticket: ticket} = context

    assert Enum.any?(Repo.all(Event), fn event ->
             event.event == "ticket.cache_invalidation" and
               event.resource_id == ticket.id and
               Tags.ticket_list(community.slug) in event.data["cache_tags"] and
               Tags.ticket_detail(community.slug, ticket.inner_id) in event.data["cache_tags"]
           end)
  end

  test "publishing a new Post revision invalidates its linked Ticket cache", context do
    %{community: community, post: post, actor: actor, ticket: ticket} = context
    before_version = Repo.get!(TicketState, ticket.id).workflow_version
    before_lifecycle = Repo.get_by!(ArticleLifecycle, article_id: ticket.id)
    log_query = from(log in TicketLog, where: log.article_id == ^ticket.id)
    before_logs = Repo.aggregate(log_query, :count)
    before_preview = CMS.Tickets.Publication.preview_anchor(community, ticket.id)
    article = Repo.get!(Article, post.id)

    work =
      Repo.get_by!(ArticleWorkingCopy,
        article_id: article.id,
        scope_type: :default,
        scope_id: article.id
      )

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               work.id,
               %{title: "Updated source Post title"},
               work.revision,
               actor,
               Ecto.UUID.generate()
             )

    public = Repo.get!(ArticlePublic, article.id)

    assert {:ok, _published} =
             CMS.Articles.publish_article(
               article,
               community,
               %{working_copy_id: saved.id, revision: saved.revision},
               public.snapshot_id,
               actor,
               Ecto.UUID.generate()
             )

    assert Repo.get!(TicketState, ticket.id).workflow_version > before_version
    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id) == before_lifecycle
    assert Repo.aggregate(log_query, :count) == before_logs
    refute CMS.Tickets.Publication.preview_anchor(community, ticket.id) == before_preview

    assert Enum.any?(Repo.all(Event), fn event ->
             event.event == "ticket.cache_invalidation" and event.resource_id == ticket.id and
               Tags.ticket_detail(community.slug, ticket.inner_id) in event.data["cache_tags"] and
               Tags.article_detail(community.slug, :post, post.inner_id) in event.data[
                 "cache_tags"
               ]
           end)
  end

  test "published updates can be corrected only once and public projection shows the replacement",
       context do
    %{community: community, actor: actor, ticket: ticket} = context
    {:ok, initial} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:error, _reason} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Missing lifecycle version",
               :public,
               ticket.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _ticket_id} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Original public update",
               :public,
               nil,
               initial.lifecycle_version,
               initial.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    original = Repo.get_by!(TicketUpdate, ticket_id: ticket.id)
    {:ok, updated_ticket} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:ok, _ticket_id} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Corrected public update",
               :public,
               original.id,
               updated_ticket.lifecycle_version,
               updated_ticket.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    correction = Repo.get_by!(TicketUpdate, body: "Corrected public update")
    assert correction.supersedes_id == original.id
    assert {:ok, public_ticket} = CMS.Tickets.public_ticket(community, ticket.inner_id)
    assert Enum.map(public_ticket.updates, & &1.body) == ["Corrected public update"]

    {:ok, current} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:error, _reason} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Stale second correction",
               :public,
               original.id,
               current.lifecycle_version,
               current.workflow_version,
               actor,
               Ecto.UUID.generate()
             )
  end

  test "public pagination and internal search enforce publication and read scopes", context do
    %{community: community, actor: actor, ticket: ticket} = context
    reset_publish_throttle(actor)
    {^community, second_post, _attrs, ^actor} = mock_article(:post, community, actor)
    second_ticket = create_ticket(community, second_post, actor, "Second ticket result")

    assert {:ok, page} =
             CMS.Tickets.page_public(
               community,
               %{},
               %GroupherServer.Pagi.Params.Offset{page: 1, size: 10}
             )

    assert page.page_info.total_count == 1
    assert Enum.map(page.entries, & &1.id) == [to_string(ticket.inner_id)]

    {:ok, internal} = CMS.Tickets.internal_ticket(community, second_ticket.id, actor)

    assert {:ok, _ticket_id} =
             CMS.Tickets.publish(
               community,
               second_ticket.id,
               "Publish second ticket",
               internal.working_copy_revision,
               internal.lifecycle_version,
               internal.workflow_version,
               actor,
               Ecto.UUID.generate(),
               CMS.Tickets.Publication.preview_anchor(community, second_ticket.id)
             )

    assert {:ok, search_page} =
             CMS.Tickets.search_internal(
               community,
               "Second",
               actor,
               %GroupherServer.Pagi.Params.Offset{page: 1, size: 10},
               :user
             )

    assert search_page.page_info.total_count == 1

    {:ok, unauthorized_actor} = db_insert(:user)

    assert {:error, _reason} =
             CMS.Tickets.internal_ticket(community, ticket.id, unauthorized_actor)
  end

  test "completed Ticket reordering preserves completed_at", context do
    %{community: community, actor: actor, ticket: ticket} = context
    completed_at = ~U[2026-10-30 12:34:56Z]

    state = Repo.get!(TicketState, ticket.id)

    {:ok, state} =
      state
      |> TicketState.changeset(%{status: :done, completed_at: completed_at})
      |> Repo.update()

    assert {:ok, _ticket_id} =
             CMS.Tickets.move_ticket(
               community,
               ticket.id,
               :done,
               42,
               state.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    assert Repo.get!(TicketState, ticket.id).completed_at == completed_at
  end

  test "Ticket publication and updates use lifecycle state without TicketEvent or event_id",
       context do
    %{ticket: ticket} = context

    assert {:ok, %{rows: [[nil]]}} = Repo.query("SELECT to_regclass('cms.ticket_events')")

    assert {:ok, %{rows: [[false]]}} =
             Repo.query(
               "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'cms' AND table_name = 'ticket_updates' AND column_name = 'event_id')"
             )

    assert Repo.get_by!(ArticleLifecycle, article_id: ticket.id, thread: :ticket).state ==
             :published
  end

  test "Ticket update does not enqueue or replay legacy notifications",
       context do
    %{community: community, post: post, actor: actor, ticket: ticket} = context
    {:ok, commenter} = db_insert(:user)
    {:ok, unrelated_subscriber} = db_insert(:user)

    {:ok, _comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment(),
        commenter,
        Ecto.UUID.generate()
      )

    {:ok, _subscription} =
      CMS.Communities.Subscriptions.Setup.subscribe(community, unrelated_subscriber)

    {:ok, current} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:ok, _ticket_id} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Progress for Post participants",
               :public,
               nil,
               current.lifecycle_version,
               current.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    update =
      Repo.get_by!(TicketUpdate, ticket_id: ticket.id, body: "Progress for Post participants")

    event =
      Repo.all(Event)
      |> Enum.find(fn event ->
        event.event == "ticket.notification" and event.resource_id == ticket.id and
          event.data["source_type"] == "ticket_update" and
          event.data["source_id"] == update.id
      end)

    refute event

    assert {:error, %{reason: :ticket_notice_original_audience_missing, retryable: false}} =
             CMS.Tickets.Notifications.deliver(%{
               event: "ticket.notification",
               data: %{"source_type" => "ticket_update", "source_id" => update.id}
             })

    refute Repo.get_by(Dedup, delivery_key: "ticket:#{update.id}:#{commenter.id}:notification")

    refute Repo.get_by(Dedup,
             delivery_key: "ticket:#{update.id}:#{unrelated_subscriber.id}:notification"
           )
  end

  test "Post progress reads real public scopes and distinguishes WIP from TODO", context do
    %{community: community, post: post, actor: actor, ticket: ticket} = context

    for {status, expected} <- [{:todo, :todo}, {:wip, :wip}, {:done, :done}] do
      Repo.update_all(from(state in TicketState, where: state.article_id == ^ticket.id),
        set: [status: status]
      )

      assert {:ok, progress} = CMS.Tickets.post_progress(community, [post.inner_id])
      assert progress[post.inner_id].status == expected
    end

    Repo.update_all(from(state in TicketState, where: state.article_id == ^ticket.id),
      set: [status: :wip]
    )

    second = create_and_publish_ticket(community, post, actor)
    assert {:ok, progress} = CMS.Tickets.post_progress(community, [post.inner_id])
    assert progress[post.inner_id].status == :wip
    assert progress[post.inner_id].total == 2
    assert {:ok, %{}} = CMS.Tickets.post_progress(community, [])
    reset_publish_throttle(actor)
    {^community, other, _, ^actor} = mock_article(:post, community, actor)

    for entry <- [ticket, second] do
      {:ok, current} = CMS.Tickets.internal_ticket(community, entry.id, actor)

      assert {:ok, _} =
               CMS.Tickets.link_source(
                 community,
                 entry.id,
                 :post,
                 other.id,
                 current.workflow_version,
                 actor,
                 Ecto.UUID.generate()
               )
    end

    before = Repo.get!(TicketState, ticket.id).workflow_version
    article = Repo.get!(Article, post.id)

    assert {:ok, _} =
             Repo.transaction(fn ->
               {:ok, lifecycle} = CMS.Articles.Lifecycle.lock(article)

               {:ok, restriction} =
                 CMS.Articles.Lifecycle.apply_review_block(lifecycle, %{
                   operation_ref: Ecto.UUID.generate(),
                   scope_key: "community:#{community.id}",
                   type: :manual_hold,
                   source_ref: Ecto.UUID.generate(),
                   source: :human,
                   actor: actor,
                   applied_at: DateTime.utc_now(:second)
                 })

               restriction
             end)

    assert Repo.get!(TicketState, ticket.id).workflow_version > before
    assert {:ok, %{}} = CMS.Tickets.post_progress(community, [post.inner_id])
  end

  test "mirrored Post can create Tickets in both Communities and protects its foreign binding",
       context do
    %{community: community, post: post, actor: actor, ticket: first} = context
    {:ok, other} = mock_community(actor)
    article = Repo.get!(Article, post.id)

    assert {:ok, _} =
             Repo.transaction(fn ->
               {:ok, binding} =
                 CMS.Articles.BindingPersist.mirror(article, other, Ecto.UUID.generate())

               binding
             end)

    actor = grant_community_permissions(other, actor, ticket_permissions())

    second = create_and_publish_ticket(other, post, actor)
    assert second.publication_state == :published
    assert {:ok, item} = CMS.Articles.trash(post, actor, community: community)

    for id <- [first.id, second.id],
        do: assert(Repo.get_by!(ArticleLifecycle, article_id: id).state == :draft)

    assert {:ok, _} = CMS.Articles.restore_trashed(item.hash_id, actor)

    for id <- [first.id, second.id],
        do: assert(Repo.get_by!(ArticleLifecycle, article_id: id).state == :draft)

    assert {:ok, item} = CMS.Articles.trash(post, actor, community: community)

    assert {:error, %{reason: :article_history_protected}} =
             CMS.Articles.permanently_delete_trashed(item.hash_id, actor, community: community)

    assert Repo.get(Article, post.id)

    assert Repo.exists?(
             from(binding in CMS.Model.ArticleBinding,
               where: binding.article_id == ^post.id and binding.community_id == ^other.id
             )
           )

    assert Repo.get_by(Source, ticket_id: first.id, post_id: post.id)
    assert Repo.get_by(Source, ticket_id: second.id, post_id: post.id)
  end

  test "Publish rejects a preview anchor different from the reviewed source set", context do
    %{community: community, actor: actor, ticket: ticket} = context

    assert {:ok, _} =
             CMS.Tickets.ensure_draft(
               community,
               ticket.id,
               ticket.lifecycle_version,
               actor,
               Ecto.UUID.generate()
             )

    {:ok, current} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:error, _} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Review",
               current.working_copy_revision,
               current.lifecycle_version,
               current.workflow_version,
               actor,
               Ecto.UUID.generate(),
               "stale-preview"
             )

    snapshot_count =
      Repo.aggregate(
        from(snapshot in ArticleSnapshot, where: snapshot.article_id == ^ticket.id),
        :count
      )

    assert Repo.aggregate(
             from(snapshot in ArticleSnapshot, where: snapshot.article_id == ^ticket.id),
             :count
           ) == snapshot_count

    assert {:ok, _} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Review",
               current.working_copy_revision,
               current.lifecycle_version,
               current.workflow_version,
               actor,
               Ecto.UUID.generate(),
               current.publication_preview
             )

    assert Repo.aggregate(
             from(snapshot in ArticleSnapshot,
               where: snapshot.article_id == ^ticket.id
             ),
             :count
           ) == snapshot_count + 1
  end

  test "publication does not enqueue legacy notifications", context do
    %{community: community, post: post, ticket: ticket} = context
    {:ok, commenter} = db_insert(:user)

    {:ok, _} =
      CMS.Comments.create_comment(
        community,
        :post,
        post.inner_id,
        mock_comment(),
        commenter,
        Ecto.UUID.generate()
      )

    events =
      Repo.all(
        from(event in Event,
          where: event.resource_id == ^ticket.id and event.event == "ticket.notification"
        )
      )

    assert events == []
  end

  test "public Update Activity records publication and supersede once per command", context do
    %{community: community, actor: actor, ticket: ticket} = context
    {:ok, initial} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    published_command = Ecto.UUID.generate()

    for _attempt <- 1..2 do
      assert {:ok, _ticket} =
               CMS.Tickets.add_update(
                 community,
                 ticket.id,
                 "Published activity update",
                 :public,
                 nil,
                 initial.lifecycle_version,
                 initial.workflow_version,
                 actor,
                 published_command
               )
    end

    published_operation_ref = receipt_operation(actor, published_command)
    original = Repo.get_by!(TicketUpdate, ticket_id: ticket.id, body: "Published activity update")

    published =
      Repo.get_by!(TicketLog, article_id: ticket.id, operation_ref: published_operation_ref)

    assert published.action == :public_update_published
    assert published.payload == %{"update_id" => original.id}
    assert published.actor_type == :user
    assert published.actor_ref == actor.login
    assert published.community_id == community.id
    assert published.source == :api

    {:ok, current} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    corrected_command = Ecto.UUID.generate()

    for _attempt <- 1..2 do
      assert {:ok, _ticket} =
               CMS.Tickets.add_update(
                 community,
                 ticket.id,
                 "Corrected activity update",
                 :public,
                 original.id,
                 current.lifecycle_version,
                 current.workflow_version,
                 actor,
                 corrected_command
               )
    end

    superseded_operation_ref = receipt_operation(actor, corrected_command)

    correction =
      Repo.get_by!(TicketUpdate, ticket_id: ticket.id, body: "Corrected activity update")

    superseded =
      Repo.get_by!(TicketLog, article_id: ticket.id, operation_ref: superseded_operation_ref)

    assert superseded.action == :public_update_superseded
    assert superseded.payload == %{"update_id" => correction.id, "supersedes_id" => original.id}
    assert superseded.actor_ref == actor.login
    assert superseded.community_id == community.id

    assert Repo.aggregate(
             from(update in TicketUpdate, where: update.ticket_id == ^ticket.id),
             :count
           ) == 2

    assert Repo.get!(TicketState, ticket.id).workflow_version == initial.workflow_version + 2

    for command_id <- [published_command, corrected_command] do
      operation_ref = receipt_operation(actor, command_id)

      assert Repo.aggregate(
               from(log in TicketLog, where: log.operation_ref == ^operation_ref),
               :count
             ) == 1

      assert Repo.aggregate(
               from(event in Event,
                 where:
                   event.operation_ref == ^operation_ref and event.event == "ticket.notification"
               ),
               :count
             ) == 0
    end

    assert {:ok, history} = CMS.Tickets.activity_internal(community, ticket.id, actor)

    assert Enum.find(history.entries, &(&1.id == published.event_ref)).payload ==
             published.payload

    assert Enum.find(history.entries, &(&1.id == superseded.event_ref)).payload ==
             superseded.payload

    assert GroupherServer.Activity.Ticket.surface_actions(:article_log) == []
    assert GroupherServer.Activity.Ticket.surface_actions(:community_log) == []
    {:ok, unauthorized} = db_insert(:user)
    assert {:error, _} = CMS.Tickets.activity_internal(community, ticket.id, unauthorized)
  end

  test "internal Updates do not append public Update Activity or notifications", context do
    %{community: community, actor: actor, ticket: ticket} = context
    before_logs = Repo.aggregate(TicketLog, :count)
    before_events = Repo.aggregate(Event, :count)
    command_id = Ecto.UUID.generate()

    assert {:ok, _ticket} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Private investigation",
               :internal,
               nil,
               nil,
               ticket.workflow_version,
               actor,
               command_id
             )

    assert Repo.get_by!(TicketUpdate, ticket_id: ticket.id).visibility == :internal
    assert Repo.aggregate(TicketLog, :count) == before_logs
    assert Repo.aggregate(Event, :count) == before_events
    assert Repo.get!(TicketState, ticket.id).workflow_version == ticket.workflow_version + 1
  end

  test "Worker creation records created on its own stream exactly once", context do
    %{community: community, actor: actor, ticket: ticket} = context
    command_id = Ecto.UUID.generate()

    assert {:ok, worker} =
             CMS.Tickets.create_worker(
               community,
               ticket.id,
               %{title: "Tracked Worker"},
               ticket.workflow_version,
               actor,
               command_id
             )

    assert {:ok, replayed} =
             CMS.Tickets.create_worker(
               community,
               ticket.id,
               %{title: "Tracked Worker"},
               ticket.workflow_version,
               actor,
               command_id
             )

    assert replayed.id == worker.id
    assert Repo.get!(TicketState, ticket.id).workflow_version == ticket.workflow_version + 1
    log = Repo.get_by!(TicketLog, article_id: worker.id, action: :created)
    operation_ref = receipt_operation(actor, command_id)
    assert log.operation_ref == operation_ref
    assert log.actor_type == :user
    assert log.actor_ref == actor.login
    assert log.community_id == community.id
    assert log.source == :api

    assert Repo.aggregate(
             from(log in TicketLog, where: log.operation_ref == ^operation_ref),
             :count
           ) ==
             1

    assert Repo.aggregate(
             from(relation in CMS.Model.TicketWorker,
               where: relation.worker_ticket_id == ^worker.id
             ),
             :count
           ) == 1

    assert {:ok, history} = CMS.Tickets.activity_internal(community, worker.id, actor)
    assert Enum.map(history.entries, & &1.action) == [:created]
  end

  defp receipt_operation(actor, command_id) do
    Repo.get_by!(CommandReceipt, initiator_key: to_string(actor.id), command_id: command_id).operation_ref
  end

  test "failed public Update Activity rolls back the Update, version and Outbox", context do
    %{community: community, actor: actor, ticket: ticket} = context

    assert {:ok, _} =
             CMS.Tickets.add_update(
               community,
               ticket.id,
               "Valid original",
               :public,
               nil,
               ticket.lifecycle_version,
               ticket.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    original = Repo.get_by!(TicketUpdate, ticket_id: ticket.id)
    {:ok, current} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    before_state = Repo.get!(TicketState, ticket.id)
    before_logs = Repo.aggregate(TicketLog, :count)
    before_events = Repo.aggregate(Event, :count)

    Repo.query!("""
    ALTER TABLE activity.ticket_logs ADD CONSTRAINT ticket_update_activity_failure_test
      CHECK (action NOT IN ('public_update_published', 'public_update_superseded')) NOT VALID
    """)

    try do
      for supersedes_id <- [nil, original.id] do
        assert {:error, _} =
                 CMS.Tickets.add_update(
                   community,
                   ticket.id,
                   "Must roll back",
                   :public,
                   supersedes_id,
                   current.lifecycle_version,
                   current.workflow_version,
                   actor,
                   Ecto.UUID.generate()
                 )

        assert Repo.get!(TicketState, ticket.id) == before_state

        assert Repo.all(from(update in TicketUpdate, where: update.ticket_id == ^ticket.id)) == [
                 original
               ]

        assert Repo.aggregate(TicketLog, :count) == before_logs
        assert Repo.aggregate(Event, :count) == before_events
      end
    after
      Repo.query!(
        "ALTER TABLE activity.ticket_logs DROP CONSTRAINT ticket_update_activity_failure_test"
      )
    end
  end

  test "failed Worker created Activity rolls back the aggregate and parent effects", context do
    %{community: community, actor: actor, ticket: ticket} = context
    before_state = Repo.get!(TicketState, ticket.id)

    models = [
      Article,
      CMS.Model.ArticleWorkingCopy,
      CMS.Model.ArticleBody,
      TicketState,
      CMS.Model.TicketWorker,
      CMS.Model.ArticleAssetRef,
      TicketLog,
      Event
    ]

    counts = Map.new(models, fn model -> {model, Repo.aggregate(model, :count)} end)

    Repo.query!("""
    ALTER TABLE activity.ticket_logs ADD CONSTRAINT ticket_worker_activity_failure_test
      CHECK (action <> 'created') NOT VALID
    """)

    try do
      assert {:error, _} =
               CMS.Tickets.create_worker(
                 community,
                 ticket.id,
                 %{title: "Must roll back Worker"},
                 ticket.workflow_version,
                 actor,
                 Ecto.UUID.generate()
               )

      assert Repo.get!(TicketState, ticket.id) == before_state
      for {model, count} <- counts, do: assert(Repo.aggregate(model, :count) == count)
    after
      Repo.query!(
        "ALTER TABLE activity.ticket_logs DROP CONSTRAINT ticket_worker_activity_failure_test"
      )
    end
  end

  test "Ticket Activity rejects legacy Update actions at the database boundary", context do
    log = Repo.get_by!(TicketLog, article_id: context.ticket.id, action: :created)
    actions = Ecto.Enum.values(TicketLog, :action)
    contracts = GroupherServer.Activity.Ticket.contracts()

    for action <- [:public_update_published, :public_update_superseded] do
      assert action in actions
      assert Map.has_key?(contracts, action)
    end

    for action <- ["update_added", "update_superseded"] do
      refute action in Enum.map(actions, &Atom.to_string/1)

      assert {:error, %Postgrex.Error{postgres: %{constraint: "ticket_logs_action_check"}}} =
               Repo.transaction(fn ->
                 case Repo.query("UPDATE activity.ticket_logs SET action = $1 WHERE id = $2", [
                        action,
                        log.id
                      ]) do
                   {:error, error} -> Repo.rollback(error)
                   {:ok, _} -> flunk("accepted a legacy Ticket Update action")
                 end
               end)
    end
  end

  defp create_ticket(community, post, actor, title \\ "Ticket #{Ecto.UUID.generate()}") do
    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: title, digest: "Ticket summary"},
        actor,
        Ecto.UUID.generate()
      )

    ticket
  end

  defp create_and_publish_ticket(community, post, actor) do
    ticket = create_ticket(community, post, actor)
    {:ok, internal} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    {:ok, _ticket_id} =
      CMS.Tickets.publish(
        community,
        ticket.id,
        "Reviewed initial publication",
        internal.working_copy_revision,
        internal.lifecycle_version,
        internal.workflow_version,
        actor,
        Ecto.UUID.generate(),
        CMS.Tickets.Publication.preview_anchor(community, ticket.id)
      )

    {:ok, published} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    published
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

    user
  end

  defp reset_publish_throttle(user) do
    assert {:ok, _throttle} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
               :last_publish_time,
               user,
               minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
             )
  end
end
