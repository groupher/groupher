Code.require_file("trace.exs", __DIR__)
ExUnit.start(autorun: false, seed: 42, max_cases: 8, exclude: [:excluded])

defmodule ResolverPrecision.Fixture do
  def resolve(_, _, _), do: {:ok, private()}
  defp private, do: 1
  def hit, do: :ok
  def setup, do: :ok
  def shared, do: :ok
end

alias ResolverPrecision.Fixture
{:ok, _} = Agent.start(fn -> nil end, name: Fixture)
stop = ResolverPrecision.Trace.start([Fixture])
Fixture.hit()

defmodule ResolverPrecision.First do
  use ExUnit.Case, async: true
  alias ResolverPrecision.Fixture

  setup_all do
    Fixture.shared()
    :ok
  end

  setup do
    Fixture.setup()
    :ok
  end

  test "direct and child" do
    Fixture.resolve(nil, nil, nil)
    Task.async(fn -> Fixture.hit() end) |> Task.await()
    for _ <- 1..16, do: Agent.get(Fixture, fn _ -> Fixture.hit() end)
  end

  test "GraphQL" do
    res = struct(Absinthe.Resolution, state: :unresolved, arguments: %{})
    assert %{value: 1} = Absinthe.Resolution.call(res, {Fixture, :resolve})
  end

  @tag :skip
  test "skipped", do: Fixture.hit()

  @tag :excluded
  test "excluded", do: Fixture.hit()
end

defmodule ResolverPrecision.Second do
  use ExUnit.Case, async: true
  alias ResolverPrecision.Fixture

  test "other request" do
    for _ <- 1..16, do: Agent.get(Fixture, fn _ -> Fixture.hit() end)
  end
end

defmodule ResolverPrecision.Late do
  use ExUnit.Case, async: false
  alias ResolverPrecision.Fixture

  test "spawn" do
    pid =
      spawn(fn ->
        receive do
          {:go, caller} ->
            Fixture.hit()
            send(caller, :done)
        end
      end)

    Process.register(pid, :late)
  end

  test "release" do
    if Process.whereis(:late) do
      send(:late, {:go, self()})
      assert_receive :done
    end
  end
end

# 用例可以临时切换整个 BEAM 的工作目录，身份必须仍以采集启动位置为准。
expected_file = Path.relative_to_cwd(__ENV__.file)
{result, report} = File.cd!(__DIR__, fn -> {ExUnit.run(), stop.()} end)
true = Enum.all?(report.tests, &(&1.file == expected_file))
42 = report.call_count
35 = report.counters["ResolverPrecision.Fixture.hit/0"]
1 = report.counters["ResolverPrecision.Fixture.shared/0"]
2 = report.counters["ResolverPrecision.Fixture.private/0"]
2 = report.counters["ResolverPrecision.Fixture.setup/0"]
0 = result.failures

rows =
  ResolverPrecision.Trace.jsonl(report)
  |> String.split("\n", trim: true)
  |> Enum.map(&JSON.decode!/1)

7 = length(rows)
2 = Enum.count(rows, &(&1["calls"] == [] and &1["status"] != "passed"))

for row <- rows, row["module"] == "ResolverPrecision.First" and row["status"] == "passed" do
  false = "ResolverPrecision.Fixture.shared/0" in row["calls"]
  true = "ResolverPrecision.Fixture.private/0" in row["calls"]
end

for test <- report.tests, test.name in ["test direct and child", "test other request"] do
  16 =
    Enum.sum_by(report.ambiguous_calls, fn hit ->
      if hit.kind == :service and hit.origin.name == test.name, do: hit.count, else: 0
    end)

  false = Enum.any?(test.calls, &(&1.kind == :service))
end

2 = report.unattributed
true = Enum.any?(report.tests, fn test -> Enum.any?(test.calls, &(&1.route == :graphql)) end)
direct = Enum.find(report.tests, &(&1.name == "test direct and child"))
34 = report.ambiguous
true = Enum.any?(report.ambiguous_calls, &(&1.kind == :child and &1.function == :hit))
false = Enum.any?(direct.calls, &(&1.kind == :child))
true = Enum.any?(direct.calls, &(&1.phase == :setup and &1.function == :setup))

true = Enum.any?(report.ambiguous_calls, &(&1.phase == :setup_all))

true = Enum.all?(report.unknown, &(&1.function == :hit))
id = Map.take(direct, [:file, :module, :name])
pid = self()

events = [
  {{1, 0}, pid, {ExUnit.Runner, :exec_test_setup, 2}, {id, nil}},
  {{2, 0}, pid, :spawn, :child},
  {{3, 0}, :child, {Fixture, :hit, 0}, nil},
  {{4, 0}, pid, :exit, nil},
  {{5, 0}, :child, {Fixture, :hit, 0}, nil},
  {{6, 0}, :runner, {ExUnit.EventManager, :test_finished, 2}, {id, nil}}
]

inventory = %{Fixture => [hit: 0]}
replayed = ResolverPrecision.Trace.replay(Enum.reverse(events), inventory)
%{tests: [%{calls: []}], ambiguous: 1, unattributed: 1} = replayed

# A 创建 worker，B 在 A 仍活跃时发来异步请求。采集事件无法区分 A 或 B 发送。
other = %{id | file: "test/b_test.exs", name: "test B"}

overlap = [
  {{1, 0}, :a, {ExUnit.Runner, :exec_test_setup, 2}, {id, nil}},
  {{2, 0}, :a, :spawn, :worker},
  {{3, 0}, :b, {ExUnit.Runner, :exec_test_setup, 2}, {other, nil}},
  {{4, 0}, :worker, {Fixture, :hit, 0}, nil},
  {{5, 0}, :b, :exit, nil},
  {{6, 0}, :a, :exit, nil},
  {{7, 0}, :runner, {ExUnit.EventManager, :test_finished, 2}, {id, nil}},
  {{8, 0}, :runner, {ExUnit.EventManager, :test_finished, 2}, {other, nil}}
]

blocked = ResolverPrecision.Trace.replay(overlap, inventory)
%{ambiguous: 1, unattributed: 0, call_count: 1, ambiguous_calls: [%{origin: ^id}]} = blocked
true = Enum.all?(blocked.tests, &(&1.calls == []))
true = Enum.all?(blocked.tests, &(&1.status == :passed))
^blocked = ResolverPrecision.Trace.replay(Enum.reverse(overlap), inventory)
IO.puts("trace checks passed")
