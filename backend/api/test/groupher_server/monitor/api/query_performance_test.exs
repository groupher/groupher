defmodule GroupherServer.Test.Monitor.API.QueryPerformanceTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.API.{Filter, Query, Snapshot}
  alias Monitor.API.Model.Request
  alias GroupherServerWeb.Schema

  @tag :performance
  test "十万条受控记录下，真实 GraphQL 请求分页与集合版本的 SQL 取证" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)
    now = DateTime.utc_now(:second)
    environment = Monitor.Findings.Window.environment()

    for community_id <- [community.id, other.id], batch <- 0..49 do
      rows =
        for index <- 1..1000 do
          n = batch * 1000 + index

          %{
            id: Ecto.UUID.generate(),
            request_id: Ecto.UUID.generate(),
            community_id: community_id,
            environment: environment,
            occurred_at: DateTime.add(now, -120 - rem(n, 3600)),
            completed_at: DateTime.add(now, -60),
            status: if(rem(n, 20) == 0, do: 500, else: 200),
            duration_ms: rem(n, 3000),
            execution_status: "succeeded",
            operation_type: "query.analysis_trends_overview",
            root_field_count: 1,
            access_complete: true
          }
        end

      {1000, _} = Repo.insert_all(Request, rows)
    end

    query = """
    query PagedCommunityApiEvents($community:String!,$filter:ApiObservationFilter!) {
      pagedCommunityApiEvents(community:$community,filter:$filter,first:25) {
        total hasNextPage endCursor snapshotToken
        entries { recordId occurredAt status durationMs executionStatus }
      }
    }
    """

    start = DateTime.add(now, -86400)
    stop = DateTime.add(now, 1)

    variables = %{
      "community" => community.slug,
      "filter" => %{
        "recordType" => "REQUESTS",
        "after" => DateTime.to_iso8601(start),
        "before" => DateTime.to_iso8601(stop)
      }
    }

    owner_pid = self()
    tag = make_ref()

    :telemetry.attach(
      tag,
      [:groupher_server, :repo, :query],
      fn _, measures, metadata, _ ->
        if self() == owner_pid do
          send(
            owner_pid,
            {tag, metadata.source,
             System.convert_time_unit(measures.query_time, :native, :microsecond)}
          )
        end
      end,
      nil
    )

    rounds =
      try do
        for _ <- 1..5 do
          {elapsed, result} =
            :timer.tc(fn ->
              Absinthe.run(query, Schema, variables: variables, context: %{cur_user: owner})
            end)

          assert {:ok,
                  %{
                    data: %{
                      "pagedCommunityApiEvents" => %{
                        "total" => 50_000,
                        "hasNextPage" => true,
                        "entries" => entries
                      }
                    }
                  }} = result

          assert length(entries) == 25
          sql = drain(tag, [])
          assert Enum.count(sql, &(&1.source == "api_requests")) == 3
          %{elapsed_us: elapsed, sql: sql}
        end
      after
        :telemetry.detach(tag)
      end

    {:ok, filters} = Filter.normalize(%{record_type: :requests, after: start, before: stop})
    {:ok, snapshot} = Snapshot.open(nil, nil)

    base =
      Query.scoped({:community, community.id}, :requests)
      |> Query.visible(:requests, snapshot)
      |> Query.window(:requests, filters)

    plans = %{
      page:
        Repo.explain(:all, base |> Query.ordered(:requests, :recent) |> limit(26),
          analyze: true,
          buffers: true
        ),
      version: Repo.explain(:all, Snapshot.version_query(base), analyze: true, buffers: true)
    }

    if report = System.get_env("MONITOR_SQL_REPORT") do
      File.write!(
        report,
        Jason.encode!(
          %{
            fixture_rows: 100_000,
            matching_rows: 50_000,
            rounds: rounds,
            plans: plans,
            note: "受控隔离测试事务，统计估计不代表生产校准"
          },
          pretty: true
        )
      )
    end

    IO.puts("MONITOR_API_LARGE_QUERY " <> Jason.encode!(Enum.map(rounds, & &1.elapsed_us)))
  end

  defp drain(tag, result) do
    receive do
      {^tag, source, time} -> drain(tag, [%{source: source, query_us: time} | result])
    after
      0 -> Enum.reverse(result)
    end
  end
end
