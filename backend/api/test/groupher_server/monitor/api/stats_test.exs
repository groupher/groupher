defmodule GroupherServer.Test.Monitor.API.StatsTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Auth, CMS, Monitor, Passport}
  alias Auth.Actor
  alias Monitor.API.Model.Request

  setup do
    saved = Application.fetch_env(:groupher_server, :monitor_environment)
    Application.put_env(:groupher_server, :monitor_environment, "stats-" <> Ecto.UUID.generate())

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
    {:ok, platform} = db_insert(:user)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: platform.id,
      permissions: %{"api.monitor.platform.read" => true}
    })

    {:ok, global} = Passport.global_scope(platform)
    now = DateTime.utc_now(:second)

    %{
      actor: %Actor{user: owner},
      facts: facts,
      range: {:community, community.id},
      community: community,
      other: other,
      now: now,
      platform: %Actor{user: platform},
      global: global,
      opts: %{record_type: :requests, after: now, before: DateTime.add(now, 60)}
    }
  end

  test "90 成功与 10 失败真实采集事实返回 10/100，不是 0/90", ctx do
    for n <- 1..100,
        do: record(ctx, %{execution_status: if(n <= 10, do: "failed", else: "succeeded")})

    assert {:ok, stats} = read(ctx)
    assert stats.total == 100
    assert stats.execution_samples == 100

    assert %{numerator: 10, denominator: 100, ratio_ppm: 100_000, state: :available} =
             stats.execution_failure_rate

    assert stats.server_error_rate.ratio_ppm == 0
    assert stats.p95_duration_ms == 342.0
    assert stats.coverage.supported

    assert {:ok, %{total: 100}} =
             Monitor.page_api_observations(ctx.range, ctx.actor, ctx.facts, ctx.opts)
  end

  test "完成写入失败保留预留，比例未知而不是零失败", ctx do
    for _ <- 1..90, do: record(ctx)

    attrs = %{
      request_id: Ecto.UUID.generate(),
      credential_id: 9001,
      community_ids: [ctx.community.id],
      occurred_at: ctx.now
    }

    assert {:ok, :pass} = Monitor.reserve_api_request(attrs)

    assert {:ok, :bound} =
             Monitor.api_request_target(Map.put(attrs, :community_id, ctx.community.id))

    Application.put_env(
      :groupher_server,
      :api_request_repo,
      GroupherServer.Test.FailingApiCompletionRepo
    )

    try do
      assert {:error, :api_request_not_recorded} =
               Monitor.complete_api_request(
                 Map.merge(attrs, %{community_id: ctx.community.id, status: 500, duration_ms: 1})
               )
    after
      Application.delete_env(:groupher_server, :api_request_repo)
    end

    assert {:ok, stats} = read(ctx)
    assert stats.total == 90
    assert stats.execution_failure_rate.ratio_ppm == nil
    assert stats.server_error_rate.ratio_ppm == nil
    refute stats.coverage.supported
    assert :incomplete_requests in stats.execution_failure_rate.reasons
  end

  test "未知执行不当成功，历史缺失耗时不伪造 P95 或慢请求率", ctx do
    record(ctx)
    record(ctx, %{execution_status: "unknown"})
    assert {:ok, stats} = read(ctx)
    assert stats.execution_failure_rate.ratio_ppm == nil
    assert :unknown_execution_result in stats.execution_failure_rate.reasons
    assert stats.server_error_rate.ratio_ppm == 0

    Repo.insert!(%Request{
      request_id: Ecto.UUID.generate(),
      environment: Monitor.Findings.Window.environment(),
      community_id: ctx.community.id,
      occurred_at: ctx.now,
      status: 200
    })

    assert {:ok, stats} = read(ctx)
    assert stats.p95_duration_ms == nil
    assert stats.slow_request_rate.ratio_ppm == nil
    assert :missing_duration in stats.slow_request_rate.reasons
  end

  test "900 次凭据拒绝独立统计，字段拒绝率仍为 5%；平台数据不分摊给社区", ctx do
    for n <- 1..100 do
      decision(
        ctx,
        ctx.community.id,
        "field_authorization",
        if(n <= 5, do: "deny", else: "allow")
      )
    end

    for _ <- 1..900, do: decision(ctx, nil, "credential_authentication", "deny")
    assert {:ok, stats} = read(ctx, %{record_type: :decisions})
    assert stats.total == 100
    assert stats.authorization_rate.ratio_ppm == 50_000
    assert [%{stage: "field_authorization", total: 100}] = stats.stages

    assert {:ok, platform} =
             Monitor.api_stats(:global, ctx.platform, ctx.global, %{
               ctx.opts
               | record_type: :decisions
             })

    assert platform.total == 1000
    assert platform.authorization_rate.ratio_ppm == 50_000
    stage = Enum.find(platform.stages, &(&1.stage == "credential_authentication"))
    assert stage.denied == 900
    assert stage.rejection_rate.ratio_ppm == nil
    assert :denied_only_stage in stage.rejection_rate.reasons
  end

  test "其他社区已归属故障不污染本社区，未知目标只使资格不可用、不返回平台数量", ctx do
    record(ctx)

    Monitor.Collection.event(:api, :failure, %{
      community_id: ctx.other.id,
      reason: :api_request_not_recorded
    })

    assert {:ok, %{server_error_rate: %{ratio_ppm: 0}}} = read(ctx)
    Monitor.Collection.event(:api, :failure, %{reason: :target_collection_failed})
    assert {:ok, stats} = read(ctx)
    assert stats.server_error_rate.ratio_ppm == nil
    assert :attribution_unavailable in stats.coverage.reasons
    refute Map.has_key?(stats, :unattributed)
    refute Map.has_key?(stats.coverage, :failed)
  end

  test "未来桶留空，当前部分桶标明实际覆盖，不生成虚假的未来零流量", ctx do
    record(ctx)
    middle = DateTime.add(ctx.now, 30)

    buckets = [
      %{window_start: ctx.now, window_end: middle},
      %{window_start: middle, window_end: ctx.opts.before}
    ]

    assert {:ok, %{buckets: [first, future]}} = read(ctx, %{buckets: buckets})
    assert first.observed_total == 1
    assert first.metrics.coverage.state == :partial
    assert future.observed_total == 0
    assert future.total == nil
    assert :window_not_observed in future.metrics.coverage.reasons
  end

  test "身份筛选的完整请求与决定不被选集之外的在途或不完整行阻塞", ctx do
    {:ok, %{credential: credential}} =
      Auth.create_credential(
        ctx.actor.user,
        %{
          mode: :api,
          name: "filtered-stats",
          expires_at: DateTime.add(ctx.now, 3600),
          grants: [%{community: ctx.community.slug, permissions: %{"analysis.web.read" => true}}]
        },
        ["analysis.web.read"]
      )

    request_id = Ecto.UUID.generate()

    attrs = %{
      request_id: request_id,
      credential_id: credential.id,
      community_ids: [ctx.community.id],
      occurred_at: ctx.now
    }

    assert {:ok, :pass} = Monitor.reserve_api_request(attrs)

    assert {:ok, :pass} =
             Monitor.complete_api_request(
               Map.merge(attrs, %{
                 community_id: ctx.community.id,
                 status: 200,
                 duration_ms: 342,
                 execution_status: "succeeded",
                 root_field_count: 1,
                 access_complete: true
               })
             )

    assert {:ok, _} =
             Monitor.record_credential_access(%{
               request_id: request_id,
               community_id: ctx.community.id,
               credential_id: credential.id,
               mode: :api,
               type: :manual,
               transport: :http,
               stage: "field_authorization",
               result: "allow",
               action: "analysis.web.read",
               reason: "controlled"
             })

    Repo.insert!(%Request{
      request_id: Ecto.UUID.generate(),
      environment: Monitor.Findings.Window.environment(),
      community_id: ctx.community.id,
      occurred_at: ctx.now,
      credential_id: 9001
    })

    record(ctx, %{access_complete: false})

    observer = make_ref()
    owner = self()

    :ok =
      :telemetry.attach(
        observer,
        Repo.config()[:telemetry_prefix] ++ [:query],
        fn _, measurements, metadata, _ ->
          if self() == owner, do: send(owner, {observer, measurements.query_time, metadata.query})
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(observer) end)

    for identity <- [
          %{request_id: request_id},
          %{credential_id: credential.id},
          %{login: ctx.actor.user.login}
        ] do
      for type <- [:requests, :decisions] do
        {elapsed, result} = :timer.tc(fn -> read(ctx, Map.put(identity, :record_type, type)) end)
        assert {:ok, stats} = result
        samples = query_samples(observer, [])

        IO.puts(
          "API_FILTER_STATS identity=#{inspect(Map.keys(identity))} type=#{type} queries=#{length(samples)} total_us=#{elapsed} db_us=#{System.convert_time_unit(Enum.sum(Enum.map(samples, &elem(&1, 0))), :native, :microsecond)}"
        )

        for {_, sql} <- samples,
            String.starts_with?(sql, "SELECT count(*) FILTER") and
              String.contains?(sql, "completed_at") do
          IO.puts("API_FILTER_GAP_SQL " <> sql)
        end

        assert stats.total == 1

        if type == :requests do
          assert stats.server_error_rate.state == :available
          assert stats.execution_failure_rate.ratio_ppm == 0
          assert stats.p95_duration_ms == 342.0
        else
          assert stats.authorization_rate.state == :available
          assert stats.authorization_rate.ratio_ppm == 0
        end
      end
    end

    assert {:ok, global} =
             Monitor.api_stats(
               :global,
               ctx.platform,
               ctx.global,
               Map.put(ctx.opts, :request_id, request_id)
             )

    assert global.server_error_rate.state == :available

    assert {:ok, bucketed} =
             read(ctx, %{
               request_id: request_id,
               buckets: [
                 %{window_start: ctx.now, window_end: DateTime.add(ctx.now, 30)},
                 %{window_start: DateTime.add(ctx.now, 30), window_end: ctx.opts.before}
               ]
             })

    assert [bucket, _] = bucketed.buckets
    refute :incomplete_requests in bucket.metrics.server_error_rate.reasons

    assert {:ok, unfiltered} = read(ctx)
    assert :incomplete_requests in unfiltered.execution_failure_rate.reasons
  end

  defp query_samples(ref, samples) do
    receive do
      {^ref, elapsed, sql} -> query_samples(ref, [{elapsed, sql} | samples])
    after
      0 -> Enum.reverse(samples)
    end
  end

  defp read(ctx, extra \\ %{}) do
    Monitor.api_stats(ctx.range, ctx.actor, ctx.facts, Map.merge(ctx.opts, extra))
  end

  defp record(ctx, extra \\ %{}) do
    assert {:ok, :pass} =
             Monitor.record_api_request(
               Map.merge(
                 %{
                   request_id: Ecto.UUID.generate(),
                   community_id: ctx.community.id,
                   occurred_at: ctx.now,
                   status: 200,
                   duration_ms: 342,
                   execution_status: "succeeded",
                   operation_type: "query.analysis_trends_overview",
                   root_field_count: 1,
                   access_complete: true
                 },
                 extra
               )
             )
  end

  defp decision(_ctx, community, stage, result) do
    attrs = %{
      request_id: Ecto.UUID.generate(),
      community_id: community,
      mode: :api,
      transport: :http,
      stage: stage,
      result: result,
      reason: "controlled",
      action: "analysis.web.read"
    }

    attrs = if community, do: Map.merge(attrs, %{credential_id: 9001, type: :manual}), else: attrs
    assert {:ok, _} = Monitor.record_credential_access(attrs)
  end
end
