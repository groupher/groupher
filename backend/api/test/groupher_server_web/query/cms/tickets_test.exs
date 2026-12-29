defmodule GroupherServer.Test.Query.CMS.Tickets do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"
  alias GroupherServer.CMS
  alias CMS.Model.CommunityAdmin

  setup do
    {community, post, _attrs, user} = mock_article(:post)

    grants = %{
      "ticket.create" => true,
      "ticket.update" => true,
      "ticket.manage_visibility" => true,
      "ticket.read_internal" => true
    }

    admin = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: user.id)

    Repo.update!(CommunityAdmin.changeset(admin, %{is_lord: false, permissions: grants}))

    actor = user

    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: "GraphQL Ticket", digest: "Public summary"},
        actor,
        Ecto.UUID.generate()
      )

    {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:ok, _ticket_id} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Reviewed for public release",
               draft.working_copy_revision,
               draft.lifecycle_version,
               draft.workflow_version,
               actor,
               Ecto.UUID.generate(),
               CMS.Tickets.Publication.preview_anchor(community, ticket.id)
             )

    {:ok, published_ticket} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    assert is_integer(published_ticket.inner_id)

    guest_conn = simu_conn(:guest)

    internal_conn =
      simu_conn(:user, actor,
        passport: %{
          global: %{is_root: false, permissions: %{}},
          communities: %{},
          community_permissions: %{}
        }
      )

    {:ok, ~m(community post published_ticket actor guest_conn internal_conn)a}
  end

  test "内部更新携带生命周期版本时返回业务错误且不改变工单版本", ctx do
    ticket = ctx.published_ticket

    assert {:error, _} =
             CMS.Tickets.add_update(
               ctx.community,
               ticket.id,
               "Internal update",
               :internal,
               nil,
               ticket.lifecycle_version,
               ticket.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, current} = CMS.Tickets.internal_ticket(ctx.community, ticket.id, ctx.actor)
    assert current.workflow_version == ticket.workflow_version
  end

  test "anonymous Post progress query executes through the real Ticket Gate", context do
    result =
      gq_query(context.guest_conn, S.Ticket.q(:post_progress), %{
        community: context.community.slug,
        ids: [context.post.inner_id]
      })

    assert [%{"status" => "TODO", "total" => 1, "completed" => 0}] = result
  end

  test "anonymous cards distinguish pending, unavailable and ready feedback", ctx do
    alias CMS.Tickets.{InteractionIntents, Model.InteractionIntent}
    import Ecto.Query
    c = ctx.community
    variables = %{community: c.slug}
    assert {:ok, _} = CMS.Interactions.upvote(ctx.post, ctx.actor, Ecto.UUID.generate())

    query = """
    query TicketCards($community: String!) {
      ticketKanban(community: $community) {
        todo { entries { innerId feedbackSummary {
          sourceCount upvotesCount commentsCount views
          participation { state participantsCount previewUsers { ref login } membershipRevision }
        } } }
        wip { entries { innerId feedbackSummary { sourceCount } } }
        done { entries { innerId feedbackSummary { sourceCount } } }
      }
    }
    """

    card = fn expected_votes ->
      assert %{"todo" => %{"entries" => [%{"feedbackSummary" => summary}]}} =
               gq_query(ctx.guest_conn, query, variables)

      assert summary["sourceCount"] == 1
      assert summary["upvotesCount"] == expected_votes
      summary["participation"]
    end

    assert %{"state" => "PENDING", "participantsCount" => nil, "previewUsers" => nil} = card.(0)

    GroupherServer.Test.PostUpvoteFixture.project!(ctx.post)

    job_id =
      Repo.one!(from(q in InteractionIntent, where: q.community_id == ^c.id, select: min(q.id)))

    assert {:ok, failed} = InteractionIntents.failed(job_id)
    assert failed > 0
    assert %{"state" => "UNAVAILABLE", "participantsCount" => nil} = card.(1)
    assert {:ok, :pass} = InteractionIntents.consume(c.id, job_id)

    assert %{
             "state" => "READY",
             "participantsCount" => 1,
             "previewUsers" => [%{"ref" => ref, "login" => login}]
           } = card.(1)

    assert login == ctx.actor.login
    assert ref != to_string(ctx.actor.id)

    sources = """
    query PagedTicketFeedbackSources($community: String!, $ticketNumber: Int!) {
      ticketFeedbackSources(community: $community, ticketNumber: $ticketNumber) {
        totalCount scopeParticipation { state participantsCount }
        entries { sourceType sourceRef canReadParticipants participation { participantsCount previewUsers { login } } }
      }
    }
    """

    assert %{
             "totalCount" => 1,
             "scopeParticipation" => %{"state" => "READY", "participantsCount" => 1},
             "entries" => [
               %{
                 "sourceType" => "POST",
                 "sourceRef" => source_ref,
                 "canReadParticipants" => false,
                 "participation" => %{"previewUsers" => []}
               }
             ]
           } =
             gq_query(
               ctx.guest_conn,
               sources,
               Map.put(variables, :ticketNumber, ctx.published_ticket.inner_id)
             )

    assert source_ref == to_string(ctx.post.inner_id)
  end

  test "workbench links a public document comment by its public path and replays the same command",
       ctx do
    admin = Repo.get_by!(CommunityAdmin, community_id: ctx.community.id, user_id: ctx.actor.id)

    Repo.update!(
      CommunityAdmin.changeset(admin, %{
        permissions: Map.put(admin.permissions, "ticket.link_source", true)
      })
    )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
               :last_publish_time,
               ctx.actor,
               minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
             )

    {_, doc, _, _} = mock_article(:doc, ctx.community, ctx.actor)

    {:ok, comment} =
      CMS.Comments.create_comment(:doc, doc, mock_comment(), ctx.actor, Ecto.UUID.generate())

    mutation = """
    mutation LinkTicketSource($community: String!, $ticketId: UUID!, $commandId: UUID!, $version: Int!, $path: TicketSourcePathInput!) {
      linkTicketSource(community: $community, ticketId: $ticketId, commandId: $commandId,
        expectedWorkflowVersion: $version, type: COMMENT, sourcePath: $path) {
        sources { type parentThread parentNumber commentNumber }
      }
    }
    """

    variables = %{
      community: ctx.community.slug,
      ticketId: ctx.published_ticket.id,
      version: ctx.published_ticket.workflow_version,
      commandId: Ecto.UUID.generate(),
      path: %{parentThread: "DOC", parentNumber: doc.inner_id, commentNumber: comment.inner_id}
    }

    assert query_error?(ctx.guest_conn, mutation, variables)
    query_result = fn -> gq_mutation(ctx.internal_conn, mutation, variables) end
    assert %{"sources" => sources} = query_result.()

    assert [%{"parentThread" => "DOC", "parentNumber" => parent, "commentNumber" => number}] =
             Enum.filter(sources, &(&1["type"] == "COMMENT"))

    assert parent == doc.inner_id
    assert number == comment.inner_id
    assert %{"sources" => ^sources} = query_result.()
  end

  test "workbench edits a dependency and the public timeline isolates a draft endpoint", ctx do
    %{community: community, published_ticket: ticket, actor: actor} = ctx

    {:ok, draft} =
      CMS.Tickets.create_from_post(
        community,
        ctx.post.id,
        %{title: "Private prerequisite"},
        actor,
        Ecto.UUID.generate()
      )

    mutation = """
    mutation SetTicketDependency($community: String!, $id: UUID!, $pred: UUID!, $version: Int!, $commandId: UUID!) {
      setTicketDependency(community: $community, id: $id, predecessorId: $pred, predecessorEndpoint: START,
        successorEndpoint: FINISH, present: true, expectedWorkflowVersion: $version, commandId: $commandId) { id }
    }
    """

    variables = %{
      community: community.slug,
      id: ticket.id,
      pred: draft.id,
      version: ticket.workflow_version,
      commandId: Ecto.UUID.generate()
    }

    assert query_error?(ctx.guest_conn, mutation, variables)
    assert %{"id" => id} = gq_mutation(ctx.internal_conn, mutation, variables)
    assert id == ticket.id

    query = """
    query Edges($community: String!, $id: UUID!) {
      ticketDependenciesInternal(community: $community, id: $id) { predecessorTitle successorEndpoint waiting }
    }
    """

    assert [
             %{
               "predecessorTitle" => "Private prerequisite",
               "successorEndpoint" => "FINISH",
               "waiting" => true
             }
           ] =
             gq_query(ctx.internal_conn, query, Map.take(variables, [:community, :id]))

    timeline = """
    query Timeline($community: String!){
      ticketTimeline(community: $community, windowStart: "2026-12-01T00:00:00Z", windowEnd: "2027-01-01T00:00:00Z", unscheduled: true) {
        entries { id title } dependencies { predecessorId successorId waiting }
      }
    }
    """

    assert %{
             "entries" => [%{"id" => public_id, "title" => "GraphQL Ticket"}],
             "dependencies" => []
           } =
             gq_query(ctx.guest_conn, timeline, %{community: community.slug})

    assert public_id == to_string(ticket.inner_id)
  end

  test "public Ticket query returns only published content and typed sources", context do
    %{community: community, published_ticket: ticket, guest_conn: guest_conn} = context

    result =
      guest_conn
      |> gq_query(S.Ticket.q(:ticket), %{
        community: community.slug,
        innerId: ticket.inner_id
      })

    assert result["id"] == to_string(ticket.inner_id)
    assert result["innerId"] == ticket.inner_id
    assert result["type"] == "USER"
    assert result["publicationState"] == "PUBLISHED"
    assert result["title"] == "GraphQL Ticket"
    assert result["digest"] == "Public summary"
    assert is_nil(result["draftContent"])
    assert result["publishedContent"]["title"] == "GraphQL Ticket"
    assert is_nil(result["hasUnpublishedChanges"])
    assert is_nil(result["publicationPreview"])

    assert [%{"type" => "POST", "innerId" => post_inner_id, "title" => post_title}] =
             result["sources"]

    assert is_integer(post_inner_id)
    assert is_binary(post_title)
  end

  test "Ticket internal query requires internal read permission and exposes versions", context do
    %{
      community: community,
      published_ticket: ticket,
      guest_conn: guest_conn,
      internal_conn: internal_conn
    } = context

    variables = %{community: community.slug, id: ticket.id}
    query = S.Ticket.q(:ticket_internal)

    assert guest_conn |> query_error?(query, variables)

    result = internal_conn |> gq_query(query, variables)

    assert result["id"] == ticket.id
    assert result["publicationState"] == "PUBLISHED"
    assert is_nil(result["workingCopyRevision"])
    assert is_integer(result["lifecycleVersion"])
    assert is_integer(result["workflowVersion"])
    assert byte_size(result["publicationPreview"]) == 64
    assert is_nil(result["draftContent"])
    assert result["publishedContent"]["digest"] == "Public summary"
  end

  @tag :graphql_cost_measurement
  test "records native analysis and resolver SQL on identical pagination inputs", ctx do
    alias GroupherServerWeb.GraphQL.ComplexityReplay

    assert {:ok, _} = CMS.Communities.Subscriptions.Setup.subscribe(ctx.community, ctx.actor)
    offset = %{"offset" => %{"page" => 1, "size" => 20}}
    cursor = %{"cursor" => %{"first" => 20}}

    subscriptions = """
    query ReplaySubscriptions($login: String!, $pagi: PagiInput) {
      subscribedCommunities(login: $login, pagi: $pagi) {
        entries { slug }
        pageInfo { hasNextPage }
      }
    }
    """

    nested = """
    query ReplayNestedTicket($community: String!, $outer: PagiInput, $inner: PagiInput) {
      ticketPageInternal(community: $community, pagi: $outer) {
        entries { activity(pagi: $inner) { entries { id action } } }
      }
    }
    """

    column = "{ entries { title } pageInfo { hasNextPage } }"

    kanban = fn columns ->
      selection = Enum.map_join(columns, " ", &"#{&1} #{column}")

      """
      query ReplayKanban($community: String!, $pagi: PagiInput) {
        ticketKanban(community: $community, pagi: $pagi) { #{selection} }
      }
      """
    end

    kanban_typename = """
    query ReplayKanbanTypename($community: String!, $pagi: PagiInput) {
      ticketKanbanInternal(community: $community, pagi: $pagi) { __typename }
    }
    """

    scenarios = [
      {"subscriptions-offset", subscriptions, %{"login" => ctx.actor.login, "pagi" => offset}},
      {"subscriptions-cursor", subscriptions, %{"login" => ctx.actor.login, "pagi" => cursor}},
      {"ticket-nested", nested,
       %{
         "community" => ctx.community.slug,
         "outer" => offset,
         "inner" => %{"offset" => %{"page" => 1, "size" => 10}}
       }},
      {"kanban-single", kanban.(["todo"]),
       %{"community" => ctx.community.slug, "pagi" => offset}},
      {"kanban-three", kanban.(["todo", "wip", "done"]),
       %{"community" => ctx.community.slug, "pagi" => offset}}
    ]

    typename_scenarios =
      for size <- [1, 20, 100] do
        {"kanban-typename-#{size}", kanban_typename,
         %{"community" => ctx.community.slug, "pagi" => %{"offset" => %{"size" => size}}}}
      end

    for {scenario, query, variables} <- scenarios ++ typename_scenarios do
      analysis = fn -> ComplexityReplay.analyze(query, variables, nil) end
      internal? = scenario == "ticket-nested" or query == kanban_typename
      conn = if internal?, do: ctx.internal_conn, else: ctx.guest_conn
      execute = fn -> gq_query(conn, query, variables) end
      assert {:ok, _} = analysis.()
      assert is_map(execute.())

      {analysis_us, analysis_sql, {:ok, cost}} = cost_measurement(analysis)
      {request_us, request_sql, response} = cost_measurement(execute)

      assert is_map(response)

      if scenario == "ticket-nested" do
        assert %{"entries" => [%{"activity" => %{"entries" => entries}}]} = response
        assert is_list(entries)
      end

      if query == kanban_typename do
        assert %{"__typename" => "TicketKanbanColumns"} = response
        assert cost.score == variables["pagi"]["offset"]["size"] + 1
      end

      assert analysis_sql == 0
      assert request_sql > 0

      if System.get_env("GRAPHQL_COST_MEASURE") == "1" do
        IO.puts(
          Jason.encode!(%{
            scenario: scenario,
            score: cost.score,
            timer_unit: "microsecond",
            analysis_us: analysis_us,
            analysis_sql: analysis_sql,
            request_us: request_us,
            request_sql: request_sql
          })
        )
      end
    end
  end

  defp cost_measurement(fun) do
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(ref, event, &__MODULE__.observe_cost_query/4, {self(), ref})

    try do
      {elapsed, result} = :timer.tc(fun)
      {elapsed, drain_cost_queries(ref, 0), result}
    after
      :telemetry.detach(ref)
    end
  end

  @doc false
  def observe_cost_query(_event, _measurements, _metadata, {owner, ref}) do
    if self() == owner or owner in Process.get(:"$callers", []) do
      send(owner, {:cost_query, ref})
    end
  end

  defp drain_cost_queries(ref, count) do
    receive do
      {:cost_query, ^ref} -> drain_cost_queries(ref, count + 1)
    after
      0 -> count
    end
  end
end
