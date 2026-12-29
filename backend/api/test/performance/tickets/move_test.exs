Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.TicketMoveTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase
  alias CMS.Model.{Author, TicketState}

  @moduletag :performance

  @move """
  mutation MoveTicket($commandId: UUID!, $community: String!, $id: UUID!,
    $status: TicketStatusEnum, $rank: Int!, $expectedWorkflowVersion: Int!) {
    moveTicket(commandId: $commandId, community: $community, id: $id, status: $status,
      rank: $rank, expectedWorkflowVersion: $expectedWorkflowVersion) {
      id status rank workflowVersion publicationState
    }
  }
  """

  @tag timeout: 120_000
  @tag :nightly_performance
  @tag scenario_case: "ticket.move/column-scale"
  test "measures same-column and cross-column moves and rejects a stale workflow version" do
    for population <- [10, 100, 1000] do
      {community, post, _, actor} = mock_article(:post)
      conn = manager(community, actor)

      {:ok, target} =
        CMS.Tickets.create_from_post(
          community,
          post.id,
          %{title: "Ticket to move"},
          actor,
          Ecto.UUID.generate()
        )

      peer_ids = create_column_peers(community, post.author_id, population - 1)

      assert {:ok, %{page_info: %{total_count: ^population}}} =
               CMS.Tickets.Query.page_internal(community, actor, %{status: :todo}, %{
                 offset: %{page: 1, size: 1}
               })

      {:ok, _} =
        CMS.Tickets.create_worker(
          community,
          target.id,
          %{title: "Move prerequisite"},
          target.workflow_version,
          actor,
          Ecto.UUID.generate()
        )

      {:ok, target} = CMS.Tickets.internal_ticket(community, target.id, actor)
      positions_before = positions(peer_ids)
      same = move(conn, community, target, nil, "TODO", population, population, "same-column")
      assert positions(peer_ids) == positions_before
      assert List.last(positions([target.id | peer_ids])) == {target.id, :todo, population}

      cross = move(conn, community, same, "WIP", "WIP", 0, population, "cross-column")
      assert positions(peer_ids) == positions_before
      assert [{_, :wip, 0}] = positions([cross.id])

      stale = variables(community, same, "WIP", 1)
      assert mutation_error?(conn, @move, stale, 6302)
      assert [{_, :wip, 0}] = positions([cross.id])
    end
  end

  defp manager(community, actor) do
    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.slug => %{permissions: %{"ticket.transition" => true}}},
        community_permissions: %{}
      }
    )
  end

  # Peer tickets only establish column population. The measured ticket and its
  # worker use their public commands and have the normal source and activity.
  defp create_column_peers(community, author_id, count) do
    author = Repo.get!(Author, author_id)
    body_bag = mock_body_bag(mock_rich_text("Column fixture"))

    {:ok, ids} =
      Repo.transaction(fn ->
        Enum.map(1..count, fn index ->
          attrs = %{title: "Scenario rank #{index}", digest: "Column fixture", body_bag: body_bag}

          {:ok, %{article: article}} =
            CMS.Tickets.Content.create_workspace(community, attrs, author, Ecto.UUID.generate())

          binding =
            Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

          %TicketState{}
          |> TicketState.changeset(%{
            article_id: article.id,
            article_binding_id: binding.id,
            type: :user,
            status: :todo,
            priority: 1,
            rank: 0,
            workflow_version: 1
          })
          |> Repo.insert!()

          article.id
        end)
      end)

    ids
  end

  defp move(conn, community, ticket, input, expected, rank, population, operation) do
    {data, sample} =
      SqlCase.request(conn, "MoveTicket", variables(community, ticket, input, rank),
        document: @move
      )

    assert %{
             "status" => ^expected,
             "rank" => ^rank,
             "publicationState" => "DRAFT",
             "workflowVersion" => version
           } = data["moveTicket"]

    assert version == ticket.workflow_version + 1

    updated_rows =
      sample.queries
      |> Enum.filter(&(&1.source == "ticket_states" and &1.verb == "UPDATE"))
      |> Enum.sum_by(&(&1.rows || 0))

    assert updated_rows == 1

    SqlCase.publish(
      "ticket.move/column-scale",
      sample,
      %{identity: "ticket-manager", population: population, move: operation},
      %{"ticket-state-updated-rows" => updated_rows}
    )

    %{ticket | workflow_version: version}
  end

  defp variables(community, ticket, status, rank) do
    %{
      community: community.slug,
      id: ticket.id,
      status: status,
      rank: rank,
      commandId: Ecto.UUID.generate(),
      expectedWorkflowVersion: ticket.workflow_version
    }
  end

  defp positions(ids) do
    Repo.all(
      from(state in TicketState,
        where: state.article_id in ^ids,
        order_by: [asc: state.rank, asc: state.article_id],
        select: {state.article_id, state.status, state.rank}
      )
    )
  end
end
