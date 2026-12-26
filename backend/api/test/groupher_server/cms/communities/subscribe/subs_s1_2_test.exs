defmodule GroupherServer.Test.CMS.Communities.SubsPostBoundaryModelTest do
  @moduledoc """
  S1.2 独立归因模型。输入为合成事实，不调用生产匹配器或数据库。
  """
  use ExUnit.Case, async: true

  @second ~U[2026-12-26 12:00:00Z]
  @rule %{
    community: :x,
    recipient: :bob,
    relation: :s1,
    condition: :c1,
    period: :a1,
    start: 1,
    channels: %{inbox: {:i1, 1}, email: {:e1, 1}},
    authorization: :public
  }

  defp occurrence(boundary, attrs \\ %{}) do
    Map.merge(
      %{
        occurrence_type: :publication,
        occurrence_ref: :p1,
        target_type: :post,
        target_ref: :post_a,
        scope_type: :binding,
        scope_ref: 101,
        community: :x,
        boundary: boundary,
        occurred_at: @second,
        authorization: :public
      },
      attrs
    )
  end

  # 输入为提交后的权威事实，时间只作锚点。任何未证必需身份都不能放行。
  defp qualifies?(rule, occurrence, channel) do
    with true <- rule.community == occurrence.community,
         true <- occurrence.scope_type == :binding,
         true <- is_integer(occurrence.scope_ref) and occurrence.scope_ref > 0,
         true <- rule.period != nil and rule.start <= occurrence.boundary,
         true <- rule.authorization != :unknown,
         true <- rule.authorization == occurrence.authorization,
         {generation, start} <- Map.get(rule.channels, channel) do
      generation != nil and start <= occurrence.boundary
    else
      _ -> false
    end
  end

  defp notice(occurrence, rule, mention) do
    reasons =
      if qualifies?(rule, occurrence, :inbox) do
        [{:subscription, rule.relation, rule.condition}]
      else
        []
      end

    reasons = if mention, do: [{:mention, mention} | reasons], else: reasons

    {{rule.recipient, occurrence.scope_type, occurrence.scope_ref, occurrence.occurrence_type,
      occurrence.occurrence_ref}, reasons}
  end

  # 只按提交顺序投影，调用方排列代表先后，未提交的阶段不改变可见状态。
  defp committed(steps) do
    Enum.reduce(steps, %{boundary: 0, rule: nil, events: []}, fn
      {:rollback, _}, state ->
        state

      {:commit, {:rule, rule}}, state ->
        boundary = state.boundary + 1
        %{state | boundary: boundary, rule: %{rule | start: boundary}}

      {:commit, {:publish, id}}, state ->
        fact = occurrence(state.boundary, %{occurrence_ref: id})
        %{state | events: [fact | state.events]}
    end)
  end

  test "未证原范围不落订阅资格" do
    refute qualifies?(@rule, occurrence(1, %{scope_ref: nil}), :inbox)
    refute qualifies?(@rule, occurrence(1, %{scope_ref: 0}), :inbox)
    refute qualifies?(@rule, occurrence(1, %{scope_type: :unknown}), :inbox)
  end

  test "同秒反序提交按边界裁决，直接角色独立" do
    a = {:commit, {:publish, :p1}}
    b = {:commit, {:rule, @rule}}
    %{events: [before_rule], rule: rule} = committed([a, b])
    %{events: [after_rule], rule: ^rule} = committed([b, a])
    assert before_rule.occurred_at == after_rule.occurred_at

    assert {{:bob, :binding, 101, :publication, :p1}, [{:mention, :r1}]} =
             notice(before_rule, @rule, :r1)

    assert {{:bob, :binding, 101, :publication, :p1},
            [{:mention, :r1}, {:subscription, :s1, :c1}]} =
             notice(after_rule, @rule, :r1)
  end

  test "发布回滚无事实，规则回滚保留旧区间" do
    rule = {:rule, @rule}
    removed = {:rule, %{@rule | period: nil}}
    publish = {:publish, :p1}
    assert %{boundary: 1, events: []} = committed([{:commit, rule}, {:rollback, publish}])

    assert %{boundary: 0, rule: nil, events: [%{boundary: 0}]} =
             committed([{:rollback, rule}, {:commit, publish}])

    %{boundary: 1, rule: current, events: [fact]} =
      committed([{:commit, rule}, {:rollback, removed}, {:commit, publish}])

    assert qualifies?(current, fact, :inbox)
  end

  test "暂停、恢复、重订和改选不借新代次补旧事实" do
    paused = %{@rule | period: nil}
    resumed = %{@rule | period: :a2, start: 3}
    restarted = %{resumed | relation: :s2, condition: :c2, start: 4}
    reselected = %{resumed | condition: :c3, start: 5}
    refute qualifies?(paused, occurrence(1), :inbox)

    for old <- [occurrence(1), occurrence(2)] do
      refute qualifies?(resumed, old, :inbox)
    end

    assert qualifies?(resumed, occurrence(3), :inbox)
    refute qualifies?(restarted, occurrence(3), :inbox)
    assert qualifies?(restarted, occurrence(4), :inbox)
    refute qualifies?(reselected, occurrence(4), :inbox)
    assert qualifies?(reselected, occurrence(5), :inbox)
  end

  test "邮件关开与站内独立，频率变化保留原代次" do
    old = occurrence(1)
    closed = %{@rule | channels: %{inbox: {:i1, 1}}}
    reopened = %{closed | channels: %{inbox: {:i1, 1}, email: {:e2, 3}}}
    refute qualifies?(closed, old, :email)
    refute qualifies?(reopened, old, :email)
    assert qualifies?(reopened, old, :inbox)
    assert qualifies?(reopened, occurrence(3), :email)
    assert qualifies?(Map.put(@rule, :frequency, :weekly), old, :email)
  end

  test "私有实例退出再加入不承接旧资格，缺证不放行" do
    original = occurrence(1, %{authorization: :m1})
    assert qualifies?(%{@rule | authorization: :m1}, original, :inbox)
    refute qualifies?(%{@rule | authorization: :m2}, original, :inbox)
    refute qualifies?(%{@rule | authorization: :unknown}, original, :inbox)

    refute qualifies?(
             %{@rule | authorization: :unknown},
             %{original | authorization: :unknown},
             :inbox
           )
  end

  test "同一物理绑定移出再移回，旧范围实例不可复活" do
    original = occurrence(1, %{scope_ref: 101, physical_id: 17})
    moved = %{original | scope_ref: 102, community: :y}
    returned = %{original | scope_ref: 103}
    assert original.physical_id == moved.physical_id
    assert original.physical_id == returned.physical_id
    assert original.community == returned.community

    # 移动没有新首发。原键只能在原实例仍连续时复核。
    for current <- [moved, returned] do
      refute original.scope_ref == current.scope_ref
    end

    # 针对回迁后的独立编辑，旧撤销只命中原实例。
    edited = %{returned | occurrence_type: :edit, occurrence_ref: :edit_2, boundary: 3}
    {old_key, _} = notice(original, @rule, :r1)
    {new_key, _} = notice(edited, @rule, :r2)
    pending = MapSet.new([old_key, new_key])
    assert MapSet.delete(pending, old_key) == MapSet.new([new_key])
  end

  test "原实例关闭只终止其影响键；合并沿用目标，隐藏恢复不换实例" do
    source = occurrence(1, %{scope_ref: 101})
    target = occurrence(1, %{scope_ref: 102, community: :y, occurrence_ref: :p2})
    key = fn fact -> {fact.community, fact.scope_ref, fact.target_ref} end
    previous = MapSet.new([key.(source), key.(target)])
    merged = MapSet.delete(previous, key.(source))
    assert merged == MapSet.new([key.(target)])
    hidden = Map.put(target, :visible, false)
    restored = %{hidden | visible: true}
    assert key.(restored) == key.(target)
    assert restored.occurrence_ref == target.occurrence_ref
    reattached = %{target | scope_ref: 103}
    refute MapSet.member?(merged, key.(reattached))
  end

  test "两目标各自认领，恢复沿用原发生，话题不因暂停重置" do
    a = occurrence(1, %{occurrence_ref: :pa})
    b = occurrence(1, %{occurrence_ref: :pb, target_ref: :post_b})
    restored = Map.put(a, :scan, :restore_1)
    edited = occurrence(3, %{occurrence_type: :edit, occurrence_ref: :p2})
    inputs = [a, b, restored, edited, a]

    resources =
      MapSet.new(
        inputs,
        &{@rule.condition, &1.scope_type, &1.scope_ref, &1.occurrence_type, &1.occurrence_ref}
      )

    topics =
      MapSet.new(
        inputs,
        &{@rule.condition, &1.scope_type, &1.scope_ref, &1.target_type, &1.target_ref}
      )

    assert MapSet.size(resources) == 3
    assert MapSet.size(topics) == 2
    {key_a, _} = notice(a, @rule, :r1)
    {key_b, _} = notice(b, @rule, :r2)
    refute key_a == key_b
    assert notice(restored, @rule, :r1) == notice(a, @rule, :r1)
    {same_key, other_reasons} = notice(a, %{@rule | condition: :c2}, :r1)
    assert same_key == key_a
    assert {:subscription, :s1, :c2} in other_reasons
    refute qualifies?(%{@rule | start: 2}, restored, :inbox)
    refute qualifies?(%{@rule | community: :y}, restored, :inbox)
  end
end

defmodule GroupherServer.Test.CMS.Communities.SubsPostSourceTest do
  @moduledoc """
  仅核对现役 CMS 的物理行证据。逻辑范围实例由后续来源事务提供。
  """
  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Articles.BindingPersist
  alias CMS.Model.ArticleBinding

  test "跨社区迁出再迁回可能复用同一物理绑定行" do
    {source, post, _, owner} = mock_article(:post)
    {:ok, destination} = mock_community(owner)
    original = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: source.id)

    for {from, to} <- [{source, destination}, {destination, source}] do
      assert {:ok, _} = Repo.transact(fn -> BindingPersist.move(post, from, to) end)
      assert Repo.get!(ArticleBinding, original.id).community_id == to.id
      refute Repo.get_by(ArticleBinding, article_id: post.id, community_id: from.id)
    end
  end
end
