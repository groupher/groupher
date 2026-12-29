Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.TicketTransitionTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Performance
  alias Performance.SqlCase
  @moduletag :performance

  @tag scenario_case: "ticket.transition/user-start"
  test "starts a User Ticket and verifies workflow version without publication" do
    {community, post, _, actor} = mock_article(:post)

    conn = ticket_manager(community, actor)

    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: "Scenario Ticket", digest: "Summary"},
        actor,
        Ecto.UUID.generate()
      )

    worker_attrs = %{title: "Scenario Worker"}

    assert {:ok, worker} =
             CMS.Tickets.create_worker(
               community,
               ticket.id,
               worker_attrs,
               ticket.workflow_version,
               actor,
               Ecto.UUID.generate()
             )

    assert worker.type == :worker
    {:ok, ticket} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    params = %{
      community: community.slug,
      id: ticket.id,
      status: "WIP",
      expectedWorkflowVersion: ticket.workflow_version,
      commandId: Ecto.UUID.generate()
    }

    {data, sample} = SqlCase.request(conn, "TransitionTicket", params)
    assert sample.status == "collected", inspect(Map.take(sample, [:status, :errorCodes]))

    assert %{"status" => "WIP", "publicationState" => "DRAFT", "workflowVersion" => revision} =
             data["transitionTicket"]

    assert revision == ticket.workflow_version + 1
    assert {:ok, %{status: :wip}} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    assert {:ok, %{entries: []}} = CMS.Tickets.page_public(community)

    conflict = %{params | status: "DONE", commandId: Ecto.UUID.generate()}
    assert mutation_error?(conn, SqlCase.document("TransitionTicket"), conflict, 6302)

    assert {:ok, %{status: :wip, workflow_version: ^revision}} =
             CMS.Tickets.internal_ticket(community, ticket.id, actor)

    SqlCase.publish("ticket.transition/user-start", sample, %{
      identity: "ticket-manager",
      size: 1,
      publication: "draft"
    })
  end

  @tag scenario_case: "ticket.transition/worker-complete"
  test "completes a Worker and reads its progress through the parent Ticket" do
    {community, actor, ticket, worker} = ticket_with_worker()
    conn = ticket_manager(community, actor)
    {:ok, _} = set_status(community, actor, ticket, :wip)
    {:ok, worker} = set_status(community, actor, worker, :wip)

    {data, sample} = SqlCase.request(conn, "TransitionTicket", params(community, worker, "DONE"))

    assert %{"type" => "WORKER", "status" => "DONE", "workflowVersion" => version} =
             data["transitionTicket"]

    assert version == worker.workflow_version + 1

    assert {:ok, %{status: :wip, workers: [%{status: :done}]}} =
             CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:ok, %{entries: []}} = CMS.Tickets.page_public(community)
    publish_status("ticket.transition/worker-complete", sample, "worker")
  end

  @tag scenario_case: "ticket.transition/user-workers-incomplete"
  test "a parent cannot complete with unfinished Worker Tickets" do
    {community, actor, ticket, worker} = ticket_with_worker()
    conn = ticket_manager(community, actor)
    {:ok, started} = set_status(community, actor, ticket, :wip)

    {data, sample} =
      SqlCase.request(conn, "TransitionTicket", params(community, started, "DONE"),
        expected_error: 6305
      )

    assert get_in(data, ["transitionTicket"]) == nil
    assert sample.errorCodes == [6305]
    parent_version = started.workflow_version

    assert {:ok, %{status: :wip, workflow_version: ^parent_version, workers: [%{status: :todo}]}} =
             CMS.Tickets.internal_ticket(community, ticket.id, actor)

    assert {:ok, %{status: :todo}} = CMS.Tickets.internal_ticket(community, worker.id, actor)
    publish_status("ticket.transition/user-workers-incomplete", sample, "user")
  end

  @tag scenario_case: "ticket.transition/case-resolve"
  test "resolves a Case while retaining its member and keeping work internal" do
    {community, actor, ticket, _worker} = ticket_with_worker()
    conn = ticket_manager(community, actor)

    {:ok, case_ticket} =
      CMS.Tickets.create_case(
        community,
        %{
          title: "Scenario Case",
          member_ticket_id: ticket.id,
          body_bag: mock_body_bag(mock_rich_text("Case details"))
        },
        actor,
        Ecto.UUID.generate()
      )

    {data, sample} =
      SqlCase.request(conn, "TransitionTicket", params(community, case_ticket, "RESOLVED"))

    assert %{"type" => "CASE", "status" => "RESOLVED", "workflowVersion" => version} =
             data["transitionTicket"]

    assert version == case_ticket.workflow_version + 1
    member_id = ticket.id

    assert {:ok, %{status: :resolved, members: [%{id: ^member_id}]}} =
             CMS.Tickets.internal_ticket(community, case_ticket.id, actor)

    assert {:ok, %{status: :todo}} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    assert {:ok, %{entries: []}} = CMS.Tickets.page_public(community)
    publish_status("ticket.transition/case-resolve", sample, "case")
  end

  defp ticket_manager(community, actor) do
    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          community.slug => %{
            permissions:
              Map.new(
                ~w(ticket.create ticket.link_source ticket.read_internal ticket.update ticket.transition),
                &{&1, true}
              )
          }
        },
        community_permissions: %{}
      }
    )
  end

  defp ticket_with_worker do
    {community, post, _, actor} = mock_article(:post)

    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: "Scenario Ticket"},
        actor,
        Ecto.UUID.generate()
      )

    {:ok, worker} =
      CMS.Tickets.create_worker(
        community,
        ticket.id,
        %{title: "Scenario Worker"},
        ticket.workflow_version,
        actor,
        Ecto.UUID.generate()
      )

    {:ok, ticket} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    {community, actor, ticket, worker}
  end

  defp set_status(community, actor, ticket, status) do
    CMS.Tickets.transition(
      community,
      ticket.id,
      status,
      ticket.workflow_version,
      actor,
      Ecto.UUID.generate()
    )
  end

  defp params(community, ticket, status) do
    %{
      community: community.slug,
      id: ticket.id,
      status: status,
      expectedWorkflowVersion: ticket.workflow_version,
      commandId: Ecto.UUID.generate()
    }
  end

  defp publish_status(key, sample, type) do
    SqlCase.publish(key, sample, %{
      identity: "ticket-manager",
      size: 1,
      type: type,
      publication: "draft"
    })
  end
end
