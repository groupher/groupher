Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.TicketPublicationTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase

  @moduletag :performance

  @publish """
  mutation PublishTicket($community: String!, $id: ID!, $commandId: ID!,
    $reason: String!, $revision: Int!, $expectedPreview: String!,
    $expectedLifecycleVersion: Int!, $expectedWorkflowVersion: Int!) {
    publishTicket(community: $community, id: $id, commandId: $commandId,
      reason: $reason, revision: $revision, expectedPreview: $expectedPreview,
      expectedLifecycleVersion: $expectedLifecycleVersion,
      expectedWorkflowVersion: $expectedWorkflowVersion) {
      id status publicationState lifecycleVersion workflowVersion
    }
  }
  """

  @unpublish """
  mutation MoveTicketToDraft($community: String!, $id: ID!, $commandId: ID!,
    $reason: String!, $expectedLifecycleVersion: Int!) {
    moveTicketToDraft(community: $community, id: $id, commandId: $commandId,
      reason: $reason, expectedLifecycleVersion: $expectedLifecycleVersion) {
      id status publicationState lifecycleVersion workflowVersion
    }
  }
  """

  setup do
    {community, post, _, actor} = mock_article(:post)

    conn =
      simu_conn(:user, actor,
        passport: %{
          global: %{is_root: false, permissions: %{}},
          communities: %{community.slug => %{permissions: %{"ticket.manage_visibility" => true}}},
          community_permissions: %{}
        }
      )

    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: "Scenario Ticket", digest: "Reviewed summary"},
        actor,
        Ecto.UUID.generate()
      )

    {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, actor)
    %{community: community, actor: actor, draft: draft, conn: conn}
  end

  @tag scenario_case: "ticket.publish/reviewed-draft"
  test "publishes the reviewed revision and makes it visible to guests", ctx do
    %{community: community, draft: draft, conn: conn} = ctx
    assert {:ok, %{entries: []}} = CMS.Tickets.page_public(community)

    variables =
      Map.merge(lifecycle_variables(community, draft), %{
        revision: draft.working_copy_revision,
        expectedPreview: draft.publication_preview,
        expectedWorkflowVersion: draft.workflow_version
      })

    {data, sample} = SqlCase.request(conn, "PublishTicket", variables, document: @publish)
    assert sample.errorCodes == []

    assert %{"publicationState" => "PUBLISHED", "status" => "TODO", "lifecycleVersion" => version} =
             data["publishTicket"]

    assert version == draft.lifecycle_version + 1

    assert {:ok, %{entries: [%{title: "Scenario Ticket"}]}} = CMS.Tickets.page_public(community)

    SqlCase.publish("ticket.publish/reviewed-draft", sample, %{
      identity: "ticket-manager",
      publication: "draft"
    })
  end

  @tag scenario_case: "ticket.unpublish/public-to-draft"
  test "returns a public ticket to draft without changing its workflow status", ctx do
    %{community: community, actor: actor, draft: draft, conn: conn} = ctx

    assert {:ok, _} =
             CMS.Tickets.publish(
               community,
               draft.id,
               "Publish reviewed fixture",
               draft.working_copy_revision,
               draft.lifecycle_version,
               draft.workflow_version,
               actor,
               Ecto.UUID.generate(),
               draft.publication_preview
             )

    {:ok, published} = CMS.Tickets.internal_ticket(community, draft.id, actor)
    assert {:ok, _} = CMS.Tickets.public_ticket(community, published.inner_id)
    variables = lifecycle_variables(community, published)
    {data, sample} = SqlCase.request(conn, "MoveTicketToDraft", variables, document: @unpublish)
    assert sample.errorCodes == []

    assert %{"publicationState" => "DRAFT", "status" => "TODO", "lifecycleVersion" => version} =
             data["moveTicketToDraft"]

    assert version == published.lifecycle_version + 1
    assert {:error, _} = CMS.Tickets.public_ticket(community, published.inner_id)

    SqlCase.publish("ticket.unpublish/public-to-draft", sample, %{
      identity: "ticket-manager",
      publication: "published"
    })
  end

  defp lifecycle_variables(community, ticket) do
    %{
      community: community.slug,
      id: ticket.id,
      commandId: Ecto.UUID.generate(),
      reason: "Reviewed visibility change",
      expectedLifecycleVersion: ticket.lifecycle_version
    }
  end
end
