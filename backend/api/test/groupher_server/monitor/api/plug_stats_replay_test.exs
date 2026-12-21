defmodule GroupherServer.Test.Monitor.API.PlugStatsReplayTest do
  use GroupherServer.TestMate, async: false
  import Plug.Conn
  alias GroupherServer.{Accounts, Auth, CMS, Monitor, Test}
  alias Auth.Actor
  alias Test.MonitorApiPlug
  alias Accounts.Profiles.BrowserSessions
  alias Monitor.API.Model.Request

  setup do
    saved =
      Map.new(
        [:monitor_environment, :community_api_enabled, :api_token_origin_secret],
        &{&1, Application.fetch_env(:groupher_server, &1)}
      )

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "plug-stats-" <> Ecto.UUID.generate()
    )

    Application.put_env(:groupher_server, :community_api_enabled, true)
    Application.put_env(:groupher_server, :api_token_origin_secret, :local)

    on_exit(fn ->
      for {key, previous} <- saved do
        case previous do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, facts} = CMS.community_passport_scope(owner, community)
    {:ok, session} = BrowserSessions.create(owner)

    conn =
      build_conn()
      |> put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-groupher-csrf", "1")
      |> put_req_header("origin", "https://dash.groupher.localhost")

    query =
      "mutation($expires:DateTime!,$grants:[CredentialGrantInput!]!){createCredential(mode:API,name:\"plug-stats-replay\",expiresAt:$expires,grants:$grants){token}}"

    %{"token" => token} =
      gq_query(conn, query, %{
        expires: DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 3600)),
        grants: [
          %{community: community.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
        ]
      })

    %{owner: owner, actor: %Actor{user: owner}, community: community, facts: facts, token: token}
  end

  test "真实 Plug 90/10 进入 Stats，API 与 MCP 对同样本使用相同连续 P95，并实测完整 Stats SQL", ctx do
    first = DateTime.utc_now(:second)

    ids =
      for n <- 1..100 do
        conn =
          Plug.Test.conn(
            :post,
            "/graphql",
            Jason.encode!(%{
              query: "query($c:String!,$m:String!){first(community:$c,mood:$m)}",
              variables: %{c: ctx.community.slug, m: if(n <= 10, do: "fail", else: "ok")}
            })
          )
          |> put_req_header("content-type", "application/json")
          |> put_req_header("authorization", "Bearer #{ctx.token}")
          |> MonitorApiPlug.call(MonitorApiPlug.init([]))

        assert conn.status == 200
        [id] = get_resp_header(conn, "x-request-id")
        id
      end

    rows =
      Repo.all(
        from(r in Request,
          where: r.request_id in ^ids and r.environment == ^Monitor.Findings.Window.environment()
        )
      )

    assert length(rows) == 100
    assert Enum.count(rows, &(&1.execution_status == "failed")) == 10

    for row <- rows do
      assert {:ok, :pass} =
               Monitor.mcp_call_record(%{
                 call_id: Ecto.UUID.generate(),
                 request_id: row.request_id,
                 tool: "community_analysis_pages",
                 occurred_at: row.occurred_at,
                 duration_ms: row.duration_ms,
                 result: if(row.execution_status == "failed", do: "failed", else: "success"),
                 transport: "http",
                 community_id: ctx.community.id,
                 community_slug: ctx.community.slug,
                 login: ctx.owner.login
               })
    end

    # Completion cutoff is strictly half-open; wait for the actual clock rather than forge completion times.
    Process.sleep(1100)
    until = DateTime.utc_now(:second)
    opts = %{record_type: :requests, after: first, before: DateTime.add(until, 1)}
    range = {:community, ctx.community.id}

    assert {:ok, stats} =
             profile(:requests, fn -> Monitor.api_stats(range, ctx.actor, ctx.facts, opts) end)

    assert stats.total == 100

    assert %{numerator: 10, denominator: 100, ratio_ppm: 100_000, state: :available} =
             stats.execution_failure_rate

    assert stats.server_error_rate.ratio_ppm == 0

    assert {:ok, mcp} =
             Monitor.mcp_view(
               :overview,
               ctx.actor,
               range,
               ctx.facts,
               %{window_start: first, window_end: until},
               %{}
             )

    assert mcp.total == 100
    assert stats.p95_duration_ms == mcp.p95_duration_ms
    durations = Enum.sort(Enum.map(rows, & &1.duration_ms))

    assert_in_delta stats.p95_duration_ms,
                    Enum.at(durations, 94) * 0.95 + Enum.at(durations, 95) * 0.05,
                    0.00001

    assert {:ok, decisions} =
             profile(:decisions, fn ->
               Monitor.api_stats(range, ctx.actor, ctx.facts, %{opts | record_type: :decisions})
             end)

    assert decisions.total >= 100
    assert decisions.authorization_rate.ratio_ppm == 0
    midpoint = DateTime.add(first, 1)
    stop = DateTime.add(until, 1)
    assert DateTime.before?(midpoint, stop)

    buckets = [
      %{window_start: first, window_end: midpoint},
      %{window_start: midpoint, window_end: stop}
    ]

    for type <- [:requests, :decisions] do
      assert {:ok, trend} =
               profile({type, :buckets}, fn ->
                 Monitor.api_stats(
                   range,
                   ctx.actor,
                   ctx.facts,
                   Map.put(%{opts | record_type: type}, :buckets, buckets)
                 )
               end)

      assert length(trend.buckets) == 2

      assert Enum.sum(Enum.map(trend.buckets, & &1.observed_total)) ==
               if(type == :requests, do: 100, else: decisions.total)
    end

    IO.puts(
      "PLUG_STATS_REPLAY total=100 failed=10 api_p95=#{stats.p95_duration_ms} mcp_p95=#{mcp.p95_duration_ms} environment=#{Monitor.Findings.Window.environment()}"
    )
  end

  defp profile(label, execute) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(id, event, &__MODULE__.capture_sql/4, {self(), id})

    try do
      {elapsed, result} = :timer.tc(execute)
      queries = samples(id, [])
      assert Enum.all?(queries, fn {_, query} -> not String.contains?(query, "SELECT r0.*") end)

      IO.puts(
        "STATS_SQL #{inspect(label)} total_us=#{elapsed} queries=#{length(queries)} db_us=#{Enum.sum(Enum.map(queries, &elem(&1, 0)))} statements=#{inspect(Enum.map(queries, &elem(&1, 1)))}"
      )

      result
    after
      :telemetry.detach(id)
    end
  end

  @doc false
  def capture_sql(_, timing, %{query: query}, {owner, id}) when self() == owner do
    send(owner, {id, System.convert_time_unit(timing.query_time, :native, :microsecond), query})
  end

  def capture_sql(_, _, _, _), do: :ok

  defp samples(id, collected) do
    receive do
      {^id, elapsed, query} -> samples(id, [{elapsed, query} | collected])
    after
      0 -> Enum.reverse(collected)
    end
  end
end
