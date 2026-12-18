defmodule GroupherServer.Test.Monitor.ScopesTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{Auth, CMS, Monitor, Passport}
  alias Auth.Actor
  alias Monitor.Mcp.Model.Call
  alias Passport.Model.GlobalPassport

  test "平台检测独立统计调用，社区检测与证据仅使用已确认归属" do
    {:ok, owner} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)
    {:ok, platform} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(stranger)
    actor = %Actor{user: owner}
    platform_actor = %Actor{user: platform}

    Repo.insert!(%GlobalPassport{
      user_id: platform.id,
      permissions: %{"mcp.insights.read" => true}
    })

    {:ok, facts} = CMS.community_passport_scope(owner, community)
    {:ok, global_facts} = Passport.global_scope(platform)
    now = DateTime.utc_now(:second)

    previous =
      DateTime.from_unix!(DateTime.to_unix(now, :microsecond) - 120_000_000, :microsecond)

    for {community_id, slug, failures} <- [
          {community.id, community.slug, 2},
          {other.id, other.slug, 2},
          {nil, nil, 2}
        ] do
      rows =
        for n <- 1..10 do
          %{
            call_id: Ecto.UUID.generate(),
            community_id: community_id,
            community_slug: slug,
            tool: "community_analysis_pages",
            result: if(n <= failures, do: "rejected", else: "success"),
            failure_stage: if(n <= failures, do: "parameter"),
            error_code: if(n <= failures, do: "invalid_input"),
            transport: "http",
            occurred_at: previous,
            inserted_at: previous,
            duration_ms: 1
          }
        end

      Repo.insert_all(
        Call,
        Enum.map(rows, &Map.put(&1, :environment, Monitor.Findings.Window.environment()))
      )
    end

    window = %{
      until: now,
      from: DateTime.add(now, -1, :day),
      coverage: fn _, _ -> {:ok, :pass} end
    }

    assert {:ok, %{findings: 1}} = Monitor.finding_scan(:global, :mcp_parameter_error, window)

    assert {:ok, %{findings: 0}} =
             Monitor.finding_scan({:community, community.id}, :mcp_parameter_error, window)

    assert {:ok, %{findings: 0}} =
             Monitor.finding_scan({:community, other.id}, :mcp_parameter_error, window)

    assert {:ok, %{entries: [finding]}} =
             Monitor.visible_findings(:list, :global, "mcp", platform_actor, global_facts, %{})

    assert finding.occurrences == 6
    assert finding.metrics["tool_calls"] == 30

    assert {:error, :permission_denied} =
             Monitor.visible_findings(:list, :global, "mcp", actor, facts, %{})

    assert {:error, :permission_denied} =
             Monitor.visible_findings(
               :list,
               {:community, community.id},
               "mcp",
               platform_actor,
               global_facts,
               %{}
             )

    assert {:error, :finding_not_found} =
             Monitor.visible_findings(
               :detail,
               {:community, community.id},
               "mcp",
               actor,
               facts,
               %{finding_id: finding.finding_id}
             )

    evidence = %{finding_id: finding.finding_id, snapshot_token: finding.snapshot_token}

    assert {:ok, %{entries: [_ | _]}} =
             Monitor.visible_findings(
               :evidence,
               :global,
               "mcp",
               platform_actor,
               global_facts,
               evidence
             )

    assert {:error, :finding_not_found} =
             Monitor.visible_findings(
               :evidence,
               {:community, community.id},
               "mcp",
               actor,
               facts,
               evidence
             )

    assert {:ok, %{entries: entries}} =
             Monitor.mcp_view(:page, actor, {:community, community.id}, facts, %{}, %{})

    assert length(entries) == 10
    assert Enum.all?(entries, &(&1.community_id == community.id))
  end

  test "API 请求与准入分别计数，多社区或未知归属请求仅进入平台范围" do
    {:ok, owner} = db_insert(:user)
    {:ok, platform} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)

    Repo.insert!(%GlobalPassport{
      user_id: platform.id,
      permissions: %{"api.monitor.platform.read" => true}
    })

    {:ok, facts} = CMS.community_passport_scope(owner, community)
    {:ok, global_facts} = Passport.global_scope(platform)
    now = DateTime.utc_now(:second)
    start = DateTime.add(now, -60, :second)
    own_id = Ecto.UUID.generate()
    mixed_id = Ecto.UUID.generate()
    unknown_id = Ecto.UUID.generate()

    for id <- [own_id, mixed_id, unknown_id] do
      assert {:ok, :pass} =
               Monitor.record_api_request(%{
                 request_id: id,
                 community_id: if(id == own_id, do: community.id),
                 status: 200,
                 duration_ms: 4,
                 occurred_at: now
               })
    end

    for {id, cid} <- [
          {own_id, community.id},
          {own_id, community.id},
          {mixed_id, community.id},
          {unknown_id, nil},
          {unknown_id, other.id}
        ] do
      assert {:ok, _} =
               Monitor.record_credential_access(%{
                 request_id: id,
                 community_id: cid,
                 mode: :api,
                 transport: :http,
                 result: "deny",
                 reason: "test"
               })
    end

    stop = DateTime.add(DateTime.utc_now(:second), 1, :second)
    query = %{record_type: :requests, after: start, before: stop}
    range = {:community, community.id}
    actor = %Actor{user: owner}
    platform_actor = %Actor{user: platform}

    assert {:ok, %{total: 1, entries: [%{request_id: ^own_id}]}} =
             read_profile(:community_api_requests, 3, fn ->
               Monitor.page_api_observations(range, actor, facts, query)
             end)

    assert {:ok, %{total: 3}} =
             read_profile(:platform_api_requests, 3, fn ->
               Monitor.page_api_observations(:global, platform_actor, global_facts, query)
             end)

    assert {:ok, %{total: 3, end_cursor: cursor}} =
             Monitor.page_api_observations(
               range,
               actor,
               facts,
               %{query | record_type: :decisions} |> Map.put(:first, 1)
             )

    assert {:error, :invalid_api_snapshot} =
             Monitor.page_api_observations(
               :global,
               platform_actor,
               global_facts,
               %{query | record_type: :decisions} |> Map.put(:cursor, cursor)
             )

    assert {:ok, %{total: 5}} =
             Monitor.page_api_observations(:global, platform_actor, global_facts, %{
               query
               | record_type: :decisions
             })
  end

  test "未能补齐响应状态的请求仍按已验证的凭据和绑定社区计量" do
    request_id = Ecto.UUID.generate()
    community_id = 1001

    assert {:ok, :pass} =
             Monitor.reserve_api_request(%{
               request_id: request_id,
               credential_id: 2001,
               community_ids: [community_id, 1002],
               occurred_at: DateTime.utc_now(:second)
             })

    assert {:error, :api_request_not_recorded} =
             Monitor.complete_api_request(%{
               request_id: request_id,
               community_id: community_id,
               status: 200,
               duration_ms: 2_147_483_648
             })

    usage =
      from(r in Monitor.API.Model.Request,
        where:
          r.request_id == ^request_id and not is_nil(r.credential_id) and
            ^community_id in r.community_ids
      )

    assert Repo.aggregate(usage, :count) == 1
    assert %{status: nil, duration_ms: nil, community_id: nil} = Repo.one!(usage)
  end

  defp read_profile(label, count, fun) do
    tag = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    owner = self()

    :ok =
      :telemetry.attach(
        tag,
        event,
        fn _, timings, %{query: sql}, _ ->
          if self() == owner do
            sample = System.convert_time_unit(timings.query_time, :native, :microsecond)
            send(owner, {tag, sample, String.contains?(sql, ~s("api_requests"))})
          end
        end,
        nil
      )

    try do
      {elapsed, result} = :timer.tc(fun)
      queries = drain(tag, [])
      assert length(queries) == count
      assert Enum.all?(queries, fn {_time, api_request?} -> api_request? end)

      if System.get_env("MONITOR_SQL_PROFILE") == "1" do
        IO.puts(
          "MONITOR_API_SQL #{label} elapsed_us=#{elapsed} sql_us=#{inspect(Enum.map(queries, &elem(&1, 0)))}"
        )
      end

      result
    after
      :telemetry.detach(tag)
    end
  end

  defp drain(tag, acc) do
    receive do
      {^tag, timing, api_request?} -> drain(tag, [{timing, api_request?} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
