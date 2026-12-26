defmodule GroupherServer.Test.Helper.QueryBuilder.ExpressionTest do
  @moduledoc """
  校验 Q1 内部树的合法形状和反例。预算仅为夹具值。
  不依赖应用启动、数据库、Search JSON 或领域 Schema。

      内部元组 -> Expression.validate -> 纯数据树或整单错误
  """

  use ExUnit.Case, async: true

  alias Helper.QueryBuilder.Expression

  @fields %{
    status: %{type: :enum, values: [:open, :closed], ops: [:eq, :in], nullable: false},
    author_id: %{type: :reference, value_type: :integer, ops: [:eq, :in], nullable: false},
    upvotes: %{type: :integer, ops: [:eq, :gt, :gte, :lt, :lte], nullable: false},
    published_at: %{
      type: :utc_datetime,
      ops: [:eq, :gt, :gte, :lt, :lte, :within, :is_null],
      nullable: true
    },
    title: %{type: :text, ops: [:contains, :prefix], nullable: false},
    pinned: %{type: :boolean, ops: [:eq], nullable: false}
  }

  @limits %{max_depth: 4, max_leaves: 4, max_in_values: 3, max_text_bytes: 16}
  @anchor ~U[2024-03-01 12:00:00Z]
  @vote {:gte, :upvotes, 10}

  test "滚动窗口共享 UTC 锚点，不截断微秒或越过日历下界" do
    now = ~U[2024-05-01 00:00:00.125Z]
    assert {:ok, {~U[2024-04-30 23:59:00.125Z], ^now}} = Expression.window("1m", now)
    assert {:ok, {~U[2024-04-30 00:00:00.125Z], ^now}} = Expression.window("24h", now)
    assert {:ok, {~U[2024-02-29 12:00:00Z], @anchor}} = Expression.window("1d", @anchor)
    assert {:error, :invalid_value} = Expression.window("1d", ~U[0000-01-01 00:00:00Z])
    assert {:error, :invalid_value} = Expression.window("1d", %{now | utc_offset: 3600})
    assert {:error, :invalid_value} = Expression.window(1, now)
  end

  test "嵌套逻辑和同字段区间保留顺序，不折叠重复条件" do
    tree =
      {:and,
       [
         {:or, [{:eq, :status, :open}, @vote]},
         {:not, {:is_null, :published_at}},
         {:lt, :upvotes, 20}
       ]}

    assert {:ok, ^tree} = Expression.validate(tree, @fields, @limits)

    repeated = {:and, [@vote, @vote]}
    assert {:ok, ^repeated} = Expression.validate(repeated, @fields, @limits)
  end

  test "接受声明的同型值，保留文本字面量与未展开的 UTC 窗口" do
    for tree <- [
          {:eq, :status, :open},
          {:in, :status, [:closed, :open]},
          {:eq, :author_id, 7},
          {:in, :author_id, [7, 8, 9]},
          {:eq, :pinned, false},
          {:is_null, :published_at},
          {:gte, :published_at, @anchor},
          {:within, :published_at, "1m"},
          {:within, :published_at, "24h"},
          {:within, :published_at, "7d"},
          {:contains, :title, "中%_\\文"},
          {:prefix, :title, "AbC"},
          {:in, :status, [:open, :open, :open]},
          @vote
        ] do
      assert {:ok, ^tree} = Expression.validate(tree, @fields, @limits)
    end

    for op <- [:eq, :gt, :gte, :lt, :lte],
        {field, value} <- [upvotes: 10, published_at: @anchor] do
      tree = {op, field, value}
      assert {:ok, ^tree} = Expression.validate(tree, @fields, @limits)
    end
  end

  test "错误枚举稳定，整树失败时不返回可用片段" do
    for {tree, reason} <- [
          {{:and, []}, :invalid_shape},
          {{:eq, :missing, 1}, :unknown_field},
          {{:gte, :pinned, true}, :unsupported_operation},
          {{:eq, :upvotes, "10"}, :invalid_type},
          {{:eq, :status, :unknown}, :invalid_value},
          {{:in, :status, [:open, :open, :open, :open]}, :budget_exceeded},
          {{:prefix, :title, String.duplicate("中", 6)}, :budget_exceeded}
        ] do
      assert {:error, ^reason} = Expression.validate(tree, @fields, @limits)
      assert {:error, ^reason} = Expression.validate({:or, [@vote, tree]}, @fields, @limits)
    end

    for key <- Map.keys(@limits) do
      assert {:error, :invalid_limits} =
               Expression.validate(@vote, @fields, Map.delete(@limits, key))

      assert {:error, :invalid_limits} =
               Expression.validate(@vote, @fields, Map.put(@limits, key, 0))
    end
  end

  test "跨资源白名单隔离，票数仅在声明的文章分支可用" do
    article = Map.take(@fields, [:upvotes, :published_at])
    comment = Map.take(@fields, [:published_at])
    assert {:ok, @vote} = Expression.validate(@vote, article, @limits)
    assert {:error, :unknown_field} = Expression.validate(@vote, comment, @limits)

    assert {:error, :unknown_field} =
             Expression.validate({:or, [{:is_null, :published_at}, @vote]}, comment, @limits)
  end

  test "拒绝空组合、错误元数、未知字段和无法绑定的值" do
    invalid = [
      {:and, []},
      {:or, []},
      {:not, []},
      {:not, @vote, @vote},
      {:and, [@vote | :invalid]},
      {:eq, :missing, 1},
      {:eq, "upvotes", 1},
      {:unknown, :upvotes, 1},
      {:eq, :author_id, %{var: "me"}},
      {:eq, :author_id, fn -> 7 end},
      {:eq, :author_id, {:field, :upvotes}},
      {:eq, :author_id, {:fragment, "1"}},
      %{field: "upvotes", op: "gte", value: 10}
    ]

    for tree <- invalid do
      assert {:error, _} = Expression.validate(tree, @fields, @limits)
      assert {:error, _} = Expression.validate({:or, [@vote, {:not, tree}]}, @fields, @limits)
    end
  end

  test "拒绝 PostgreSQL 无法绑定的 NUL 与超出 bigint 范围的值" do
    fields = put_in(@fields, [:author_id, :value_type], :string)
    nul = "a" <> <<0>> <> "中"

    for tree <- [
          {:contains, :title, nul},
          {:prefix, :title, nul},
          {:eq, :author_id, nul},
          {:in, :author_id, ["ok", nul]}
        ] do
      assert {:error, :invalid_value} = Expression.validate({:or, [@vote, tree]}, fields, @limits)
    end

    min = -9_223_372_036_854_775_808
    max = 9_223_372_036_854_775_807

    for tree <- [{:eq, :upvotes, min}, {:eq, :upvotes, max}, {:eq, :author_id, max}] do
      assert {:ok, ^tree} = Expression.validate(tree, @fields, @limits)
    end

    for tree <- [
          {:eq, :upvotes, min - 1},
          {:gte, :upvotes, max + 1},
          {:eq, :author_id, max + 1},
          {:in, :author_id, [1, max + 1]}
        ] do
      assert {:error, :invalid_value} = Expression.validate({:not, tree}, @fields, @limits)
    end
  end

  test "枚举、字段能力、NULL 和标量类型必须逐叶校验" do
    for tree <- [
          {:eq, :status, :unknown},
          {:in, :status, []},
          {:in, :status, [:open, "closed"]},
          {:in, :author_id, [7, nil]},
          {:in, :author_id, [7 | :invalid]},
          {:eq, :author_id, 0},
          {:eq, :author_id, -1},
          {:in, :author_id, [7, "8"]},
          {:eq, :upvotes, 1.0},
          {:eq, :upvotes, "1"},
          {:eq, :upvotes, true},
          {:eq, :published_at, nil},
          {:eq, :published_at, ~N[2024-03-01 12:00:00]},
          {:eq, :published_at, %{@anchor | utc_offset: 3600}},
          {:eq, :published_at, %{@anchor | day: 32}},
          {:eq, :published_at, %{@anchor | hour: 24}},
          {:eq, :published_at, %{@anchor | microsecond: nil}},
          {:is_null, :published_at, nil},
          {:is_null, :upvotes},
          {:in, :upvotes, [1, 2]},
          {:gt, :pinned, true},
          {:eq, :title, "abc"},
          {:within, :upvotes, "7d"},
          {:prefix, :title, 1},
          {:contains, :title, <<255>>},
          {:contains, :title, ""},
          {:prefix, :title, "  \t"}
        ] do
      assert {:error, _} = Expression.validate(tree, @fields, @limits)
    end

    limited = put_in(@fields, [:upvotes, :ops], [:eq])
    assert {:error, _} = Expression.validate(@vote, limited, @limits)
  end

  test "引用与小数遵循各自的标量类型" do
    fields =
      Map.merge(@fields, %{
        ref: %{type: :reference, value_type: :string, ops: [:eq, :in], nullable: false},
        score: %{type: :float, ops: [:gte], nullable: false}
      })

    assert {:ok, {:in, :ref, ["a", "b"]}} =
             Expression.validate({:in, :ref, ["a", "b"]}, fields, @limits)

    assert {:ok, {:gte, :score, 1.5}} = Expression.validate({:gte, :score, 1.5}, fields, @limits)
    assert {:error, :invalid_type} = Expression.validate({:gte, :score, 1}, fields, @limits)
    assert {:error, :invalid_type} = Expression.validate({:in, :ref, ["a", 1]}, fields, @limits)
    assert {:error, :invalid_value} = Expression.validate({:eq, :ref, ""}, fields, @limits)
  end

  test "UTC 滚动时间拒绝非正整数、无效单位和溢出" do
    for duration <- ["0m", "-1h", "1.5d", "1w", "1", "1d ", " 1d", "1H", "999999999999999999999d"] do
      assert {:error, _} =
               Expression.validate({:within, :published_at, duration}, @fields, @limits)
    end
  end

  test "根深度为一，重复叶子计入累计预算，集合与 UTF-8 文本分别限量" do
    depth_four = {:not, {:not, {:not, @vote}}}
    four_leaves = {:and, [{:or, [@vote, @vote]}, {:or, [@vote, @vote]}]}

    for tree <- [depth_four, four_leaves, {:prefix, :title, String.duplicate("a", 16)}] do
      assert {:ok, ^tree} = Expression.validate(tree, @fields, @limits)
    end

    for tree <- [
          {:not, depth_four},
          {:or, [four_leaves, @vote]},
          {:in, :author_id, [1, 2, 3, 4]},
          {:contains, :title, String.duplicate("中", 6)}
        ] do
      assert {:error, _} = Expression.validate(tree, @fields, @limits)
    end
  end

  test "深树和超长集合在预算边界停止" do
    deep = Enum.reduce(1..1_000, @vote, fn _, tree -> {:not, tree} end)
    many = {:in, :author_id, List.duplicate(7, 10_000)}
    assert {:error, :budget_exceeded} = Expression.validate(deep, @fields, @limits)
    assert {:error, :budget_exceeded} = Expression.validate(many, @fields, @limits)
  end

  test "票数阈值只表达过滤，不接受排序或引擎分数" do
    for tree <- [@vote, {:eq, :upvotes, 0}, {:not, @vote}] do
      assert {:ok, ^tree} = Expression.validate(tree, @fields, @limits)
    end

    for tree <- [{:sort, :upvotes, :desc}, {:gte, :relevance, 10}, {:eq, :upvotes_count, 10}] do
      assert {:error, _} = Expression.validate(tree, @fields, @limits)
    end
  end

  test "独立真值样例供 Q2 和 Search 对照，空比较先归假再取反" do
    cases = [
      {{:not, {:eq, :published_at, @anchor}}, nil, true},
      {{:not, {:is_null, :published_at}}, nil, false},
      {{:within, :published_at, "1d"}, ~U[2024-02-29 12:00:00Z], true},
      {{:within, :published_at, "1d"}, ~U[2024-02-29 11:59:59Z], false},
      {{:within, :published_at, "1d"}, @anchor, false},
      {@vote, 9, false},
      {@vote, 10, true},
      {@vote, 11, true}
    ]

    for {tree, value, expected} <- cases do
      assert {:ok, ^tree} = Expression.validate(tree, @fields, @limits)
      assert reference(tree, value) == expected
    end
  end

  defp reference({:not, tree}, value), do: not reference(tree, value)
  defp reference({:is_null, _}, value), do: is_nil(value)
  defp reference(_, nil), do: false
  defp reference({:eq, _, expected}, value), do: expected == value
  defp reference({:gte, :upvotes, minimum}, value), do: value >= minimum

  defp reference({:within, :published_at, "1d"}, value) do
    DateTime.compare(value, ~U[2024-02-29 12:00:00Z]) != :lt and
      DateTime.compare(value, @anchor) == :lt
  end
end
