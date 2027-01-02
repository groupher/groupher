Code.require_file("consumers.exs", __DIR__)
ExUnit.start()

defmodule TestGraph.ConsumersTest do
  use ExUnit.Case, async: true

  @fixture ~S"""
  defmodule Origin do
    def read(value), do: {:ok, value}
    defp hidden(value), do: value
  end
  defmodule Handler do
    @callback fetch(term()) :: term()
  end
  defmodule Adapter do
    @behaviour Handler
    def fetch(value), do: Origin.read(value)
  end
  defmodule Flow do
    def dispatch(provider, value), do: provider.fetch(value)
  end
  defmodule Entrance do
    defdelegate public(provider, value), to: Flow, as: :dispatch
  end
  defmodule Resolver do
    def show(_, arg, _), do: Entrance.public(Adapter, arg)
  end
  defmodule Schema do
    field :team_recent_summary, :summary do
      resolve(&Resolver.show/3)
    end
  end
  """

  @tag :tmp_dir
  test "回调、委托、字段和插值在没有直接调用的测试里仍能被发现", %{tmp_dir: tmp} do
    src = Path.join(tmp, "src.ex")
    test = Path.join(tmp, "new_name_test.exs")
    other = Path.join(tmp, "unrelated_test.exs")
    File.write!(src, @fixture)
    File.write!(test, ~S|run("{#{prefix}RecentSummary{id}}")|)
    File.write!(other, ~S|run("unrelated RecentSummary")|)
    result = TestGraph.Consumers.analyze([src, test, other], "Origin")
    assert Map.keys(result.consumers) == [test]
    assert [path] = result.consumers[test]

    assert path == [
             "team_recent_summary",
             "Resolver.show/3",
             "Entrance.public/2",
             "Flow.dispatch/2",
             "*.fetch/1",
             "Adapter.fetch/1",
             "Origin.read/1"
           ]

    assert result.feedbackOnly and result.requiresFull and not result.verified
    File.write!(src, String.replace(@fixture, "@behaviour Handler", ""))
    missing = TestGraph.Consumers.analyze([src, test], "Origin")
    assert missing.consumers == %{}
    assert missing.requiresFull and not missing.verified
  end

  @tag :tmp_dir
  test "未加载目标或解析损坏时拒绝生成推断", %{tmp_dir: tmp} do
    assert_raise RuntimeError, fn -> TestGraph.Consumers.analyze([], "Missing") end
    src = Path.join(tmp, "bad.ex")
    File.write!(src, "defmodule Broken do")
    assert_raise TokenMissingError, fn -> TestGraph.Consumers.analyze([src], "Broken") end
  end

  @tag :tmp_dir
  test "类型声明不会把无关函数和同名模块拉入调用链", %{tmp_dir: tmp} do
    src = Path.join(tmp, "src.ex")

    File.write!(src, """
    defmodule Alpha.Query do
      def read(x), do: x
    end
    defmodule Bridge do
      alias Alpha.Query
      @spec read(term()) :: term()
      def read(x), do: Query.read(x)
      def leave(x), do: x
    end
    """)

    hit = Path.join(tmp, "hit_test.exs")
    other = Path.join(tmp, "other_test.exs")
    File.write!(hit, "defmodule HitTest do; Bridge.read(1); end")
    File.write!(other, "defmodule OtherTest do; Bridge.leave(1); Beta.Query.read(1); end")
    result = TestGraph.Consumers.analyze([src, hit, other], "Alpha.Query")
    assert Map.keys(result.consumers) == [hit]
  end

  @tag :tmp_dir
  test "指定函数根保留同模块间接边和捕获函数引用，不被模块最短路径遮蔽", %{tmp_dir: tmp} do
    src = Path.join(tmp, "src.ex")
    hit = Path.join(tmp, "hit_test.exs")

    File.write!(src, """
    defmodule Cost do
      def size(x), do: x
      def calculate(x), do: size(x)
    end
    defmodule Bridge do
      def callback(), do: &Cost.calculate/1
    end
    """)

    File.write!(hit, "defmodule HitTest do; Bridge.callback(); end")
    result = TestGraph.Consumers.analyze([src, hit], "Cost.size/1")
    assert result.consumers[hit] == [["Bridge.callback/0", "Cost.calculate/1", "Cost.size/1"]]
    absent = TestGraph.Consumers.analyze([src, hit], "Cost.missing/1")
    assert absent.consumers == %{}
    assert absent.rootStatus == "signature-absent"
    assert absent.roots == []
    assert absent.requiresFull and not absent.verified
  end

  @tag :tmp_dir
  test "声明式默认参数只为已实现完整元数建立包装根及实际调用边", %{tmp_dir: tmp} do
    src = Path.join(tmp, "src.ex")
    hit = Path.join(tmp, "hit_test.exs")
    missing = Path.join(tmp, "missing_test.exs")
    multiple = Path.join(tmp, "multiple_test.exs")

    File.write!(src, ~S"""
    defmodule Defaults do
      def value(), do: []
    end
    defmodule Cost do
      def calculate(value, options \\ Defaults.value())
      def calculate(value, options) when is_list(options), do: value
      def ghost(value, options \\ Defaults.value())
      def other(value)
      def other(value, options), do: {value, options}
      def multiple(value, first \\ Defaults.value(), second \\ [])
      def multiple(value, first, second), do: {value, first, second}
    end
    defmodule Bridge do
      def callback(), do: &Cost.calculate/1
    end
    """)

    File.write!(hit, "defmodule HitTest do; Bridge.callback(); end")
    File.write!(missing, "defmodule MissingTest do; Cost.ghost(1); Cost.other(1); end")
    File.write!(multiple, "defmodule MultipleTest do; Cost.multiple(1, []); end")
    files = [src, hit, missing, multiple]
    body = TestGraph.Consumers.analyze(files, "Cost.calculate/2")
    assert body.consumers[hit] == [["Bridge.callback/0", "Cost.calculate/1", "Cost.calculate/2"]]
    assert body.edgeKinds.default_argument == 1
    wrapper = TestGraph.Consumers.analyze(files, "Cost.calculate/1")
    assert wrapper.rootStatus == "present"
    assert Map.keys(wrapper.consumers) == [hit]
    defaults = TestGraph.Consumers.analyze(files, "Defaults.value/0")

    assert defaults.consumers[hit] == [
             ["Bridge.callback/0", "Cost.calculate/1", "Defaults.value/0"]
           ]

    refute Map.has_key?(defaults.consumers, missing)
    # multiple/2 只会省略第二个默认值；并集仍会纳入第一个默认值的依赖。
    assert defaults.consumers[multiple] == [["Cost.multiple/2", "Defaults.value/0"]]

    for target <- ["Cost.ghost/1", "Cost.ghost/2", "Cost.other/1"] do
      absent = TestGraph.Consumers.analyze(files, target)
      assert absent.rootStatus == "signature-absent"
      assert absent.consumers == %{}
    end
  end

  @tag :tmp_dir
  test "带实现的默认参数也连接低元数调用与完整实现", %{tmp_dir: tmp} do
    src = Path.join(tmp, "src.ex")
    hit = Path.join(tmp, "hit_test.exs")

    File.write!(src, ~S"""
    defmodule Cost do
      def calculate(value, options \\ []), do: {value, options}
    end
    """)

    File.write!(hit, "defmodule HitTest do; Cost.calculate(1); end")
    result = TestGraph.Consumers.analyze([src, hit], "Cost.calculate/2")
    assert result.consumers[hit] == [["Cost.calculate/1", "Cost.calculate/2"]]
  end
end
