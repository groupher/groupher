Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.TicketReadTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase

  @moduletag :performance

  setup do
    {community, post, _, actor} = mock_article(:post)

    %{
      community: community,
      post: post,
      actor: actor,
      guest: simu_conn(:guest),
      manager:
        simu_conn(:user, actor,
          passport: %{
            global: %{is_root: false, permissions: %{}},
            communities: %{community.slug => %{permissions: %{"ticket.read_internal" => true}}},
            community_permissions: %{}
          }
        )
    }
  end

  @tag scenario_case: "ticket.page/public-and-internal"
  test "measures guest and internal list pages with different visibility", ctx do
    a = ticket(ctx, "Alpha public")
    b = ticket(ctx, "Beta public")
    draft = ticket(ctx, "Private draft", publish: false)

    public_ids =
      for page <- [1, 2] do
        vars = %{community: ctx.community.slug, pagi: offset_page(page, 1)}
        {data, sample} = SqlCase.request(ctx.guest, "PagedTickets", vars)

        assert %{"entries" => [%{"id" => id}], "pageInfo" => info} = data["ticketPage"]
        assert info["totalCount"] == 2
        assert info["hasNextPage"] == (page == 1)
        assert info["hasPreviousPage"] == (page == 2)

        SqlCase.publish("ticket.page/public-and-internal", sample, %{
          identity: "guest",
          population: 3,
          size: 1,
          page: page
        })

        id
      end

    assert Enum.sort(public_ids) == Enum.sort([to_string(a.inner_id), to_string(b.inner_id)])

    vars = %{community: ctx.community.slug, pagi: offset_page(1, 3)}
    {data, sample} = SqlCase.request(ctx.manager, "PagedTicketsInternal", vars)

    assert %{"entries" => entries, "pageInfo" => %{"totalCount" => 3}} =
             data["ticketPageInternal"]

    assert %{"publicationState" => "DRAFT"} =
             Enum.find(entries, &(&1["id"] == to_string(draft.id)))

    assert query_error?(ctx.guest, SqlCase.document("PagedTicketsInternal"), vars)

    SqlCase.publish("ticket.page/public-and-internal", sample, %{
      identity: "ticket-manager",
      population: 3,
      size: 3,
      page: 1
    })
  end

  @tag scenario_case: "ticket.kanban/multi-column"
  test "measures public and internal columns with independent page boundaries", ctx do
    ticket(ctx, "Alpha public")
    ticket(ctx, "Beta public")
    ticket(ctx, "Public WIP", status: :wip)
    draft = ticket(ctx, "Private draft", publish: false)
    vars = %{community: ctx.community.slug, pagi: offset_page(1, 1)}

    {data, sample} = SqlCase.request(ctx.guest, "TicketKanban", vars)
    assert_public_board(data["ticketKanban"])

    SqlCase.publish("ticket.kanban/multi-column", sample, %{
      identity: "guest",
      population: 4,
      size: 1,
      page: 1
    })

    internal_vars = %{vars | pagi: offset_page(1, 3)}
    {data, sample} = SqlCase.request(ctx.manager, "TicketKanbanInternal", internal_vars)
    internal = data["ticketKanbanInternal"]
    assert get_in(internal, ["todo", "pageInfo", "totalCount"]) == 3
    assert get_in(internal, ["wip", "pageInfo", "totalCount"]) == 1
    assert get_in(internal, ["done", "entries"]) == []
    assert Enum.any?(internal["todo"]["entries"], &(&1["id"] == to_string(draft.id)))
    assert query_error?(ctx.guest, SqlCase.document("TicketKanbanInternal"), internal_vars)

    SqlCase.publish("ticket.kanban/multi-column", sample, %{
      identity: "ticket-manager",
      population: 4,
      size: 3,
      page: 1
    })
  end

  @tag scenario_case: "ticket.detail/visibility"
  test "measures the public source projection and manager draft detail", ctx do
    published = ticket(ctx, "Public detail")
    draft = ticket(ctx, "Internal detail", publish: false)
    vars = %{community: ctx.community.slug, innerId: published.inner_id}
    {data, sample} = SqlCase.request(ctx.guest, "Ticket", vars)

    assert %{
             "publicationState" => "PUBLISHED",
             "draftContent" => nil,
             "sources" => [%{"type" => "POST", "parentNumber" => number, "isPublic" => true}]
           } = data["ticket"]

    assert number == article_inner_id(ctx.post, ctx.community)

    SqlCase.publish("ticket.detail/visibility", sample, %{
      identity: "guest",
      publication: "published",
      sources: 1
    })

    vars = %{community: ctx.community.slug, id: draft.id}
    {data, sample} = SqlCase.request(ctx.manager, "TicketInternal", vars)

    assert %{"publicationState" => "DRAFT", "draftContent" => %{"title" => "Internal detail"}} =
             data["ticketInternal"]

    assert query_error?(ctx.guest, SqlCase.document("TicketInternal"), vars)

    SqlCase.publish("ticket.detail/visibility", sample, %{
      identity: "ticket-manager",
      publication: "draft",
      sources: 1
    })
  end

  @tag scenario_case: "ticket.timeline/window"
  test "measures a public time window with overlapping, outside and draft tickets", ctx do
    ticket(ctx, "Overlapping",
      dates: %{
        planned_start_at: ~U[2026-11-01 00:00:00Z],
        planned_end_at: ~U[2027-01-01 00:00:00Z]
      }
    )

    ticket(ctx, "Outside",
      dates: %{
        planned_start_at: ~U[2027-02-01 00:00:00Z],
        planned_end_at: ~U[2027-03-01 00:00:00Z]
      }
    )

    ticket(ctx, "Private overlap",
      publish: false,
      dates: %{
        planned_start_at: ~U[2026-12-01 00:00:00Z],
        planned_end_at: ~U[2026-12-15 00:00:00Z]
      }
    )

    vars = %{
      community: ctx.community.slug,
      windowStart: "2026-12-01T00:00:00Z",
      windowEnd: "2026-12-15T00:00:00Z",
      unscheduled: false,
      pagi: offset_page(1, 10)
    }

    {data, sample} = SqlCase.request(ctx.guest, "TicketTimelinePage", vars)

    assert %{"entries" => [%{"title" => "Overlapping"}], "hasNextPage" => false} =
             data["ticketTimeline"]

    SqlCase.publish("ticket.timeline/window", sample, %{
      identity: "guest",
      population: 3,
      windowDays: 14,
      scheduled: true
    })
  end

  defp assert_public_board(board) do
    assert %{
             "todo" => %{
               "entries" => [_],
               "pageInfo" => %{"totalCount" => 2, "hasNextPage" => true}
             },
             "wip" => %{
               "entries" => [%{"title" => "Public WIP"}],
               "pageInfo" => %{"totalCount" => 1}
             },
             "done" => %{"entries" => [], "pageInfo" => %{"totalCount" => 0}}
           } = board
  end

  defp ticket(ctx, title, opts \\ []) do
    %{community: community, actor: actor, post: post} = ctx

    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: title, digest: "Scenario source"},
        actor,
        Ecto.UUID.generate()
      )

    {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, actor)

    if Keyword.get(opts, :publish, true) do
      {:ok, _} =
        CMS.Tickets.publish(
          community,
          draft.id,
          "Scenario fixture",
          draft.working_copy_revision,
          draft.lifecycle_version,
          draft.workflow_version,
          actor,
          Ecto.UUID.generate(),
          draft.publication_preview
        )
    end

    {:ok, current} = CMS.Tickets.internal_ticket(community, draft.id, actor)

    if dates = opts[:dates] do
      {:ok, _} =
        CMS.Tickets.update_ticket(
          community,
          draft.id,
          dates,
          current.workflow_version,
          actor,
          Ecto.UUID.generate()
        )
    end

    if status = opts[:status] do
      {:ok, _} =
        CMS.Tickets.create_worker(
          community,
          draft.id,
          %{title: "Supporting work"},
          current.workflow_version,
          actor,
          Ecto.UUID.generate()
        )

      {:ok, current} = CMS.Tickets.internal_ticket(community, draft.id, actor)

      {:ok, _} =
        CMS.Tickets.transition(
          community,
          draft.id,
          status,
          current.workflow_version,
          actor,
          Ecto.UUID.generate()
        )
    end

    {:ok, current} = CMS.Tickets.internal_ticket(community, draft.id, actor)
    current
  end

  defp offset_page(page, size), do: %{offset: %{page: page, size: size, configRevision: 0}}
end
