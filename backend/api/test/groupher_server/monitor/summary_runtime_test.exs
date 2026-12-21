defmodule GroupherServer.Test.Monitor.SummaryRuntimeTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Auth, CMS, Monitor}
  alias Auth.Actor
  alias Monitor.Mcp.Model.Call
  alias Monitor.Logs.Model.Event

  setup do
    saved = Application.fetch_env(:groupher_server, :monitor_environment)

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "summary-runtime-" <> Ecto.UUID.generate()
    )

    on_exit(fn ->
      case saved do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)
    {:ok, facts} = CMS.community_passport_scope(owner, community)
    now = DateTime.utc_now(:second)
    %{community: community, other: other, actor: %Actor{user: owner}, facts: facts, now: now}
  end

  test "MCP 五枚举与连续 P95 复用 Overview，今日未来结束时间只核验当前部分且只读一次健康", ctx do
    for {result, duration} <-
          Enum.zip(~w(success rejected failed unavailable unknown), [10, 20, 30, 40, 50]) do
      call(ctx.community.id, ctx.now, result, duration)
    end

    call(ctx.other.id, ctx.now, "success", 999)
    future = DateTime.add(ctx.now, 3600)
    # A future row inserted now must not appear before its occurred-at visibility frontier.
    call(ctx.community.id, DateTime.add(ctx.now, 120), "success", 1000, DateTime.add(ctx.now, -1))
    owner = self()

    opts = %{
      from: DateTime.add(ctx.now, -60),
      until: future,
      health: fn "mcp", _ ->
        send(owner, :health_read)
        {:ok, healthy(ctx.now)}
      end
    }

    assert {:ok, %{runtime: runtime}} =
             Monitor.Summary.read(
               {:community, ctx.community.id},
               "mcp",
               ctx.actor,
               ctx.facts,
               opts
             )

    assert_received :health_read
    refute_received :health_read

    assert %{
             total: 5,
             succeeded: 1,
             rejected: 1,
             failed: 1,
             unavailable: 1,
             unknown: 1,
             success_samples: 3,
             success_ratio_ppm: 333_333
           } = runtime

    assert_in_delta runtime.p95_duration_ms, 48.0, 0.0001
    assert runtime.window_end == future
    refute DateTime.after?(runtime.visible_until, DateTime.utc_now(:second))
    assert runtime.coverage.supported
    assert runtime.coverage.state == :partial
  end

  test "MCP 覆盖缺口及无已知样本保留真实数量并返回nil成功率和原因", ctx do
    call(ctx.community.id, ctx.now, "success", 10)

    invalid =
      healthy(ctx.now)
      |> Map.put(:verified, false)
      |> Map.put(:topology_reason, :producer_topology_unverified)

    opts = %{
      from: DateTime.add(ctx.now, -60),
      until: DateTime.add(ctx.now, 3600),
      health: fn _, _ -> {:ok, invalid} end
    }

    assert {:ok, %{runtime: runtime}} =
             Monitor.Summary.read(
               {:community, ctx.community.id},
               "mcp",
               ctx.actor,
               ctx.facts,
               opts
             )

    assert runtime.total == 1
    assert runtime.success_samples == 1
    assert runtime.success_ratio_ppm == nil
    assert runtime.p95_duration_ms == nil
    assert :producer_topology_unverified in runtime.coverage.reasons

    empty = %{
      opts
      | from: DateTime.add(ctx.now, 120),
        until: DateTime.add(ctx.now, 3600),
        health: fn _, _ -> {:ok, healthy(ctx.now)} end
    }

    assert {:ok, %{runtime: runtime}} =
             Monitor.Summary.read(
               {:community, ctx.community.id},
               "mcp",
               ctx.actor,
               ctx.facts,
               empty
             )

    assert runtime.total == 0
    assert runtime.success_samples == 0
    assert runtime.success_ratio_ppm == nil
    assert runtime.p95_duration_ms == nil
    assert :window_not_observed in runtime.coverage.reasons
  end

  test "Logs 一个聚合返回三个级别并维持社区隔离及当前可见截止", ctx do
    for level <- ~w(info warning error), do: log(ctx.community.id, ctx.now, level)
    log(ctx.other.id, ctx.now, "error")
    log(ctx.community.id, DateTime.add(ctx.now, 120), "error", DateTime.add(ctx.now, -1))

    opts = %{
      from: DateTime.add(ctx.now, -60),
      until: DateTime.add(ctx.now, 3600),
      health: fn _, _ -> {:ok, healthy(ctx.now)} end
    }

    assert {:ok, %{runtime: runtime}} =
             Monitor.Summary.read(
               {:community, ctx.community.id},
               "logs",
               ctx.actor,
               ctx.facts,
               opts
             )

    assert %{total: 3, info: 1, warning: 1, error: 1} = runtime
    assert runtime.coverage.supported
    assert runtime.coverage.state == :partial
  end

  defp healthy(now) do
    started = DateTime.add(now, -120)

    %{
      verified: true,
      topology_reason: nil,
      report_scope: :node,
      attribution_failure_at: nil,
      local: %{
        state: :observed,
        observed_since: started,
        last_failure_at: nil,
        last_success_at: now
      },
      producer: %{
        verified: true,
        reason: nil,
        state: "healthy",
        coverage_from: started,
        covered_until: DateTime.add(now, 30)
      }
    }
  end

  defp call(community, now, result, duration, inserted_at \\ nil) do
    Repo.insert!(%Call{
      call_id: Ecto.UUID.generate(),
      environment: Monitor.Findings.Window.environment(),
      community_id: community,
      tool: "community_analysis_pages",
      result: result,
      duration_ms: duration,
      transport: "http",
      occurred_at: usec(DateTime.add(now, -10)),
      inserted_at: usec(inserted_at || DateTime.add(now, -1))
    })
  end

  defp log(community, now, level, inserted_at \\ nil) do
    Repo.insert!(%Event{
      environment: Monitor.Findings.Window.environment(),
      community_id: community,
      component: "command",
      event: "command.completed",
      level: level,
      outcome: "committed",
      occurred_at: DateTime.add(now, -10),
      inserted_at: inserted_at || DateTime.add(now, -1),
      updated_at: DateTime.add(now, -1)
    })
  end

  defp usec(datetime) do
    DateTime.from_unix!(DateTime.to_unix(datetime, :microsecond), :microsecond)
  end
end
