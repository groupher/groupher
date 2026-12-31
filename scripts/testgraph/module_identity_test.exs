Code.require_file("module_identity.exs", __DIR__)
ExUnit.start()

defmodule TestGraph.ModuleIdentityTest do
  use ExUnit.Case
  alias TestGraph.ModuleIdentity, as: M
  defp parse(text), do: Code.string_to_quoted!(text)
  defp env, do: %{module: "A.Full", aliases: %{}, imports: []}

  test "完整模块、词法别名和嵌套模块不混淆" do
    forms =
      M.forms(
        parse("""
        defmodule Root.One do
          alias Actual.Service, as: S
          def one, do: S.run()
          defmodule Nested do
            alias Elsewhere.Service, as: S
            def two, do: S.run()
          end
          def three, do: S.run()
        end
        defmodule Other.One do
          def four, do: __MODULE__.run()
        end
        """)
      )

    defs =
      for {{:def, _, [head, body]}, e} <- forms,
          into: %{},
          do: {elem(head, 0), {e, M.calls(body, e)}}

    assert {_, [{"Actual.Service", :run, 0}]} = defs.one
    assert {%{module: "Root.One.Nested"}, [{"Elsewhere.Service", :run, 0}]} = defs.two
    assert {_, [{"Actual.Service", :run, 0}]} = defs.three
    assert {%{module: "Other.One"}, [{"Other.One", :run, 0}]} = defs.four
  end

  test "批量 alias、Elixir 根名和 __MODULE__ 后缀" do
    forms =
      M.forms(
        parse("""
        defmodule App do
          alias Foo.{One, Two}
          def run, do: {One.a(), Two.b(), Elixir.Foo.One.c(), __MODULE__.Nested.d()}
        end
        """)
      )

    {_, e} = List.last(forms)
    assert M.resolve(parse("One"), e) == "Foo.One"
    assert M.resolve(parse("Two"), e) == "Foo.Two"
    calls = M.calls(elem(List.last(forms), 0), e)
    assert {"Foo.One", :a, 0} in calls
    assert {"Foo.Two", :b, 0} in calls
    assert {"App.Nested", :d, 0} in calls
    assert M.resolve(parse("module"), e) == nil
  end

  test "默认参数、守卫、无参 head 和元数不合并" do
    assert M.heads(parse(~S"run(a, b \\ 1) when is_atom(a)"), env()) == [
             {"A.Full", :run, 1},
             {"A.Full", :run, 2}
           ]

    assert M.heads(parse("run"), env()) == [{"A.Full", :run, 0}]
    calls = M.calls(parse("{Foo.run(), Foo.run(1), run(2)}"), env())
    assert {"Foo", :run, 0} in calls
    assert {"Foo", :run, 1} in calls
    assert {"A.Full", :run, 1} in calls
  end

  test "管道、捕获、本地、动态调用" do
    calls =
      M.calls(
        parse("""
        x |> Foo.bar(1) |> baz()
        &Foo.cap/2
        &local/1
        mod.dynamic(1)
        fun.(1, 2)
        apply(mod, name, args)
        """),
        env()
      )

    for item <- [
          {"Foo", :bar, 2},
          {"A.Full", :baz, 1},
          {"Foo", :cap, 2},
          {"A.Full", :local, 1},
          {:dynamic, :dynamic, 1},
          {:dynamic, :__call__, 2},
          {:dynamic, :apply, :unknown}
        ] do
      assert item in calls
    end

    refute {"Foo", :bar, 1} in calls
    refute {"A.Full", :baz, 0} in calls
  end

  test "函数局部 alias 与 import 不泄漏" do
    calls =
      M.calls(
        parse("""
        alias Foo.Real, as: R
        R.run()
        import Something
        local()
        """),
        env()
      )

    assert {"Foo.Real", :run, 0} in calls
    assert {:dynamic, :local, 0} in calls
    assert M.resolve(parse("R"), env()) == "R"
  end

  test "顶层 callback behaviour 和 object 原样保留" do
    forms =
      M.forms(
        parse("""
        defmodule Sample do
          @behaviour Full.Behaviour
          @callback work(term()) :: term()
          defdelegate run(x), to: Full.Target
          object :sample do
            field :one, :string
          end
        end
        """)
      )

    assert length(forms) == 4
    assert Enum.all?(forms, fn {_, e} -> e.module == "Sample" end)
  end

  test "接收者调用、默认参数和守卫保留正向边" do
    calls =
      M.calls(
        parse(
          ~S"def run(a \\ Defaults.value()) when Guards.allowed(a), do: Factory.make().go(a)"
        ),
        env()
      )

    assert {"Defaults", :value, 0} in calls
    assert {"Guards", :allowed, 1} in calls
    assert {"Factory", :make, 0} in calls
    assert {:dynamic, :go, 1} in calls
  end

  test "嵌套模块建立后续词法 alias" do
    forms =
      M.forms(
        parse(
          "defmodule Outer do; defmodule Child do; def a(), do: :ok; end; def use_child(), do: Child.a(); end"
        )
      )

    {form, e} = List.last(forms)
    assert {"Outer.Child", :a, 0} in M.calls(form, e)
  end
end
