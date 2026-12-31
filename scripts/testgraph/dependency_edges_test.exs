ExUnit.start()
Code.require_file("module_identity.exs", __DIR__)
Code.require_file("dependency_edges.exs", __DIR__)

defmodule TestGraph.DependencyEdgesTest do
  use ExUnit.Case, async: true
  alias TestGraph.{DependencyEdges, ModuleIdentity}

  defp edges(source) do
    source
    |> Code.string_to_quoted!()
    |> ModuleIdentity.forms()
    |> Enum.flat_map(fn {form, env} -> DependencyEdges.edges(form, env) end)
  end

  test "结构体构造和函数头模式均形成完整模块边，名称不绑定业务样本" do
    found = edges(~S"""
    defmodule Sample.Router do
      alias Alpha.State, as: State
      def build, do: %State{count: 0}
      def accept(%State{} = state), do: state
    end
    """)

    assert {{"Sample.Router", :build, 0}, {"Alpha.State", :__struct__, 0}, :struct} in found
    assert {{"Sample.Router", :accept, 1}, {"Alpha.State", :__struct__, 0}, :struct} in found
    refute Enum.any?(found, fn {_, {module, _, _}, :struct} -> module == "State" end)
  end

  test "结构体重命名的新旧边分别保留，不能把短名不同模块合并" do
    source = fn name ->
      "defmodule Demo do\n alias First.#{name}, as: State\n def take(%State{}), do: :ok\nend"
    end

    assert {{"Demo", :take, 1}, {"First.Old", :__struct__, 0}, :struct} in edges(source.("Old"))
    assert {{"Demo", :take, 1}, {"First.New", :__struct__, 0}, :struct} in edges(source.("New"))
    refute {{"Demo", :take, 1}, {"Second.New", :__struct__, 0}, :struct} in edges(source.("New"))
  end

  test "defdelegate 保留 as、默认参数各元数和完整目标" do
    found = edges(~S"""
    defmodule Facade do
      alias Deep.Target, as: Target
      defdelegate dispatch(value, opts \\ []), to: Target, as: :perform
    end
    """)

    assert {{"Facade", :dispatch, 1}, {"Deep.Target", :perform, 1}, :delegate} in found
    assert {{"Facade", :dispatch, 2}, {"Deep.Target", :perform, 2}, :delegate} in found
    refute {{"Facade", :dispatch, 2}, {"Deep.Target", :dispatch, 2}, :delegate} in found
  end

  test "struct API、跨模块调用、动态入口保留正向或未知线索" do
    found = edges(~S"""
    defmodule Entry do
      alias Deep.Model
      def make, do: struct!(Model, [])
      def run(handler, value), do: handler.execute(value)
      def forward(value), do: Deep.Service.execute(value)
    end
    """)

    assert {{"Entry", :make, 0}, {"Deep.Model", :__struct__, 0}, :struct} in found
    assert {{"Entry", :forward, 1}, {"Deep.Service", :execute, 1}, :call} in found
    assert Enum.any?(found, fn {from, to, _} -> from == {"Entry", :run, 2} and elem(to, 0) == :dynamic end)
  end

  test "测试或模块顶层模式采用文件级源，不伪造测试函数" do
    found = edges(~S"""
    defmodule ModelTest do
      alias Deep.Model
      test "pattern" do
        assert %Model{} = read()
      end
    end
    """)

    assert {{"ModelTest", :__module__, 0}, {"Deep.Model", :__struct__, 0}, :struct} in found
  end
  test "动态结构体保持未知，同名业务 struct 函数不能伪装成 Kernel" do
    found = edges(~S"""
    defmodule Entry do
      def make(module), do: struct(module, [])
      def other, do: Business.Builder.struct(Deep.Model, [])
    end
    """)

    assert {{"Entry", :make, 1}, {:dynamic, :__struct__, 0}, :struct} in found
    refute Enum.any?(found, fn {source, _, kind} -> source == {"Entry", :other, 0} and kind == :struct end)
  end

  test "guard 和默认参数调用保留跨模块依赖，__MODULE__ 结构体保持身份" do
    found = edges(~S"""
    defmodule Entry do
      def take(value \\ Factory.seed()) when Guard.valid(value), do: %__MODULE__{}
    end
    """)

    assert {{"Entry", :take, 0}, {"Factory", :seed, 0}, :call} in found
    assert {{"Entry", :take, 1}, {"Guard", :valid, 1}, :call} in found
    assert {{"Entry", :take, 1}, {"Entry", :__struct__, 0}, :struct} in found
  end

end
