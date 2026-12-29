defmodule GroupherServerWeb.McpQuotaTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias GroupherServer.Repo
  alias GroupherServerWeb.McpGraphql.Quota

  test "independent pools share one grant window while other buckets retain their own allowance" do
    options = [pool: DBConnection.ConnectionPool, pool_size: 4, log: false]
    first = start_supervised!({Repo, options ++ [name: nil]}, id: :mcp_quota_first)
    second = start_supervised!({Repo, options ++ [name: nil]}, id: :mcp_quota_second)
    id = System.unique_integer([:positive, :monotonic])
    telemetry = make_ref()

    :ok =
      :telemetry.attach(
        telemetry,
        Repo.config()[:telemetry_prefix] ++ [:query],
        &__MODULE__.record_quota_query/4,
        {self(), telemetry}
      )

    on_exit(fn -> :telemetry.detach(telemetry) end)

    with_repo(first, fn ->
      Repo.delete_all(from(bucket in Quota, where: bucket.bucket_id == ^id))
    end)

    try do
      # Run just after a boundary if the current window is about to close.
      seconds_left = 60 - rem(System.os_time(:second), 60)
      if seconds_left <= 2, do: Process.sleep(seconds_left * 1000 + 100)

      results =
        1..24
        |> Task.async_stream(
          fn i ->
            repo = if rem(i, 2) == 0, do: first, else: second
            with_repo(repo, fn -> Quota.charge({:grant, id}, 3) end)
          end,
          max_concurrency: 8
        )
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.count(results, &(&1 == {:ok, :pass})) == 3

      assert Enum.count(results, &match?({:error, {:limited, delay}} when delay in 1..60, &1)) ==
               21

      timings =
        Enum.map(results, fn _ ->
          assert_receive {^telemetry, duration}, 100
          System.convert_time_unit(duration, :native, :microsecond)
        end)
        |> Enum.sort()

      refute_received {^telemetry, _}

      if System.get_env("MCP_QUOTA_REPORT") == "1" do
        IO.inspect(%{
          requests: length(results),
          sql_count: length(timings),
          query_p50_us: Enum.at(timings, 11),
          query_p95_us: Enum.at(timings, 22),
          query_max_us: List.last(timings)
        })
      end

      with_repo(second, fn ->
        assert {:ok, :pass} = Quota.charge({:credential, id}, 3)
        assert {:ok, :pass} = Quota.charge({:grant, -id}, 3)

        assert {1, _} =
                 Repo.update_all(
                   from(bucket in Quota,
                     where: bucket.bucket_type == "grant" and bucket.bucket_id == ^id
                   ),
                   inc: [observed_second: -60]
                 )
      end)

      assert with_repo(first, fn -> Quota.charge({:grant, id}, 3) end) == {:ok, :pass}

      with_repo(second, fn ->
        current =
          from(bucket in Quota, where: bucket.bucket_type == "grant" and bucket.bucket_id == ^id)

        future_second = System.os_time(:second) + 120
        assert {1, _} = Repo.update_all(current, set: [observed_second: future_second, used: 2])
        assert {:error, {:limited, 1}} = Quota.charge({:grant, id}, 3)
        assert %{used: 2, observed_second: ^future_second} = Repo.one!(current)
      end)

      with_repo(first, fn ->
        assert {:error, :verified} =
                 Repo.transaction(fn ->
                   assert_raise Postgrex.Error, fn ->
                     Repo.insert_all(Quota, [
                       %{bucket_type: "grant", bucket_id: id, observed_second: 0, used: nil}
                     ])
                   end

                   assert {:error, :unavailable} = Quota.charge({:grant, id}, 3)
                   Repo.rollback(:verified)
                 end)
      end)
    after
      with_repo(first, fn ->
        Repo.delete_all(from(bucket in Quota, where: bucket.bucket_id in [^id, ^(-id)]))
      end)
    end
  end

  def record_quota_query(_, timing, %{query: query}, {test, tag}) do
    if String.contains?(query, ~s(INSERT INTO "accounts"."mcp_quota_buckets")) do
      send(test, {tag, timing.query_time})
    end
  end

  defp with_repo(repo, fun) do
    previous = Repo.put_dynamic_repo(repo)

    try do
      fun.()
    after
      Repo.put_dynamic_repo(previous)
    end
  end
end
