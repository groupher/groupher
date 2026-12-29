defmodule GroupherServer.Test.Monitor.API.MeasurementTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Monitor
  alias Monitor.API.{Eligibility, Measurement, Query}
  alias Monitor.API.Model.Request
  alias Monitor.Access.Model.Event

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    %{community: community, now: DateTime.utc_now(:second)}
  end

  test "100 个合格请求 5 次失败，12 个决定不进入请求量；部分失败只计一次", ctx do
    for n <- 1..100 do
      status =
        cond do
          n <= 2 -> "partial_failed"
          n <= 5 -> "failed"
          true -> "succeeded"
        end

      insert(ctx, %{execution_status: status, duration_ms: n - 1})
    end

    for _ <- 1..12 do
      decision(ctx, %{stage: "field_authorization", result: "allow"})
    end

    assert {:ok, result} =
             Measurement.requests(Query.scoped({:community, ctx.community.id}, :requests), 90)

    assert result.total == 100
    assert result.http_samples == 100
    assert result.execution_samples == 100
    assert result.execution_failures == 5
    assert result.partial_failed == 2
    assert result.failed == 3
    assert result.slow_requests == 9
    assert {:ok, 50_000} = Eligibility.ratio(result.execution_failures, result.execution_samples)
    assert_in_delta result.p95_duration_ms, 94.05, 0.00001
  end

  test "执行排除 5xx、未执行和未知；历史完成保持未知，负值与缺失耗时排除，0 有效", ctx do
    for attrs <- [
          %{execution_status: "succeeded", duration_ms: 0},
          %{execution_status: "failed", status: 503, duration_ms: 12},
          %{execution_status: "not_executed", duration_ms: nil},
          %{execution_status: "unknown", duration_ms: -1},
          %{execution_status: nil, completed_at: nil, duration_ms: 10}
        ],
        do: insert(ctx, attrs)

    # 仅预留行既不进入聚合，也不能伪装为完成成功。
    Repo.insert!(%Request{
      request_id: Ecto.UUID.generate(),
      environment: Monitor.Findings.Window.environment(),
      community_id: ctx.community.id,
      credential_id: 9001,
      community_ids: [ctx.community.id],
      occurred_at: ctx.now
    })

    assert {:ok, result} =
             Measurement.requests(Query.scoped({:community, ctx.community.id}, :requests), 10)

    assert result.total == 5
    assert result.http_samples == 5
    assert result.server_errors == 1
    assert result.execution_samples == 1
    assert result.execution_failures == 0
    assert result.execution_unknown_samples == 2
    assert result.duration_samples == 3
    assert result.slow_requests == 1
    assert result.legacy_completed == 1
    assert {:ok, nil} = Eligibility.ratio(0, 0)
    assert {:error, :invalid_api_metric_sample} = Eligibility.ratio(2, 1)
  end

  test "95 允许、5 拒绝与 900 次凭据拒绝按阶段独立，不成为 905/1000", ctx do
    for n <- 1..100 do
      decision(ctx, %{stage: "field_authorization", result: if(n <= 5, do: "deny", else: "allow")})
    end

    for _ <- 1..900, do: decision(ctx, %{stage: "credential_authentication", result: "deny"})

    assert {:ok, rows} =
             Measurement.decisions(Query.scoped({:community, ctx.community.id}, :decisions))

    field = Enum.find(rows, &(&1.stage == "field_authorization"))
    credential = Enum.find(rows, &(&1.stage == "credential_authentication"))
    assert field.total == 100
    assert field.authorization_samples == 100
    assert field.authorization_denied == 5
    assert credential.total == 900
    assert credential.authorization_samples == 0

    assert {:ok, 50_000} =
             Eligibility.ratio(field.authorization_denied, field.authorization_samples)
  end

  test "P95 直接取有效样本，不平均自然日分位", ctx do
    for duration <- [0, 10, 20, 30, 100], do: insert(ctx, %{duration_ms: duration})

    assert {:ok, %{p95_duration_ms: p95}} =
             Measurement.requests(Query.scoped({:community, ctx.community.id}, :requests), 100)

    assert_in_delta p95, 86.0, 0.00001
  end

  defp insert(ctx, attrs) do
    Repo.insert!(
      struct!(
        Request,
        Map.merge(
          %{
            request_id: Ecto.UUID.generate(),
            environment: Monitor.Findings.Window.environment(),
            community_id: ctx.community.id,
            occurred_at: ctx.now,
            completed_at: ctx.now,
            status: 200,
            duration_ms: 342,
            execution_status: "succeeded"
          },
          attrs
        )
      )
    )
  end

  defp decision(ctx, attrs) do
    Repo.insert!(
      struct!(
        Event,
        Map.merge(
          %{
            request_id: Ecto.UUID.generate(),
            environment: Monitor.Findings.Window.environment(),
            community_id: ctx.community.id,
            mode: :api,
            type: :manual,
            credential_id: 9001,
            transport: :http,
            inserted_at: ctx.now,
            stage: "field_authorization",
            action: "analysis.web.read",
            result: "allow"
          },
          attrs
        )
      )
    )
  end
end
