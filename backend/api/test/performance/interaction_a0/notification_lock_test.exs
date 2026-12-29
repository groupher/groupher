Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)

defmodule InteractionA0.NotificationLockTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias GroupherServer.{Messaging, Repo}
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 30_000

  setup_all do
    assert String.contains?(File.cwd!(), "/interaction-a0-g0-cost/groupher/backend/api")
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  test "two real notification commands expose recipient FK lock upgrade deadlock" do
    {:ok, recipient} = user()
    {:ok, first_actor} = user()
    {:ok, second_actor} = user()
    {:ok, community} = mock_community(recipient)
    {_, first, _, _} = mock_article(:post, community, recipient)
    {_, second, _, _} = mock_article(:post, community, recipient)
    parent = self()
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]

    :ok =
      :telemetry.attach(
        ref,
        event,
        fn _, _, meta, _ ->
          if Process.get(ref) && meta[:source] == "notices" &&
               String.starts_with?(to_string(meta[:query]), "INSERT") do
            send(parent, {:notice_inserted, self(), Process.get({ref, :backend})})

            receive do
              {:continue_notice, ^ref} -> :ok
            after
              5000 -> raise "notification barrier expired"
            end
          end
        end,
        nil
      )

    supervisor = start_supervised!(Task.Supervisor)

    jobs =
      for {article, actor} <- [{first, first_actor}, {second, second_actor}] do
        attrs = %{
          user_id: recipient.id,
          article_id: article.id,
          thread: :post,
          title: article.title,
          type: :upvote,
          delivery_key: Ecto.UUID.generate()
        }

        task =
          Task.Supervisor.async_nolink(supervisor, fn ->
            Repo.checkout(fn ->
              backend =
                Repo.one!(
                  from(a in "pg_stat_activity",
                    where: a.pid == fragment("pg_backend_pid()"),
                    select: a.pid
                  )
                )

              Process.put({ref, :backend}, backend)
              Process.put(ref, true)

              try do
                normalize(Messaging.send_notice(attrs, actor))
              rescue
                error in Postgrex.Error -> normalize({:error, error})
              after
                Process.delete(ref)
                Process.delete({ref, :backend})
              end
            end)
          end)

        %{task: task, attrs: attrs, actor: actor}
      end

    try do
      assert_receive {:notice_inserted, first_pid, first_backend}, 5000
      assert_receive {:notice_inserted, second_pid, second_backend}, 5000
      send(first_pid, {:continue_notice, ref})

      first_wait =
        await_wait([first_backend, second_backend], fn rows ->
          Enum.any?(rows, &(&1.pid == first_backend and second_backend in &1.blocked_by))
        end)

      send(second_pid, {:continue_notice, ref})

      cycle =
        await_wait([first_backend, second_backend], fn rows ->
          Enum.all?([first_backend, second_backend], fn pid ->
            Enum.any?(
              rows,
              &(&1.pid == pid and
                  Enum.any?(&1.blocked_by, fn other ->
                    other in [first_backend, second_backend] and other != pid
                  end))
            )
          end)
        end)

      results = Enum.map(jobs, fn job -> %{job: job, result: Task.await(job.task, 5000)} end)
      assert Enum.count(results, &(&1.result.kind == "ok")) == 1
      assert Enum.count(results, &(&1.result.kind == "deadlock_detected")) == 1
      :telemetry.detach(ref)
      [victim] = Enum.filter(results, &(&1.result.kind == "deadlock_detected"))
      assert {:ok, _} = Messaging.send_notice(victim.job.attrs, victim.job.actor)

      ids = [first.id, second.id]

      assert Repo.aggregate(
               from(n in Messaging.Model.Notice,
                 where: n.article_id in ^ids and n.user_id == ^recipient.id
               ),
               :count
             ) == 2

      File.write!(
        System.fetch_env!("A0_NOTIFICATION_LOCK_REPORT"),
        Jason.encode!(%{
          scope:
            "existing G0-sql Messaging.send_notice, two real posts and three users; observed defect, no production fix",
          first_wait: first_wait,
          actual_cycle: cycle,
          results: Enum.map(results, & &1.result),
          retry_after_peer_commit: "ok",
          final_notices: 2
        }) <> "\n"
      )
    after
      :telemetry.detach(ref)
      for job <- jobs, do: Task.shutdown(job.task, :brutal_kill)
    end
  end

  defp await_wait(pids, predicate, deadline \\ System.monotonic_time(:millisecond) + 700) do
    rows =
      Repo.all(
        from(a in "pg_stat_activity",
          where: a.pid in ^pids,
          select: %{
            pid: a.pid,
            wait_event: a.wait_event,
            blocked_by: fragment("pg_blocking_pids(?)", a.pid),
            query: fragment("left(?, 240)", a.query)
          }
        )
      )

    if predicate.(rows) do
      rows
    else
      assert System.monotonic_time(:millisecond) < deadline,
             "expected lock graph was not observed"

      Process.sleep(5)
      await_wait(pids, predicate, deadline)
    end
  end

  defp normalize({:ok, _}), do: %{kind: "ok"}

  defp normalize({:error, %Postgrex.Error{postgres: postgres}}),
    do: %{kind: to_string(postgres.code), pg_code: postgres.pg_code}

  defp normalize(other), do: %{kind: "unexpected", reason: inspect(other, limit: 5)}

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "n" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
