Code.require_file("search_s1/fixture.exs", __DIR__)
Code.require_file("search_s1/engine.exs", __DIR__)
Code.require_file("search_s1/provider.exs", __DIR__)

defmodule SearchS1Test do
  use ExUnit.Case, async: false
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Performance, Repo, Search}
  alias Performance.SqlCapture
  alias SearchS1.{Engine, Fixture, Migration, Provider}

  @moduletag :performance
  @moduletag timeout: 180_000
  @version 20_991_226_006_001

  setup_all do
    config = Repo.config()
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert config[:database] == target[:database]
    assert config[:hostname] == "127.0.0.1"
    assert String.ends_with?(config[:database], "_test")
    assert :ok = migrate(:up)

    on_exit(fn ->
      assert :ok = migrate(:down)
    end)

    :ok
  end

  defp migrate(direction) do
    Sandbox.mode(Repo, :auto)

    try do
      case direction do
        :up -> Ecto.Migrator.up(Repo, @version, Migration, log: false)
        :down -> Ecto.Migrator.down(Repo, @version, Migration, log: false)
      end
    after
      Sandbox.mode(Repo, :manual)
    end
  end

  test "固定语料、用户中段、排序、分批续取和重建" do
    Sandbox.unboxed_run(Repo, fn ->
      documents = Fixture.documents()
      count = length(documents)
      assert ^count = sample("seed", fn -> Engine.rebuild(documents) end)
      IO.inspect(Engine.metadata(), label: "S1 small")

      for {text, communities, expected} <- Fixture.cases() do
        first = sample("first", fn -> {:ok, Engine.fetch(text, communities, nil, 5)} end)
        assert keys(first) == expected

        timings =
          for _ <- 1..20 do
            {us, result} = :timer.tc(Engine, :fetch, [text, communities, nil, 5])
            assert keys(result) == expected
            us
          end

        IO.inspect(
          {text, communities, length(expected), percentile(timings, 50), percentile(timings, 95)},
          label: "S1 warm"
        )
      end

      assert [302, 301] = sample("users", fn -> {:ok, Engine.users("cker")} end)
      assert [] = Engine.users("unknown")
      assert [] = Engine.users("%")
      assert [301] = Engine.users("_")
      assert [] = Engine.fetch("%", ["a"], nil, 5)
      assert [row] = Engine.fetch("私有化", ["private"], nil, 5)
      assert elem(row, 3) == 111

      first = Engine.fetch("Docker部署", ~w(a b), nil, 2)
      second = Engine.fetch("Docker部署", ~w(a b), List.last(first), 2)
      third = Engine.fetch("Docker部署", ~w(a b), List.last(second), 2)
      assert keys(first ++ second ++ third) == keys(Engine.fetch("Docker部署", ~w(a b), nil, 5))
      assert ^count = sample("rebuild", fn -> Engine.rebuild(documents) end)

      for {text, communities, expected} <- Fixture.cases() do
        assert keys(Engine.fetch(text, communities, nil, 5)) == expected
      end
    end)
  end

  test "一万候选按通过比例和位置测量真实 SQL 与模拟确认成本" do
    Sandbox.unboxed_run(Repo, fn ->
      assert 10_000 = sample("bulk", fn -> Engine.rebuild(Fixture.candidates()) end)
      IO.inspect(Engine.metadata(), label: "S1 large")

      for count <- [10_000, 5_000, 1_000, 100, 10, 0],
          location <- if(count in [0, 10_000], do: [:head], else: [:head, :uniform, :tail]) do
        expected = Fixture.positions(count, location)
        allowed = MapSet.new(expected)

        assert_scan(:all, location, expected, allowed, 10_000)
        assert_scan(:preview, location, expected, allowed, 6)
        assert_request(location, expected, allowed)

        for mode <- [:min80, :ramp] do
          compare(mode, location, expected, allowed)
        end
      end
    end)
  end

  defp compare(mode, location, expected, allowed) do
    {{:ok, {ids, scanned}}, evidence} =
      SqlCapture.capture("s1", "SearchS1Batch", fn ->
        {:ok, compare_batches(mode, nil, allowed, [], 0)}
      end)

    assert evidence.status == "collected"
    counts = SqlCapture.counts(evidence.queries)
    assert counts["rows"] == scanned
    assert counts["sql-count"] <= 8
    assert scanned <= 500
    assert Enum.take(ids, 6) == Enum.take(Enum.filter(expected, &(&1 <= 500)), 6)
    assert length(ids) >= 6 == Enum.at(expected, 5, 10_000) <= 500

    IO.inspect(
      {mode, length(expected), location, counts["sql-count"], scanned, counts["query-us"],
       evidence.elapsedUs},
      label: "S1 batch"
    )
  end

  defp compare_batches(_, _, _, hits, scanned) when scanned == 500 or length(hits) >= 6 do
    {Enum.reverse(hits), scanned}
  end

  defp compare_batches(mode, position, allowed, hits, scanned) do
    batch =
      case {mode, scanned} do
        {:min80, _} -> 80
        {:ramp, 0} -> 6
        {:ramp, 6} -> 64
        {:ramp, _} -> 128
      end

    size = min(500 - scanned, batch)
    rows = Engine.fetch("固定候选", ["a"], position, size)
    assert length(rows) == size
    ids = Enum.map(rows, &elem(&1, 3))
    assert ids == Enum.to_list((scanned + 1)..(scanned + size))
    accepted = Enum.filter(ids, &MapSet.member?(allowed, &1))
    compare_batches(mode, List.last(rows), allowed, Enum.reverse(accepted, hits), scanned + size)
  end

  defp assert_request(location, expected, allowed) do
    {:ok, registry} = Search.registry([Provider])

    ctx = %Search.Ctx{
      registry: registry,
      entry: :global,
      actor: 1,
      purpose: :global_search,
      communities: ["a"]
    }

    query = %{"version" => 1, "text" => "固定候选", "sources" => [%{"resource" => "artiment"}]}
    Process.put({Provider, :allowed}, allowed)

    {result, evidence} =
      SqlCapture.capture("s1", "SearchS1Run", fn ->
        Search.run(query, ctx, %{cursor: %{first: 5}})
      end)

    counts = SqlCapture.counts(evidence.queries)
    assert evidence.unattributed == 0
    assert counts["sql-count"] == counts["select-count"]
    assert counts["sql-count"] <= 8
    assert counts["rows"] <= ctx.candidate_limit

    if Enum.at(expected, 5, 10_000) <= ctx.candidate_limit do
      assert {:ok, %{entries: hits, has_next_page: true, end_cursor: cursor}} = result
      assert Enum.map(hits, &elem(&1.key, 2)) == Enum.take(expected, 5)

      next = Search.run(query, ctx, %{cursor: %{first: 5, after: cursor}})

      if length(expected) == 10 do
        # 第二页已凑齐五条，但剩余候选仍可能命中，不能把预算耗尽当作末页。
        assert {:error, :budget_exceeded} = next
      else
        assert {:ok, %{entries: hits}} = next
        assert Enum.map(hits, &elem(&1.key, 2)) == Enum.slice(expected, 5, 5)
      end
    else
      assert {:error, :budget_exceeded} = result
      assert counts["rows"] == ctx.candidate_limit
    end

    IO.inspect(
      {length(expected), location, elem(result, 0), counts["sql-count"], counts["rows"],
       counts["query-us"], evidence.elapsedUs},
      label: "S1 request"
    )
  end

  defp assert_scan(mode, location, expected, allowed, limit) do
    {result, evidence} =
      SqlCapture.capture("s1", "SearchS1Candidates", fn ->
        {:ok, scan(nil, allowed, [], 0, limit)}
      end)

    assert {:ok, {ids, scanned}} = result
    assert Enum.take(ids, limit) == Enum.take(expected, limit)
    assert evidence.status == "collected"
    counts = SqlCapture.counts(evidence.queries)
    last = Enum.at(expected, limit - 1, 10_000)
    assert scanned == ceil(last / 100) * 100
    assert counts["sql-count"] == div(scanned, 100)
    assert counts["rows"] == scanned

    IO.inspect(
      {mode, length(expected), location, counts["sql-count"], counts["rows"], counts["query-us"],
       evidence.elapsedUs},
      label: "S1 candidates"
    )
  end

  defp scan(_, _, hits, scanned, limit) when scanned == 10_000 or length(hits) >= limit do
    {Enum.reverse(hits), scanned}
  end

  defp scan(position, allowed, hits, scanned, limit) do
    rows = Engine.fetch("固定候选", ["a"], position, 100)
    assert length(rows) == 100
    ids = Enum.map(rows, &elem(&1, 3))
    assert ids == Enum.to_list((scanned + 1)..(scanned + 100))
    accepted = Enum.filter(ids, &MapSet.member?(allowed, &1))
    scan(List.last(rows), allowed, Enum.reverse(accepted, hits), scanned + length(rows), limit)
  end

  defp sample(label, run) do
    {{:ok, result}, evidence} = SqlCapture.capture("s1", label, run)
    assert evidence.status == "collected"
    counts = SqlCapture.counts(evidence.queries)

    IO.inspect(
      {label, counts["sql-count"], counts["rows"], counts["query-us"], evidence.elapsedUs},
      label: "S1 sample"
    )

    result
  end

  defp keys(rows) do
    Enum.map(rows, fn {_, type, thread, id, binding, _} -> {type, thread, id, binding} end)
  end

  defp percentile(timings, percentile) do
    Enum.at(Enum.sort(timings), ceil(length(timings) * percentile / 100) - 1)
  end
end
