defmodule GroupherServer.Search.PaginationTest do
  use ExUnit.Case, async: true

  alias GroupherServer.{ErrorCat, Pagi, Search}
  alias Pagi.Params
  alias Helper.ORM.Pagi.Config

  @a %{Config.default() | default_size: 20, max_size: 40, revision: 7}
  @b %{Config.default() | api: :cursor, default_size: 50, max_size: 60, revision: 12}
  @monitor %{Config.default() | api: :cursor, default_size: 50, max_size: 50, revision: 3}

  test "全局入口省略、单选、多选及授权收缩均独立于社区列表偏好" do
    lists = %{a: @a, b: @b}

    for {requested, allowed, expected} <- [
          {nil, [:a, :b], [@a, @b]},
          {[:b], [:a, :b], [@b]},
          {[:a, :b], [:a, :b], [@a, @b]},
          {[:a, :b], [:b], [@b]}
        ] do
      # 范围夹具只模拟已完成的授权，入口由服务端独立传入。
      scope = Enum.filter(requested || allowed, &(&1 in allowed))
      assert Enum.map(scope, &Map.fetch!(lists, &1)) == expected

      assert {:ok, %{config: nil, params: %Params.Offset{size: 20, config_revision: nil}}} =
               Search.prepare_pagination(:global, %{offset: %{}})

      assert {:ok, %{config: %{max_size: 100}, params: %Params.Cursor{first: 20}}} =
               Search.prepare_pagination(:index, nil)
    end
  end

  test "平台入口与社区列表配置独立，直接查询保留 nil" do
    assert {:ok, %{params: nil, config: nil}} = Search.prepare_pagination(:global, nil)
    assert {:ok, %{params: nil, config: nil}} = Search.prepare_pagination({:list, nil}, nil)
    assert {:ok, %{params: nil, config: @a}} = Search.prepare_pagination({:list, @a}, nil)
    assert {:ok, %{params: nil, config: @b}} = Search.prepare_pagination({:list, @b}, nil)

    assert {:ok, %{params: %Params.Offset{size: 20, config_revision: nil}, config: nil}} =
             Search.prepare_pagination(:global, %{offset: %{}})

    assert {:ok, %{params: %Params.Cursor{first: 20, config_revision: nil}, config: nil}} =
             Search.prepare_pagination(:global, %{cursor: %{}})

    assert {:ok, %{params: params, config: nil}} =
             Search.prepare_pagination({:list, nil}, %{offset: %{config_revision: 0}})

    assert {:error, %ErrorCat.Error{reason: :invalid_config_context}} =
             Pagi.validate(params, Config.default(), false)

    assert {:ok, %{params: %Params.Offset{size: 20, config_revision: 7}, config: @a}} =
             Search.prepare_pagination({:list, @a}, %{offset: %{config_revision: 7}})

    assert {:ok, %{params: %Params.Cursor{first: 50, config_revision: 12}, config: @b}} =
             Search.prepare_pagination({:list, @b}, %{cursor: %{config_revision: 12}})
  end

  test "领域直接查询保留原始 revision，交由 Pagi 最终校验" do
    assert {:ok, %{params: params, config: config}} =
             Search.prepare_pagination({:monitor, @monitor}, %{cursor: %{config_revision: 3}})

    assert config == @monitor
    assert {:ok, %Params.Cursor{first: 50}} = Pagi.validate(params, config, true)

    for {input, reason} <- [
          {%{}, :invalid_config_context},
          {%{config_revision: 7}, :config_mismatch},
          {%{first: 51, config_revision: 3}, :size_out_of_range}
        ] do
      assert {:ok, %{params: params}} =
               Search.prepare_pagination({:monitor, @monitor}, %{cursor: input})

      assert {:error, %ErrorCat.Error{reason: ^reason}} = Pagi.validate(params, config, true)
    end
  end

  test "索引首屏内部 revision 0 不进入续页输入" do
    assert {:ok, %{params: %Params.Cursor{first: 20, config_revision: 0}, config: config}} =
             Search.prepare_pagination(:index, nil)

    assert config == %{Config.default() | api: :cursor}

    assert {:ok, %{params: %Params.Cursor{after: "next", first: 20, config_revision: nil}}} =
             Search.prepare_pagination(:index, %{cursor: %{after: "next"}})

    assert {:error, %ErrorCat.Error{reason: :invalid_config_context}} =
             Search.prepare_pagination(:index, %{cursor: %{after: "next", config_revision: 0}})

    assert {:error, :unsupported_pagination} = Search.prepare_pagination(:index, %{offset: %{}})
    assert {:ok, _} = Search.prepare_pagination(:index, %{cursor: %{first: 100}})

    assert {:error, %ErrorCat.Error{reason: :size_out_of_range}} =
             Search.prepare_pagination(:index, %{cursor: %{first: 101}})
  end

  test "拒绝候选注入、混合分页和 suggest 分页" do
    assert {:ok, :unpaged} = Search.prepare_pagination(:suggest, nil)

    for entry <- [:global, :index, :suggest, {:list, @a}, {:monitor, @monitor}],
        input <- [[], [%{id: 1}], %{offset: %{}, cursor: %{}}, %{cursor: %{candidates: []}}] do
      assert {:error, %ErrorCat.Error{reason: :invalid_config_context}} =
               Search.prepare_pagination(entry, input)
    end

    assert {:error, _} = Search.prepare_pagination(:suggest, %{cursor: %{}})
    assert {:error, _} = Search.prepare_pagination({:list, %{@a | max_size: 101}}, nil)
  end
end
