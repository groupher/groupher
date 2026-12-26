defmodule GroupherServer.Search.ExecutionTest do
  use ExUnit.Case, async: true

  alias GroupherServer.{Pagi, Search}
  alias Search.Ctx
  alias Helper.ORM.Pagi.{Config, Page}

  defmodule Engine do
    def version, do: {:ranking_v1, Process.get(:rebuild, 1)}

    def fetch(query, ctx, position, size) do
      send(self(), {:fetch, query, ctx.anchor, position, size})

      case Process.get(:engine, :ok) do
        :ok ->
          rows = Process.get(:rows, [1, 2, 3, 4]) |> Enum.drop_while(&(&1 <= (position || 0)))
          candidates = Enum.take(rows, size) |> Enum.map(&%{key: &1, revision: 1, position: &1})
          {:ok, %{candidates: candidates, exhausted: length(rows) <= size}}

        error ->
          {:error, error}
      end
    end
  end

  defmodule Provider do
    @behaviour GroupherServer.Search.Provider
    @fields %{
      type: %{type: :enum, values: [:article, :comment], ops: [:eq, :in], nullable: false},
      thread: %{
        type: :enum,
        values: [:post, :blog, :doc, :changelog],
        ops: [:eq, :in],
        nullable: false
      },
      author: %{
        type: :reference,
        value_type: :integer,
        ops: [:eq, :in],
        nullable: false,
        me: true
      },
      title: %{type: :text, nullable: false, ops: [:prefix, :contains]},
      upvotes: %{type: :integer, nullable: false, ops: [:eq, :gte]}
    }
    def search_resources do
      base = %{
        fields: @fields,
        default_sort: {:id, :desc},
        sorts: [id: :desc, upvotes: :desc],
        suggest: true
      }

      [
        Map.merge(base, %{
          resource: :artiment,
          index: true,
          engine: Engine,
          dimensions: [:type, :thread]
        }),
        Map.merge(base, %{resource: :user, fields: Map.take(@fields, [:author, :title])}),
        Map.merge(base, %{
          resource: :log,
          audit: true,
          suggest: false,
          fields: %{},
          modes: [:cursor]
        })
      ]
    end

    def search_capabilities(ctx) do
      send(self(), {:discover, ctx.actor})
      combos = Process.get(:combos, [{"a", :doc}, {"b", :post}, {"c", :changelog}])

      scopes =
        for {community, thread} <- combos, type <- Process.get(:types, [:article]) do
          fields = %{
            type: [:eq, :in],
            thread: [:eq, :in],
            title: [:prefix],
            author: [:eq, :in],
            upvotes: [:eq, :gte]
          }

          fields = if type == :comment, do: Map.drop(fields, [:upvotes, :title]), else: fields

          %{
            community: community,
            selectors: %{type: type, thread: thread},
            fields: fields,
            sorts: if(type == :comment, do: [id: :desc], else: [id: :desc, upvotes: :desc])
          }
        end

      users =
        Enum.map(scopes, &%{&1 | selectors: %{}, fields: Map.take(&1.fields, [:author, :title])})

      logs =
        if ctx.actor == 1, do: Enum.map(scopes, &%{&1 | selectors: %{}, fields: %{}}), else: []

      {:ok, %{artiment: scopes, user: users, log: logs}}
    end

    def search(_, _, []), do: {:ok, []}

    def search(query, ctx, candidates) when is_list(candidates) do
      send(self(), {:confirm, query, ctx.anchor, candidates})

      hits =
        for candidate <- candidates,
            candidate.key not in Process.get(:hidden, []),
            do: %{key: candidate.key}

      {:ok, Enum.reverse(hits)}
    end

    def search(query, _ctx, pagi) do
      send(self(), {:direct, query, pagi})

      case pagi do
        %Pagi.Params.Cursor{} ->
          {:ok,
           %Page.Cursor{
             entries: [],
             start_cursor: nil,
             end_cursor: nil,
             has_previous_page: false,
             has_next_page: false
           }}

        _ ->
          {:ok,
           %Page.Offset{
             entries: [],
             page: 1,
             size: 20,
             total_count: 0,
             total_pages: 0,
             has_previous_page: false,
             has_next_page: false
           }}
      end
    end

    def suggest(query, _ctx) do
      send(self(), {:suggest, query})
      Process.get(:users, {:ok, [%{key: 10}]})
    end

    def audit_denied(_, reason) do
      send(self(), {:audit, reason})
      {:ok, :recorded}
    end

    def scan_keys(_, _), do: {:ok, []}
    def documents(_, _), do: {:ok, []}
  end

  defmodule Incomplete do
    def search_resources, do: Provider.search_resources()
  end

  defmodule Invalid do
    def search_resources do
      [
        %{
          resource: :bad,
          fields: %{title: %{type: :text, nullable: false, ops: [:eq]}},
          sorts: [id: :desc],
          default_sort: {:id, :desc}
        }
      ]
    end
  end

  setup do
    {:ok, registry} = Search.registry([Provider])

    ctx = %Ctx{
      registry: registry,
      actor: 2,
      entry: :global,
      purpose: :global_search,
      communities: ~w(a b c)
    }

    {:ok, ctx: ctx}
  end

  defp query(resources, text \\ "docker") do
    %{"version" => 1, "text" => text, "sources" => Enum.map(resources, &%{"resource" => &1})}
  end

  defp filter(input, tree), do: put_in(input, ["sources", Access.at(0), "filter"], tree)
  defp leaf(field, value, op \\ "eq"), do: %{"field" => field, "op" => op, "value" => value}

  test "注册拒绝重复资源、非法字段和缺少回调" do
    assert {:error, :duplicate_resource} = Search.registry([Provider, Provider])
    assert {:error, :missing_callback} = Search.registry([Incomplete])
    assert {:error, :invalid_declaration} = Search.registry([Invalid])
  end

  test "NUL 和越界整数在发现或检索前整单拒绝", %{ctx: ctx} do
    input = query(["artiment", "user"])
    assert {:error, :invalid_query} = Search.suggest(%{input | "text" => "a\0b"}, ctx)
    assert {:error, :invalid_query} = Search.suggest(Map.put(input, "communities", ["a\0b"]), ctx)

    for condition <- [
          leaf("title", "a\0b", "prefix"),
          leaf("upvotes", 9_223_372_036_854_775_808),
          leaf("upvotes", -9_223_372_036_854_775_809),
          leaf("author", [1, 9_223_372_036_854_775_808], "in")
        ] do
      tree = %{"not" => %{"or" => [leaf("thread", "doc"), condition]}}
      assert {:error, :invalid_filter} = Search.suggest(filter(input, tree), ctx)
    end

    refute_received {:discover, _}
    refute_received {:fetch, _, _, _, _}
    refute_received {:suggest, _}
  end

  test "type 与 thread 独立，只有文章范围允许票数过滤", %{ctx: ctx} do
    Process.put(:types, [:article, :comment])
    input = query(["artiment"])
    doc = leaf("thread", "doc")
    votes = leaf("upvotes", 10, "gte")

    assert {:error, :invalid_filter} =
             Search.run(filter(input, %{"and" => [doc, votes]}), ctx, nil)

    assert {:error, :invalid_filter} = Search.run(filter(input, %{"not" => votes}), ctx, nil)

    assert {:error, :invalid_filter} =
             Search.run(filter(input, %{"or" => [leaf("type", "article"), votes]}), ctx, nil)

    assert {:error, :invalid_filter} = Search.run(filter(input, leaf("type", "doc")), ctx, nil)

    assert {:error, :invalid_filter} =
             Search.run(filter(input, leaf("thread", "article")), ctx, nil)

    assert {:error, :invalid_filter} =
             Search.run(filter(input, leaf("thread", "ticket")), ctx, nil)

    refute_received {:fetch, _, _, _, _}

    tree = %{"and" => [leaf("type", "article"), doc, votes]}
    assert {:ok, %Page.Cursor{}} = Search.run(filter(input, tree), ctx, nil)

    assert_received {:fetch,
                     %{scopes: [%{community: "a", selectors: %{type: :article, thread: :doc}}]},
                     _, _, _}
  end

  test "组合选择保留社区和类型配对，拒绝部分组合不支持的字段", %{ctx: ctx} do
    Process.put(:combos, [{"a", :doc}, {"a", :changelog}, {"b", :doc}, {"c", :changelog}])
    input = query(["artiment"], "") |> filter(leaf("thread", ["doc", "changelog"], "in"))
    assert {:ok, %Page.Offset{}} = Search.run(input, ctx, nil)
    assert_received {:direct, %{scopes: scopes}, nil}

    assert Enum.map(scopes, &{&1.community, &1.selectors.thread}) ==
             [{"a", :doc}, {"a", :changelog}, {"b", :doc}, {"c", :changelog}]

    tree = %{"or" => [leaf("thread", "doc"), %{"not" => leaf("title", "x", "contains")}]}
    assert {:error, :invalid_filter} = Search.run(filter(input, tree), ctx, nil)
    refute_received {:direct, _, _}
  end

  test "日志只在可信入口执行，错误模式由入口审计一次", %{ctx: ctx} do
    config = %{Config.default() | api: :cursor, default_size: 50, max_size: 50, revision: 3}
    monitor = %{ctx | entry: {:monitor, config}, actor: 1}
    input = query(["log"])
    assert {:error, :unsupported_pagination} = Search.run(input, monitor, %{offset: %{}})
    assert_received {:audit, :unsupported_pagination}
    refute_received {:audit, _}
    assert {:ok, %Page.Cursor{}} = Search.run(input, monitor, %{cursor: %{config_revision: 3}})
    assert_received {:direct, _, %Pagi.Params.Cursor{first: 50, config_revision: 3}}
    refute_received {:audit, _}
  end

  test "规范化保存定义保留 me、分组顺序和重复叶子", %{ctx: ctx} do
    me = leaf("author", %{"var" => "me"})
    input = query(["artiment", "user"], " docker ") |> filter(%{"and" => [me, me]})
    input = Map.put(input, "communities", ["b", "a", "b"])
    assert {:ok, encoded} = Search.encode(input)
    assert {:ok, decoded} = Search.decode(encoded)
    assert decoded.communities == ["a", "b"]
    assert decoded.text == "docker"
    assert {:ok, ^encoded} = Search.encode(decoded)
    assert {:error, :identity_required} = Search.suggest(decoded, %{ctx | actor: nil})
    assert {:ok, _} = Search.suggest(decoded, ctx)
    assert_received {:fetch, %{filter: {:and, [{:eq, :author, 2}, {:eq, :author, 2}]}}, _, _, _}
    assert {:ok, ^encoded} = Search.encode(decoded)
    assert {:error, :unsupported_version} = Search.decode(%{"version" => 2})
    assert {:error, :invalid_query} = Search.decode(~s({"version":1,"version":1,"sources":[]}))
  end

  test "保存定义按实际编码字节拒绝超限，成功值必须可重新解码" do
    sources =
      for id <- 1..8 do
        prefix = leaf("title_prefix", String.duplicate("x", 256), "prefix")
        %{"resource" => "source#{id}", "filter" => %{"and" => List.duplicate(prefix, 32)}}
      end

    oversized = %{"version" => 1, "sources" => sources}
    assert byte_size(Jason.encode!(oversized)) > 76 * 1024
    assert {:ok, decoded} = Search.decode(oversized)
    assert {:error, :budget_exceeded} = Search.encode(oversized)
    assert {:error, :budget_exceeded} = Search.encode(decoded)

    base = %{oversized | "sources" => Enum.take(sources, 4)}
    base = update_in(base, ["sources", Access.at(3), "filter", "and"], &Enum.take(&1, 10))
    assert {:ok, json} = Search.encode(base)
    padding = 32_768 - byte_size(json)
    assert padding in 1..256

    for extra <- [-1, 0, 1] do
      input = Map.put(base, "text", String.duplicate("x", padding + extra))
      assert {:ok, query} = Search.decode(input)

      for value <- [input, query] do
        if extra == 1 do
          assert {:error, :budget_exceeded} = Search.encode(value)
        else
          assert {:ok, encoded} = Search.encode(value)
          assert byte_size(encoded) == 32_768 + extra
          assert {:ok, ^query} = Search.decode(encoded)
        end
      end
    end
  end

  test "原始预算、空词、未知条件与外部候选均整单拒绝", %{ctx: ctx} do
    input = query(["artiment"])

    for op <- ["contains", "prefix"], value <- ["", "  ", "\t\n"] do
      assert {:error, :invalid_filter} =
               Search.run(filter(input, %{"not" => leaf("title", value, op)}), ctx, nil)
    end

    for tree <- [
          %{"and" => []},
          %{"not" => leaf("unknown", 1)},
          %{"not" => leaf("title", "x", "contains")}
        ] do
      assert {:error, :invalid_filter} = Search.run(filter(input, tree), ctx, nil)
    end

    for tree <- [
          leaf("thread", List.duplicate("doc", 33), "in"),
          %{"and" => List.duplicate(leaf("thread", "doc"), 33)},
          Enum.reduce(1..8, leaf("thread", "doc"), fn _, child -> %{"not" => child} end)
        ] do
      assert {:error, :budget_exceeded} = Search.run(filter(input, tree), ctx, nil)
    end

    assert {:error, :budget_exceeded} =
             Search.run(%{input | "text" => String.duplicate("文", 86)}, ctx, nil)

    assert {:error, :invalid_query} = Search.run(Map.put(input, "candidates", []), ctx, nil)
    assert {:error, _} = Search.run(input, ctx, [])

    assert {:error, :filter_required} =
             Search.suggest(filter(query(["artiment", "user"], ""), leaf("thread", "doc")), ctx)

    refute_received {:fetch, _, _, _, _}
    refute_received {:direct, _, _}
    refute_received {:suggest, _}
  end

  test "批量发现、合法组合和执行前重验", %{ctx: ctx} do
    assert {:ok, %{artiment: scopes} = caps} = Search.capabilities(ctx)
    assert Enum.map(scopes, & &1.community) == ~w(a b c)
    refute Map.has_key?(caps, :log)
    assert_received {:discover, 2}
    refute_received {:discover, _}

    input =
      query(["artiment"], "")
      |> filter(leaf("thread", "doc"))
      |> Map.put("communities", ["a", "b"])

    assert {:ok, %Page.Offset{}} = Search.run(input, ctx, nil)
    assert_received {:direct, %{scopes: [%{community: "a"}]}, nil}

    assert {:error, :capability_unavailable} =
             Search.run(%{input | "communities" => ["b"]}, ctx, nil)

    Process.put(:combos, [{"a", :post}, {"b", :post}])
    assert {:error, :capability_unavailable} = Search.run(input, ctx, nil)
    refute_received {:direct, _, _}

    assert {:ok, %{log: _}} =
             Search.capabilities(%{ctx | actor: 1, entry: {:monitor, Config.default()}})
  end

  test "合法空范围零检索，非法分支和日志拒绝仅审计一次", %{ctx: ctx} do
    empty = Map.put(query(["artiment"]), "communities", [])
    assert {:ok, %Page.Cursor{entries: []}} = Search.run(empty, ctx, nil)
    assert {:error, :invalid_filter} = Search.run(filter(empty, leaf("missing", 1)), ctx, nil)
    assert {:error, :capability_unavailable} = Search.suggest(query(["artiment", "log"]), ctx)
    assert_received {:audit, :capability_unavailable}
    refute_received {:audit, _}
    refute_received {:fetch, _, _, _, _}
    refute_received {:confirm, _, _, _}
    refute_received {:direct, _, _}
    assert {:ok, []} = Provider.search(%{}, ctx, [])
  end

  test "直接分页保留原始输入，全文只接受 Cursor 和相关性", %{ctx: ctx} do
    input = query(["user"])
    assert {:ok, %Page.Offset{}} = Search.run(input, ctx, %{offset: %{}})
    assert_received {:direct, _, %Pagi.Params.Offset{size: 20}}
    assert {:ok, %Page.Cursor{}} = Search.run(input, ctx, %{cursor: %{}})
    assert_received {:direct, _, %Pagi.Params.Cursor{first: 20}}
    indexed = query(["artiment"])
    assert {:error, :unsupported_pagination} = Search.run(indexed, ctx, %{offset: %{}})

    assert {:error, :unsupported_sort} =
             Search.run(
               Map.put(indexed, "sort", [%{"field" => "upvotes", "direction" => "desc"}]),
               ctx,
               nil
             )

    refute_received {:fetch, _, _, _, _}
    assert {:ok, %Page.Cursor{entries: entries}} = Search.run(indexed, ctx, nil)
    assert length(entries) == 4
    assert_received {:fetch, %{sort: [relevance: :desc]}, _, nil, 21}
  end

  test "候选乱序确认后按原序交付，预读不丢失，续页绑定上下文", %{ctx: ctx} do
    Process.put(:hidden, [2])
    input = query(["artiment"])

    assert {:ok,
            %Page.Cursor{entries: [%{key: 1}, %{key: 3}], has_next_page: true, end_cursor: cursor}} =
             Search.run(input, ctx, %{cursor: %{first: 2}})

    assert_received {:fetch, _, anchor, nil, 3}
    assert_received {:fetch, _, ^anchor, 3, 64}
    next = %{cursor: %{first: 2, after: cursor}}

    assert {:ok, %Page.Cursor{entries: [%{key: 4}], has_next_page: false}} =
             Search.run(input, ctx, next)

    assert_received {:fetch, _, ^anchor, 3, 3}
    assert {:error, :cursor_query_mismatch} = Search.run(input, %{ctx | actor: 1}, next)
    assert {:error, :cursor_query_mismatch} = Search.run(input, %{ctx | communities: ["a"]}, next)

    assert {:error, :cursor_query_mismatch} =
             Search.run(Map.put(input, "communities", []), ctx, next)

    Process.put(:rebuild, 2)
    assert {:error, :cursor_query_mismatch} = Search.run(input, ctx, next)
    refute_received {:fetch, _, _, _, _}
  end

  test "社区分页偏好变化不使全文游标失效，查询或用途变化必须重验", %{ctx: ctx} do
    config = %{Config.default() | revision: 7}
    input = query(["artiment"])
    first = %{ctx | entry: {:list, config}}

    assert {:ok, %Page.Cursor{end_cursor: cursor}} =
             Search.run(input, first, %{cursor: %{first: 2}})

    changed = %{first | entry: {:list, %{config | api: :cursor, default_size: 50, revision: 12}}}
    continuation = %{cursor: %{after: cursor}}

    assert {:ok, %Page.Cursor{entries: [%{key: 3}, %{key: 4}]}} =
             Search.run(input, changed, continuation)

    assert {:error, :cursor_query_mismatch} =
             Search.run(%{input | "text" => "other"}, changed, continuation)

    assert {:error, :cursor_query_mismatch} =
             Search.run(input, %{changed | purpose: :mention}, continuation)
  end

  test "建议独立限量和错误隔离，保留全部空组及全部失败", %{ctx: ctx} do
    input = query(["artiment", "user"])
    Process.put(:users, {:error, :timeout})

    assert {:ok,
            [
              %{resource: :artiment, hits: [%{key: 1}]},
              %{resource: :user, error: :source_unavailable}
            ]} =
             Search.suggest(input, %{ctx | suggest_limit: 1})

    assert_received {:fetch, _, _, nil, 1}
    refute_received {:fetch, _, _, _, _}
    Process.put(:engine, :timeout)

    assert {:ok, [%{error: :source_unavailable}, %{error: :source_unavailable}]} =
             Search.suggest(input, ctx)

    assert {:ok, [%{error: :budget_exceeded}, %{error: :budget_exceeded}]} =
             Search.suggest(input, %{ctx | deadline: System.monotonic_time(:millisecond)})

    Process.put(:engine, :ok)
    Process.put(:rows, [])
    Process.put(:users, {:ok, []})
    assert {:ok, [%{hits: []}, %{hits: []}]} = Search.suggest(input, ctx)
    refute_received {:confirm, _, _, []}
  end

  test "预算不足无法证明下一页时拒绝，禁止外部调用", %{ctx: ctx} do
    Process.put(:hidden, [1, 2, 3])

    assert {:error, :budget_exceeded} =
             Search.run(query(["artiment"]), %{ctx | candidate_limit: 3}, %{cursor: %{first: 2}})

    assert_received {:fetch, _, _, nil, 3}
    refute_received {:fetch, _, _, _, _}
  end

  test "稀疏候选有界补取，500 条最多六次，预算用尽不返回空页", %{ctx: ctx} do
    Process.put(:rows, Enum.to_list(1..600))
    Process.put(:hidden, Enum.to_list(1..500))

    assert {:error, :budget_exceeded} =
             Search.run(query(["artiment"]), ctx, %{cursor: %{first: 5}})

    for {position, size} <- [{nil, 6}, {6, 64}, {70, 128}, {198, 128}, {326, 128}, {454, 46}] do
      assert_received {:fetch, _, _, ^position, ^size}
    end

    refute_received {:fetch, _, _, _, _}
  end

  test "补批超出预读目标时从最后交付项续取，末页不丢命中", %{ctx: ctx} do
    Process.put(:rows, Enum.to_list(1..12))
    Process.put(:hidden, [1, 2, 3, 4, 5, 6])
    input = query(["artiment"])

    assert {:ok, %Page.Cursor{entries: first, has_next_page: true, end_cursor: cursor}} =
             Search.run(input, ctx, %{cursor: %{first: 5}})

    assert Enum.map(first, & &1.key) == [7, 8, 9, 10, 11]
    assert_received {:fetch, _, _, nil, 6}
    assert_received {:fetch, _, _, 6, 64}

    assert {:ok, %Page.Cursor{entries: [%{key: 12}], has_next_page: false}} =
             Search.run(input, ctx, %{cursor: %{first: 5, after: cursor}})

    assert_received {:fetch, _, _, 11, 6}
    refute_received {:fetch, _, _, _, _}
  end

  test "建议仅补足组限量，补批后不探测下一页", %{ctx: ctx} do
    Process.put(:rows, Enum.to_list(1..100))
    Process.put(:hidden, [1, 2])

    assert {:ok, [%{hits: [%{key: 3}, %{key: 4}]}]} =
             Search.suggest(query(["artiment"]), %{ctx | suggest_limit: 2})

    assert_received {:fetch, _, _, nil, 2}
    assert_received {:fetch, _, _, 2, 64}
    refute_received {:fetch, _, _, _, _}
  end
end
