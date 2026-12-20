defmodule GroupherServer.Test.Monitor.FindingQueryV3Test do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Monitor
  alias Monitor.Findings.{Model.Finding, Query, Window}

  setup do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)
    now = DateTime.utc_now(:second)
    scope = {:community, community.id}
    {:ok, identity} = Window.identity(scope)
    %{scope: scope, identity: identity, now: now}
  end

  test "列表与详情快照token一致且不泄露私有证据，成员修订废弃旧列表游标", ctx do
    row = finding(ctx, "open")
    finding(ctx, "open")
    assert {:ok, page} = Query.list(ctx.scope, %{first: 1})
    assert {:ok, all} = Query.list(ctx.scope, %{})
    listed = Enum.find(all.entries, &(&1.finding_id == row.finding_id))
    assert {:ok, detail} = Monitor.Findings.detail(ctx.scope, row.finding_id)
    assert listed.snapshot_token == detail.snapshot_token

    for entry <- all.entries, key <- [:evidence_refs, :evidence_metadata, :recurrence_snapshot] do
      refute Map.has_key?(entry, key)
    end

    row |> Ecto.Changeset.change(evidence_refs: [Ecto.UUID.generate()]) |> Repo.update!()

    assert {:error, :finding_query_snapshot_stale} =
             Query.list(ctx.scope, %{first: 1, cursor: page.end_cursor})

    assert {:ok, next_page} = Query.list(ctx.scope, %{})
    revised = Enum.find(next_page.entries, &(&1.finding_id == row.finding_id))
    refute revised.snapshot_token == listed.snapshot_token
    assert {:ok, next_detail} = Monitor.Findings.detail(ctx.scope, row.finding_id)
    assert revised.snapshot_token == next_detail.snapshot_token
  end

  test "完整总数不截预览，人工处置不隐藏仍活跃的问题", ctx do
    for status <- ["open", "resolved", "ignored", "open"], do: finding(ctx, status)
    finding(ctx, "open", false)

    assert {:ok, %{entries: entries, total: 4, has_next_page: true}} =
             Query.list(ctx.scope, %{first: 3})

    assert length(entries) == 3

    assert {:ok, %{total: 1, entries: [%{status: "resolved", active: true}]}} =
             Query.list(ctx.scope, %{status: "resolved"})

    assert {:ok, %{total: 5}} = Query.list(ctx.scope, %{include_inactive: true})
  end

  test "当前发布集合变化使旧游标失效，重载首页可恢复", ctx do
    first = finding(ctx, "open")
    finding(ctx, "open")
    assert {:ok, %{end_cursor: cursor}} = Query.list(ctx.scope, %{first: 1})
    first |> Ecto.Changeset.change(status: "resolved", status_version: 1) |> Repo.update!()

    assert {:error, :finding_query_snapshot_stale} =
             Query.list(ctx.scope, %{first: 1, cursor: cursor})

    assert {:ok, %{total: 2}} = Query.list(ctx.scope, %{first: 1})
  end

  test "未知建档时间有独立服务端组，period筛选参与游标身份", ctx do
    finding(ctx, "open") |> Ecto.Changeset.change(created_at: nil) |> Repo.update!()
    finding(ctx, "open")
    today = DateTime.new!(DateTime.to_date(ctx.now), ~T[00:00:00])

    periods = %{
      tomorrow: DateTime.add(today, 1, :day),
      today: today,
      yesterday: DateTime.add(today, -1, :day),
      week: DateTime.add(today, -6, :day),
      month: DateTime.add(today, -29, :day)
    }

    assert {:ok, %{total: 1, entries: [%{created_at: nil, period: :unknown}]}} =
             Query.list(ctx.scope, %{periods: periods, period: :unknown})

    assert {:error, :invalid_finding_filter} = Query.list(ctx.scope, %{period: :unknown})
  end

  test "平台仅MCP保留管理默认视图，Logs与API按活跃性显示全部人工状态", ctx do
    {:ok, identity} = Window.identity(:global)
    global = %{ctx | scope: :global, identity: identity}
    detector = "view-" <> Ecto.UUID.generate()

    logs =
      finding(global, "resolved") |> Ecto.Changeset.change(detector: detector) |> Repo.update!()

    api =
      finding(global, "ignored")
      |> Ecto.Changeset.change(source: "api", detector: detector)
      |> Repo.update!()

    finding(global, "resolved")
    |> Ecto.Changeset.change(source: "mcp", detector: detector)
    |> Repo.update!()

    assert {:ok, %{entries: [%{finding_id: logs_id}], total: 1}} =
             Query.list(:global, %{source: "logs", detector: detector})

    assert logs_id == logs.finding_id

    assert {:ok, %{entries: [%{finding_id: api_id}], total: 1}} =
             Query.list(:global, %{source: "api", detector: detector})

    assert api_id == api.finding_id

    assert {:ok, %{entries: [], total: 0}} =
             Query.list(:global, %{source: "mcp", detector: detector})

    assert {:ok, %{total: 1}} =
             Query.list(:global, %{source: "mcp", detector: detector, include_inactive: true})
  end

  defp finding(ctx, status, active \\ true) do
    Repo.insert!(
      struct!(
        Finding,
        Map.merge(ctx.identity, %{
          finding_id: Ecto.UUID.generate(),
          detector: "query-fixture-" <> Ecto.UUID.generate(),
          detector_version: 1,
          source: "logs",
          component: "command",
          reason: "pending",
          title: "受控问题",
          active: active,
          status: status,
          status_version: 0,
          occurrences: 1,
          ratio_ppm: 0,
          metrics: %{},
          evidence_refs: [],
          evidence_metadata: %{},
          first_seen_at: ctx.now,
          last_seen_at: ctx.now,
          computed_at: ctx.now,
          created_at: ctx.now,
          window_from: DateTime.add(ctx.now, -300),
          window_until: ctx.now,
          ingested_before: ctx.now
        })
      )
    )
  end
end
