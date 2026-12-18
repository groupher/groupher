defmodule GroupherServerWeb.ApiStatsQueryTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{CMS, Monitor}
  alias GroupherServerWeb.Schema

  @query """
  query CommunityApiStats($community:String!,$filter:ApiObservationFilter!,$buckets:[ApiTimeBucketInput!]) {
    communityApiStats(community:$community,filter:$filter,buckets:$buckets) {
      total recordType p95DurationMs executionSamples partialFailed
      serverErrorRate {numerator denominator ratioPpm state reasons}
      executionFailureRate {numerator denominator ratioPpm state reasons}
      authorizationRate {numerator denominator ratioPpm state reasons}
      coverage {supported state reportScope coveredFrom coveredUntil reasons}
      stages {stage total allowed denied rejectionRate {ratioPpm state reasons}}
      buckets {windowStart windowEnd total observedTotal metrics {total coverage {state reasons}}}
      windowStart windowEnd visibleUntil retainedAfter snapshotToken
    }
  }
  """

  setup do
    original = Application.fetch_env(:groupher_server, :monitor_environment)

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "stats-query-" <> Ecto.UUID.generate()
    )

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    Repo.insert!(
      CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
        user_id: reader.id,
        community_id: community.id,
        permissions: %{"api.monitor.read" => true}
      })
    )

    now = DateTime.utc_now(:second)
    %{owner: owner, reader: reader, community: community, now: now}
  end

  test "真实 Schema 返回 HTTP 与执行分离的指标、覆盖、分桶及授权隔离", ctx do
    assert {:ok, :pass} =
             Monitor.record_api_request(%{
               request_id: Ecto.UUID.generate(),
               community_id: ctx.community.id,
               occurred_at: ctx.now,
               status: 200,
               duration_ms: 342,
               execution_status: "partial_failed",
               root_field_count: 3,
               operation_type: "mixed",
               access_complete: true
             })

    stop = DateTime.add(ctx.now, 60)
    middle = DateTime.add(ctx.now, 30)

    variables = %{
      community: ctx.community.slug,
      filter: %{recordType: "REQUESTS", after: ctx.now, before: stop},
      buckets: [
        %{windowStart: ctx.now, windowEnd: middle},
        %{windowStart: middle, windowEnd: stop}
      ]
    }

    variables = json_variables(variables)

    assert {:ok, %{data: %{"communityApiStats" => stats}}} =
             Absinthe.run(@query, Schema, variables: variables, context: %{cur_user: ctx.reader})

    assert stats["total"] == 1
    assert stats["recordType"] == "REQUESTS"
    assert stats["p95DurationMs"] == 342.0
    assert stats["serverErrorRate"]["ratioPpm"] == 0

    assert stats["executionFailureRate"] == %{
             "numerator" => 1,
             "denominator" => 1,
             "ratioPpm" => 1_000_000,
             "state" => "AVAILABLE",
             "reasons" => []
           }

    assert List.last(stats["buckets"])["total"] == nil
    assert stats["coverage"]["state"] == "PARTIAL"
    assert stats["coverage"]["reportScope"] == "NODE"
    {:ok, outsider} = db_insert(:user)

    assert {:ok, %{errors: [_ | _], data: %{"communityApiStats" => nil}}} =
             Absinthe.run(@query, Schema, variables: variables, context: %{cur_user: outsider})

    with_login = put_in(variables, ["filter", "login"], ctx.owner.login)

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(@query, Schema, variables: with_login, context: %{cur_user: ctx.reader})
  end

  test "决定阶段独立返回允许拒绝与不可计算的渠道比例", ctx do
    for {stage, result} <- [
          {"field_authorization", "allow"},
          {"field_authorization", "deny"},
          {"operation_admission", "deny"}
        ] do
      assert {:ok, _} =
               Monitor.record_credential_access(%{
                 request_id: Ecto.UUID.generate(),
                 community_id: ctx.community.id,
                 mode: :api,
                 type: :manual,
                 credential_id: 9001,
                 transport: :http,
                 stage: stage,
                 result: result,
                 action: "analysis.web.read",
                 reason: "controlled"
               })
    end

    vars =
      json_variables(%{
        community: ctx.community.slug,
        filter: %{recordType: "DECISIONS", after: ctx.now, before: DateTime.add(ctx.now, 60)}
      })

    assert {:ok, %{data: %{"communityApiStats" => stats}}} =
             Absinthe.run(@query, Schema, variables: vars, context: %{cur_user: ctx.reader})

    assert stats["total"] == 3
    assert stats["authorizationRate"]["ratioPpm"] == 500_000
    stage = Enum.find(stats["stages"], &(&1["stage"] == "OPERATION_ADMISSION"))
    assert stage["rejectionRate"]["ratioPpm"] == nil
    assert stage["rejectionRate"]["reasons"] == ["DENIED_ONLY_STAGE"]
  end

  defp json_variables(value), do: value |> Jason.encode!() |> Jason.decode!()
end
