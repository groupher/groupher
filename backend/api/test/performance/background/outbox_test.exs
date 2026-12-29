Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.OutboxTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Jobs, Performance}
  alias CMS.Outbox
  alias Jobs.CMSOutboxArticle
  alias Outbox.{DedupeKey, Dispatcher, Event, ScheduleCheck}
  alias Performance.{SqlCapture, SqlCase}

  @moduletag :performance

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    env = Application.fetch_env!(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)
    on_exit(fn -> Application.put_env(:groupher_server, :env, env) end)
    :ok
  end

  @tag :nightly_performance
  @tag scenario_case: "background.outbox/dispatch-backlog"
  test "measures bounded handoff and verifies that a fixed backlog catches up exactly once" do
    ids = seed(120)
    assert pending_count(ids) == 120
    refute Repo.exists?(jobs(ids))

    for {batch, offered, remaining} <- [{1, 120, 20}, {2, 20, 0}] do
      {{:ok, _}, sample} = capture("OutboxDispatcher", &Dispatcher.dispatch/0)
      assert pending_count(ids) == remaining
      assert Repo.aggregate(jobs(ids), :count) == 120 - remaining

      SqlCase.publish("background.outbox/dispatch-backlog", sample, %{
        backlog: offered,
        batch: batch,
        handedOff: offered - remaining
      })
    end

    {{:ok, _}, sample} = capture("OutboxDispatcher", &Dispatcher.dispatch/0)
    by_event = Repo.all(from(job in jobs(ids), select: job.args["event_id"]))
    assert Enum.sort(by_event) == Enum.sort(ids)

    SqlCase.publish("background.outbox/dispatch-backlog", sample, %{
      backlog: 0,
      batch: 3,
      handedOff: 0
    })
  end

  @tag :nightly_performance
  @tag scenario_case: "background.oban/schedule-repair"
  test "measures schedule recovery and verifies replacement jobs only for stale fixture events" do
    ids = seed(5)
    assert {:ok, _} = Dispatcher.dispatch()
    assert pending_count(ids) == 0
    assert Repo.aggregate(jobs(ids), :count) == 5

    {{:ok, idle}, sample} = capture("OutboxScheduleCheck", &ScheduleCheck.reconcile/0)
    assert Repo.aggregate(jobs(ids), :count) == 5

    SqlCase.publish(
      "background.oban/schedule-repair",
      sample,
      %{fixtureMissing: 0, phase: "scheduled"},
      %{"scheduler-scanned" => idle.scanned}
    )

    [intact | missing] = ids
    {4, _} = Repo.delete_all(jobs(missing))
    {{:ok, _}, sample} = capture("OutboxScheduleCheck", &ScheduleCheck.reconcile/0)
    assert Repo.aggregate(jobs([intact]), :count) == 1

    by_event = Repo.all(from(job in jobs(missing), select: job.args["event_id"]))
    assert Enum.sort(by_event) == Enum.sort(missing)

    SqlCase.publish("background.oban/schedule-repair", sample, %{
      fixtureMissing: 4,
      phase: "repair"
    })
  end

  defp capture(operation, run), do: SqlCapture.capture(Ecto.UUID.generate(), operation, run)

  defp seed(size) do
    {:ok, ids} =
      Repo.transact_result(fn ->
        ids =
          for n <- 1..size do
            ref = Ecto.UUID.generate()
            event = "article.projections"

            {:ok, %Event{id: id}} =
              Outbox.send(%{
                event: event,
                worker: CMSOutboxArticle,
                defer_wakeup: true,
                operation_ref: ref,
                dedupe_key: DedupeKey.encode([ref, event]),
                resource_type: "article",
                resource_id: Ecto.UUID.generate(),
                data: %{
                  first_publish?: false,
                  community_id: 2,
                  inner_id: n,
                  published_by_id: 3,
                  snapshot_id: Ecto.UUID.generate()
                }
              })

            id
          end

        available_at = DateTime.add(DateTime.utc_now(:second), -86_401, :second)

        Repo.update_all(from(event in Event, where: event.id in ^ids),
          set: [available_at: available_at]
        )

        {:ok, ids}
      end)

    ids
  end

  defp pending_count(ids) do
    Repo.aggregate(from(event in Event, where: event.id in ^ids and event.wakeup_pending), :count)
  end

  defp jobs(ids), do: from(job in Oban.Job, where: job.args["event_id"] in ^ids)
end
