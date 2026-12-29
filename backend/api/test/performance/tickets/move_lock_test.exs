Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.TicketMoveLockTest do
  @moduledoc false
  use ExUnit.Case, async: false

  import Ecto.Query

  import GroupherServer.Support.Factory,
    only: [db_insert: 2, mock_body_bag: 1, mock_community: 1, mock_rich_text: 1]

  import GroupherServer.Test.ConnSimulator, only: [simu_conn: 3]

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, CMS, Performance, Repo}
  alias CMS.Model.{Article, ArticleBinding, Author, Community, TicketState}
  alias Performance.{SqlCapture, SqlCase}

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

  @tag :nightly_performance
  @tag scenario_case: "ticket.move/contended-community"
  test "a real move waits at the Community Gate before applying its rank" do
    # Only the Community row is committed. The draft and measured command run
    # inside a separate transaction that is rolled back after verification.
    supervisor = start_supervised!(Task.Supervisor)

    Sandbox.unboxed_run(Repo, fn ->
      actor = scenario_actor()
      {:ok, community} = mock_community(actor)

      try do
        conn = manager(community, actor)
        {sample, wait_us} = move_under_lock(supervisor, conn, community, actor)

        SqlCase.publish(
          "ticket.move/contended-community",
          sample,
          %{identity: "ticket-manager", move: "same-column", contention: "community-gate-row"},
          %{"lock-wait-observed-us" => wait_us}
        )
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
        refute Repo.get(Community, community.id)
      end
    end)
  end

  defp scenario_actor do
    login = "perf_ticket_move_lock"

    case Repo.get_by(Accounts.Model.User, login: login) do
      nil ->
        {:ok, actor} = db_insert(:user, login: login)
        actor

      actor ->
        actor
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

  defp move_under_lock(supervisor, conn, community, actor) do
    parent = self()

    task =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            state = draft_ticket(community, actor)
            db_pid = backend_pid()
            send(parent, {:move_connection, self(), db_pid})

            assert_receive :move, 2_000
            sample = verify_move(conn, community, state)
            Repo.rollback({:sample, sample})
          end)
        end)
      end)

    try do
      task_pid = task.pid
      assert_receive {:move_connection, ^task_pid, db_pid}, 5_000

      assert {:ok, wait_us} =
               with_community_lock(community.id, fn ->
                 send(task.pid, :move)
                 observed_wait(db_pid, System.monotonic_time(:millisecond) + 2_000)
               end)

      assert {:error, {:sample, sample}} = Task.await(task, 5_000)
      {sample, wait_us}
    after
      Task.shutdown(task, :brutal_kill)
    end
  end

  defp with_community_lock(community_id, observe) do
    # The lock probe has its own window so its catalog queries stay out of MoveTicket.
    SqlCapture.with_window(Ecto.UUID.generate(), "ObserveCommunityLock", fn _window ->
      Repo.transaction(fn ->
        # NO KEY UPDATE remains compatible with the fixture's FK key-share lock.
        Repo.one!(
          from(c in Community,
            where: c.id == ^community_id,
            select: c.id,
            lock: "FOR NO KEY UPDATE NOWAIT"
          )
        )

        observe.()
      end)
    end)
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end

  defp draft_ticket(community, actor) do
    author = Repo.get_by(Author, user_id: actor.id) || Repo.insert!(%Author{user_id: actor.id})
    attrs = %{title: "Contended move", body_bag: mock_body_bag(mock_rich_text("Draft fixture"))}

    {:ok, %{article: %Article{id: id}}} =
      CMS.Tickets.Content.create_workspace(community, attrs, author, Ecto.UUID.generate())

    binding = Repo.get_by!(ArticleBinding, article_id: id, community_id: community.id)

    %TicketState{}
    |> TicketState.changeset(%{
      article_id: id,
      article_binding_id: binding.id,
      type: :user,
      status: :todo,
      priority: 1,
      rank: 0,
      workflow_version: 1
    })
    |> Repo.insert!()
  end

  defp verify_move(conn, community, ticket) do
    variables = %{
      community: community.slug,
      id: ticket.article_id,
      status: nil,
      rank: 2,
      expectedWorkflowVersion: ticket.workflow_version,
      commandId: Ecto.UUID.generate()
    }

    {data, sample} = SqlCase.request(conn, "MoveTicket", variables, document: @move)
    next = ticket.workflow_version + 1
    assert %{"rank" => 2, "status" => "TODO", "workflowVersion" => ^next} = data["moveTicket"]

    assert %TicketState{rank: 2, status: :todo, workflow_version: ^next} =
             Repo.get!(TicketState, ticket.article_id)

    sample
  end

  defp observed_wait(waiter, deadline) do
    elapsed =
      Repo.one(
        from(l in "pg_locks",
          prefix: "pg_catalog",
          where: l.pid == ^waiter and not l.granted and not is_nil(l.waitstart),
          where: fragment("pg_backend_pid() = ANY(pg_blocking_pids(?))", l.pid),
          select:
            fragment("(EXTRACT(EPOCH FROM clock_timestamp() - ?) * 1000000)::bigint", l.waitstart),
          order_by: [asc: l.waitstart],
          limit: 1
        )
      )

    if is_integer(elapsed) and elapsed > 0 do
      elapsed
    else
      assert System.monotonic_time(:millisecond) < deadline,
             "MoveTicket did not wait on the Community Gate row"

      Process.sleep(10)
      observed_wait(waiter, deadline)
    end
  end
end
