defmodule GroupherServer.Test.Monitor.API.ScaleEvidenceTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Auth, CMS, Monitor}
  alias Auth.Actor
  alias Monitor.API.Model.Request
  alias Monitor.Findings.Model.Finding

  @tag :performance
  @tag timeout: 180_000
  test "100k 自有环境请求的完整 Stats 与实际持久化 Finding 证据体积" do
    saved = Application.fetch_env(:groupher_server, :monitor_environment)
    environment = "api-scale-" <> Ecto.UUID.generate()
    Application.put_env(:groupher_server, :monitor_environment, environment)

    on_exit(fn ->
      case saved do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, facts} = CMS.community_passport_scope(owner, community)
    now = DateTime.utc_now(:second)
    base = DateTime.from_unix!(div(DateTime.to_unix(now), 300) * 300 - 600)
    at = DateTime.add(base, -100)

    for batch <- 0..99 do
      entries =
        for n <- 1..1000 do
          %{
            id: Ecto.UUID.generate(),
            request_id: Ecto.UUID.generate(),
            environment: environment,
            community_id: community.id,
            occurred_at: at,
            completed_at: DateTime.add(at, 1),
            status: 503,
            duration_ms: rem(batch * 1000 + n, 1000),
            execution_status: "unknown",
            operation_type: "query.analysis_trends_overview",
            root_field_count: 1,
            access_complete: true
          }
        end

      assert {1000, nil} = Repo.insert_all(Request, entries)
    end

    Monitor.Collection.event(:api, :success, %{community_id: community.id})
    range = {:community, community.id}

    opts = %{
      record_type: :requests,
      after: DateTime.add(base, -900),
      before: DateTime.add(base, 300)
    }

    middle = base

    buckets = [
      %{window_start: opts.after, window_end: middle},
      %{window_start: middle, window_end: opts.before}
    ]

    for {label, extra} <- [{:total, %{}}, {:buckets, %{buckets: buckets}}] do
      {elapsed, queries, {:ok, stats}} =
        profile(fn ->
          Monitor.api_stats(range, %Actor{user: owner}, facts, Map.merge(opts, extra))
        end)

      assert stats.total == 100_000
      assert length(queries) == if(label == :total, do: 4, else: 5)

      # Historical synthetic input does not prove that a freshly started collector covered this past window.
      refute stats.coverage.supported

      IO.puts(
        "API_SCALE_STATS label=#{label} rows=100000 total_us=#{elapsed} queries=#{length(queries)} db_us=#{Enum.sum(queries)} coverage=#{inspect(stats.coverage.reasons)} environment=#{environment}"
      )
    end

    for until <- [base, DateTime.add(base, 300), DateTime.add(base, 600)] do
      {elapsed, result} =
        :timer.tc(fn ->
          Monitor.finding_scan(range, :api_server_error_rate, %{
            from: DateTime.add(until, -900),
            until: until,
            ingested_before: now,
            coverage: fn _, _ -> {:ok, :pass} end
          })
        end)

      assert {:ok, _} = result

      IO.puts(
        "API_SCALE_FINDING window=#{DateTime.to_iso8601(until)} rows=100000 total_us=#{elapsed}"
      )
    end

    finding =
      Repo.get_by!(Finding,
        environment: environment,
        community_id: community.id,
        detector: "api_server_error_rate"
      )

    assert finding.occurrences == 100_000
    assert length(finding.evidence_refs) == 100_000
    assert map_size(finding.evidence_metadata) == 100_000
    {:ok, finding_uuid} = Ecto.UUID.dump(finding.finding_id)

    assert {:ok, %{rows: [[stored_bytes, refs_bytes, metadata_bytes]]}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT pg_column_size(f), pg_column_size(evidence_refs), pg_column_size(evidence_metadata) FROM monitor.findings f WHERE finding_id=$1::uuid AND environment=$2",
               [finding_uuid, environment]
             )

    {:ok, %{entries: [listed]}} =
      Monitor.visible_findings(:list, range, "api", %Actor{user: owner}, facts, %{})

    assert {:ok, page} =
             Monitor.visible_findings(:evidence, range, "api", %Actor{user: owner}, facts, %{
               finding_id: listed.finding_id,
               snapshot_token: listed.snapshot_token,
               first: 50
             })

    assert length(page.entries) == 50
    assert page.has_next_page

    assert {:ok, %{rows: [[baseline_bytes]]}} =
             Ecto.Adapters.SQL.query(
               Repo,
               "SELECT pg_column_size(group_baseline) FROM monitor.detector_states WHERE environment=$1 AND scope_key=$2 AND detector='api_server_error_rate'",
               [environment, "community:#{community.id}"]
             )

    json_bytes = byte_size(Jason.encode!(page))

    IO.puts(
      "API_SCALE_EVIDENCE rows=100000 finding_stored_bytes=#{stored_bytes} refs_stored_bytes=#{refs_bytes} metadata_stored_bytes=#{metadata_bytes} baseline_stored_bytes=#{baseline_bytes} response50_json_bytes=#{json_bytes} environment=#{environment}"
    )
  end

  defp profile(execute) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(id, event, &__MODULE__.capture_sql/4, {self(), id})

    try do
      {elapsed, result} = :timer.tc(execute)
      {elapsed, samples(id, []), result}
    after
      :telemetry.detach(id)
    end
  end

  @doc false
  def capture_sql(_, timing, _, {owner, id}) when self() == owner do
    send(owner, {id, System.convert_time_unit(timing.query_time, :native, :microsecond)})
  end

  def capture_sql(_, _, _, _), do: :ok

  defp samples(id, accumulated) do
    receive do
      {^id, elapsed} -> samples(id, [elapsed | accumulated])
    after
      0 -> accumulated
    end
  end
end
