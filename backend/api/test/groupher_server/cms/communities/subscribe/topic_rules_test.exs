defmodule GroupherServer.Test.Subs.TopicRulesTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Subs
  alias Subs.TopicRules

  @rule %{
    community: "site",
    scope: 7,
    recipient: 10,
    condition: 11,
    period: 1,
    start: 1,
    inbox_start: 1,
    authorization: :eligible,
    field_status: :available
  }

  defp fact(revision, changes \\ %{}) do
    Map.merge(
      %{
        revision: revision,
        boundary: revision,
        community: "site",
        scope: 7,
        recipient: 10,
        condition: 11,
        target: :post_a,
        period: 1,
        author: 20,
        occurrence: {:change, revision},
        occurred_at: DateTime.add(~U[2026-12-27 12:00:00Z], revision, :second),
        outcome: :matched,
        authorization: :eligible,
        coverage: :verified,
        trigger?: true
      },
      changes
    )
  end

  defp query(filter) do
    %{
      "version" => 1,
      "communities" => ["site"],
      "sources" => [%{"resource" => "artiment", "filter" => filter}]
    }
  end

  test "同快照撤标再加不继承首发，标签触发未交接时待查" do
    row = %{
      recipient_id: 10,
      condition_start: 1,
      channel_start: 1,
      topic_query: query(%{"field" => "tag", "op" => "eq", "value" => "news"})
    }

    tags = [%{"id" => 1, "slug" => "news"}]

    proof = fn values ->
      digest = :crypto.hash(:sha256, :erlang.term_to_binary(values, [:deterministic]))
      %{tag_digest: Base.encode16(digest, case: :lower)}
    end

    first = %{
      row: %{actor_id: 20, private_boundary: nil, rule_boundary: 1, tags: tags},
      version: %{revision: 1}
    }

    removed = %{
      row: %{actor_id: 20, private_boundary: nil, rule_boundary: 2, tags: []},
      version: nil
    }

    restored = %{
      row: %{actor_id: 20, private_boundary: nil, rule_boundary: 3, tags: tags},
      version: nil
    }

    hit = {:matched, proof.([[1, "news"]])}

    assert {:ok, ^first} = Subs.TopicTagHistory.decide(row, [first], hit)

    assert {:ok, :skip} =
             Subs.TopicTagHistory.decide(row, [first, removed], {:not_matched, proof.([])})

    assert {:ok, :pending} = Subs.TopicTagHistory.decide(row, [first, removed, restored], hit)
    assert {:ok, :pending} = Subs.TopicTagHistory.decide(row, [first, removed], hit)
    assert {:ok, :pending} = Subs.TopicTagHistory.decide(row, [first], {:matched, proof.([])})
    assert {:ok, :pending} = Subs.TopicTagHistory.decide(row, [], hit)

    edited = %{first | version: %{revision: 2}}
    assert {:ok, ^first} = Subs.TopicTagHistory.decide(row, [first, edited], hit)
    assert {:ok, ^edited} = Subs.TopicTagHistory.decide(row, [first, removed, edited], hit)
  end

  test "绑定唯一社区、直接字段及预算，只接受 AND 与单叶条件" do
    tag = %{"field" => "tag", "op" => "eq", "value" => "news"}
    title = %{"field" => "title", "op" => "prefix", "value" => "Release"}
    input = query(%{"and" => [tag, title]})
    assert {:ok, encoded} = TopicRules.validate(input, "site", 10)
    assert {:ok, ^encoded} = TopicRules.validate(encoded, "site", 10)
    assert {:error, :invalid_match_context} = TopicRules.validate(input, "site", nil)
    assert {:error, :unsupported_match_condition} = TopicRules.validate(input, "other", 10)

    for scope <- [[], ["site", "other"], ["other"]] do
      assert {:error, :unsupported_match_condition} =
               TopicRules.validate(%{input | "communities" => scope}, "site", 10)
    end

    assert {:error, :unsupported_match_condition} =
             TopicRules.validate(Map.delete(input, "communities"), "site", 10)

    for filter <- [
          %{"or" => [tag, title]},
          %{"not" => tag},
          %{"and" => [tag, %{"not" => title}]},
          %{"and" => []},
          %{"or" => []},
          %{"not" => %{}},
          %{tag | "field" => "upvotes"},
          %{tag | "value" => %{"var" => "me"}}
        ] do
      assert {:error, _} = TopicRules.validate(query(filter), "site", 10)
    end

    assert {:error, :budget_exceeded} =
             TopicRules.validate(query(%{"and" => List.duplicate(tag, 33)}), "site", 10)
  end

  test "输入预算在字节、深度和 in 边界内生效" do
    tag = %{"field" => "tag", "op" => "eq", "value" => "news"}
    member = %{tag | "op" => "in", "value" => Enum.map(1..32, &to_string/1)}
    assert {:ok, _} = TopicRules.validate(query(member), "site", 10)

    assert {:error, :budget_exceeded} =
             TopicRules.validate(
               query(%{member | "value" => ["extra" | member["value"]]}),
               "site",
               10
             )

    text = %{"field" => "title", "op" => "prefix", "value" => String.duplicate("a", 256)}
    assert {:ok, _} = TopicRules.validate(query(text), "site", 10)

    assert {:error, :budget_exceeded} =
             TopicRules.validate(query(%{text | "value" => text["value"] <> "b"}), "site", 10)

    nested = Enum.reduce(1..7, tag, fn _, child -> %{"and" => [child]} end)
    assert {:ok, _} = TopicRules.validate(query(nested), "site", 10)

    assert {:error, :budget_exceeded} =
             TopicRules.validate(query(%{"and" => [nested]}), "site", 10)

    assert {:error, :budget_exceeded} =
             TopicRules.validate(String.duplicate(" ", 32_769), "site", 10)
  end

  test "暂停占用额度，结束释放，同一用户其他社区与其他用户隔离" do
    current = %{community: "site", recipient: 10, ended_at_boundary: nil, paused: false}
    rules = for id <- 1..19, do: Map.put(current, :id, id)
    paused = %{current | paused: true}
    assert TopicRules.room?(rules, "site", 10)
    refute TopicRules.room?([paused | rules], "site", 10)
    assert TopicRules.room?([%{paused | ended_at_boundary: 5} | rules], "site", 10)
    assert TopicRules.room?([%{paused | community: "other"} | rules], "site", 10)
    assert TopicRules.room?([%{paused | recipient: 11} | rules], "site", 10)
  end

  test "超过单批上限只推进已交接游标，重领和上界之外的新增不会丢项" do
    rows = for id <- 1..67, do: %{id: id * 2}
    assert {:ok, %{items: a, next: 64} = first} = TopicRules.page(rows, 0, 132)
    assert {:ok, ^first} = TopicRules.page(rows, 0, 132)
    assert {:ok, %{items: b, next: 128}} = TopicRules.page(rows, first.next, 132)
    assert {:ok, %{items: c, next: nil}} = TopicRules.page(rows, 128, 132)
    assert a ++ b ++ c == Enum.take(rows, 66)
    assert {:ok, %{items: [%{id: 134}], next: nil}} = TopicRules.page(rows, 132, 134)
    assert {:ok, %{items: [], next: nil}} = TopicRules.page(rows, 132, 132)
  end

  test "同一目标多个条件各自认领，同次发生合并展示，另一个目标独立" do
    first = fact(1)
    second = %{first | condition: 12}
    other = %{first | target: :post_b}

    assert {:ok, a} = TopicRules.decide(@rule, first, [first])
    assert {:ok, b} = TopicRules.decide(%{@rule | condition: 12}, second, [second])
    assert {:ok, c} = TopicRules.decide(@rule, other, [other])
    assert {:ok, grouped} = TopicRules.group([a, b, c, a])
    assert map_size(grouped) == 2
    assert grouped[a.display] == [{11, 7, :post_a}, {12, 7, :post_a}]
    assert grouped[c.display] == [{11, 7, :post_b}]
    assert {:error, :conflicting_first_claim} = TopicRules.group([a, %{a | anchor: nil}])
  end

  test "按当前证明选择最早合格触发，先归因再核对原渠道" do
    p1 = fact(1)
    p2 = fact(2)
    p3 = fact(3, %{trigger?: false})
    assert {:ok, first} = TopicRules.decide(@rule, p3, [p3, p2, p1, p2])
    assert first.anchor == p1.occurred_at
    assert {:ok, :skip} = TopicRules.decide(%{@rule | inbox_start: 2}, p3, [p1, p2, p3])

    assert {:ok, second} = TopicRules.decide(%{@rule | start: 2}, p3, [p1, p2, p3])
    assert second.anchor == p2.occurred_at
    assert first.identity == second.identity

    assert {:ok, :skip} =
             TopicRules.decide(%{@rule | start: 3}, p3, [p1, p2, p3])

    gap = %{p2 | outcome: :not_matched}
    assert {:ok, :skip} = TopicRules.decide(@rule, gap, [p1, gap])
    assert {:ok, :skip} = TopicRules.decide(@rule, p3, [p1, gap, p3])
    p4 = fact(4)
    assert {:ok, recovered} = TopicRules.decide(@rule, p4, [p4, p3, gap, p1])
    assert recovered.anchor == p4.occurred_at
    assert recovered.identity == first.identity
    assert {:ok, :pending} = TopicRules.decide(@rule, p4, [p1, p3, p4])
    assert {:ok, :pending} = TopicRules.decide(@rule, p4, [p1, p2, p3])
  end

  test "编辑首次命中沿连续后缀归属，索引迟到和版本缺失保持待查" do
    row = %{
      recipient_id: 10,
      topic_query: query(%{"field" => "title", "op" => "contains", "value" => "Docker"}),
      condition_id: 11,
      active_period: 1,
      condition_start: 1,
      channel_start: 1
    }

    versions =
      for n <- 1..3 do
        current = fact(n)

        source = %{
          community_ref: current.community,
          scope_ref: current.scope,
          target_ref: current.target,
          author_id: current.author,
          rule_boundary: current.boundary,
          occurrence_ref: current.occurrence,
          occurred_at: current.occurred_at
        }

        %{revision: n, fact: source}
      end

    [a, b, c] = versions
    first = {a, :not_matched, :verified}
    second = {b, :matched, :verified}
    third = {c, :matched, :verified}
    assert {:ok, %{anchor: anchor}} = Subs.TopicHistory.decide(row, [first, second, third])
    assert anchor == b.fact.occurred_at
    assert {:ok, :pending} = Subs.TopicHistory.decide(row, [first, third])

    assert {:ok, :pending} =
             Subs.TopicHistory.decide(row, [first, {b, :not_ready, :unverified}, third])

    assert {:ok, :skip} =
             Subs.TopicHistory.decide(row, [first, second, {c, :not_matched, :verified}])

    assert {:ok, :skip} =
             Subs.TopicHistory.decide(%{row | channel_start: 3}, [first, second, third])
  end

  test "撤权、换绑和下线终止，未知或迟到输入保留待核实" do
    current = fact(1)

    for rule <- [%{@rule | authorization: :revoked}, %{@rule | field_status: :retired}] do
      assert {:ok, :terminated} = TopicRules.decide(rule, current, [current])
    end

    assert {:ok, :terminated} = TopicRules.decide(@rule, %{current | scope: 8}, [current])
    assert {:ok, :skip} = TopicRules.decide(@rule, %{current | author: 10}, [current])

    for status <- [:temporarily_unavailable, :unknown, :not_admitted] do
      assert {:ok, :pending} =
               TopicRules.decide(%{@rule | field_status: status}, current, [current])
    end

    for outcome <- [:not_ready, :superseded, :inaccessible] do
      assert {:ok, :pending} = TopicRules.decide(@rule, %{current | outcome: outcome}, [current])
    end

    assert {:ok, :pending} = TopicRules.decide(@rule, %{current | coverage: :unknown}, [current])
    assert {:ok, :pending} = TopicRules.decide(@rule, current, [%{current | recipient: 12}])
    assert {:ok, :skip} = TopicRules.decide(%{@rule | period: 2}, current, [current])
  end
end
