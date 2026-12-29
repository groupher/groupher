defmodule GroupherServer.Test.Monitor.ApiFreshnessReviewTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Auth, Jobs, Monitor, Passport}
  alias Monitor.Findings.{Runs, Window, Model.DetectorState, Model.Finding}
  alias Monitor.API.Model.Request
  alias Jobs.ApiFindings

  setup do
    saved = Application.fetch_env(:groupher_server, :monitor_environment)
    collector = :sys.get_state(Monitor.Collection)

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "freshness-" <> Ecto.UUID.generate()
    )

    on_exit(fn ->
      :sys.replace_state(Monitor.Collection, fn _ -> collector end)

      case saved do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end)

    {:ok, user} = db_insert(:user)

    %Passport.Model.GlobalPassport{}
    |> Passport.Model.GlobalPassport.changeset(%{
      user_id: user.id,
      is_root: true,
      permissions: %{}
    })
    |> Repo.insert!()

    {:ok, facts} = Passport.global_scope(user)
    {:ok, access: {%Auth.Actor{user: user}, facts}}
  end

  test "真实API Job连续三个Cron周期均保持新鲜，漏调度超预算和迟重试仍过期", %{access: access} do
    now = DateTime.utc_now(:second)
    anchor = DateTime.from_unix!(div(DateTime.to_unix(now), 300) * 300 - 2400)
    :sys.replace_state(Monitor.Collection, &%{&1 | started_at: DateTime.add(anchor, -1800)})
    Monitor.Collection.event(:api, :success)
    Monitor.Collection.event(:access, :success, %{mode: :api})
    {:ok, _} = Monitor.Collection.snapshot(:api, :global)

    for cycle <- 0..2 do
      tick = DateTime.add(anchor, cycle * 300)

      for _ <- 1..30 do
        at = DateTime.add(tick, -400)

        Repo.insert!(%Request{
          environment: Window.environment(),
          request_id: Ecto.UUID.generate(),
          occurred_at: at,
          completed_at: at,
          duration_ms: 2000,
          status: 200,
          execution_status: "succeeded",
          execution_error_count: 0,
          operation_type: "query.analysis_trends_overview",
          root_field_count: 1,
          access_complete: true
        })
      end

      assert {:ok, _} = ApiFindings.perform_at(tick)

      state =
        Repo.get_by!(DetectorState,
          environment: Window.environment(),
          scope_key: "global",
          detector: "api_slow_request"
        )

      assert state.completed_until == DateTime.add(tick, -300)
      assert state.evaluation_status == "valid"
      # 从本次Cron到下一Cron前最后一秒，包括旧420秒阈值后的区间。
      for offset <- [0, 121, 299, 420] do
        assert {:ok, runs} = Runs.read_at(:global, "api", access, DateTime.add(tick, offset))
        assert Enum.find(runs, &(&1.detector == "api_slow_request")).evaluation_status == "valid"
      end
    end

    finding =
      Repo.get_by!(Finding,
        environment: Window.environment(),
        scope_key: "global",
        detector: "api_slow_request"
      )

    assert finding.active

    assert {:ok, %{entries: entries}} =
             Monitor.Findings.evidence(:global, finding.finding_id, %{})

    assert length(entries) > 0

    state =
      Repo.get_by!(DetectorState,
        environment: Window.environment(),
        scope_key: "global",
        detector: "api_slow_request"
      )

    expired_at = DateTime.add(state.completed_until, 721)
    assert {:ok, runs} = Runs.read_at(:global, "api", access, expired_at)
    assert Enum.find(runs, &(&1.detector == "api_slow_request")).evaluation_status == "stale"

    # 同一旧窗口重试成功也不能按succeeded_at给旧结果续期。
    assert {:ok, _} =
             Monitor.finding_scan(:global, :api_slow_request, %{
               from: state.completed_from,
               until: state.completed_until,
               ingested_before: now
             })

    assert {:ok, runs} = Runs.read_at(:global, "api", access, expired_at)
    assert Enum.find(runs, &(&1.detector == "api_slow_request")).evaluation_status == "stale"
  end

  test "新鲜度截止跟随实际Cron配置，不能硬编码720秒" do
    original = Application.fetch_env!(:groupher_server, Oban)
    on_exit(fn -> Application.put_env(:groupher_server, Oban, original) end)

    plugins =
      Keyword.update!(original, :plugins, fn plugins ->
        Enum.map(plugins, fn
          {Oban.Plugins.Cron, options} ->
            {Oban.Plugins.Cron,
             Keyword.update!(options, :crontab, fn entries ->
               Enum.map(entries, fn
                 {_, ApiFindings} -> {"*/10 * * * *", ApiFindings}
                 entry -> entry
               end)
             end)}

          plugin ->
            plugin
        end)
      end)

    Application.put_env(:groupher_server, Oban, plugins)

    assert Monitor.Findings.ApiRules.fresh_until(~U[2026-12-19 10:05:00Z]) ==
             ~U[2026-12-19 10:22:00Z]
  end
end
