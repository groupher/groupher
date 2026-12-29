defmodule GroupherServer.Test.CMS.Communities.SubsPostBoundaryModelTest do
  @moduledoc """
  S1.2 独立归因模型。输入为合成事实，不调用生产匹配器或数据库。
  """
  use ExUnit.Case, async: true

  @second ~U[2026-12-26 12:00:00Z]
  @scope %{
    scope_type: :binding,
    scope_ref: 101,
    community: :x,
    target_type: :post,
    target_ref: :post_a
  }
  @scope_fields Map.keys(@scope)
  @rule %{
    community: :x,
    recipient: :bob,
    subscription_id: :s1,
    condition: :c1,
    period: :a1,
    start: 1,
    channels: %{inbox: {:i1, 1}, email: {:e1, 1}},
    frequency: :instant,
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
  defp qualifies?(rule, occurrence, channel, current_scope) do
    with true <- rule.community == occurrence.community,
         true <- occurrence.scope_type == :binding,
         true <- is_integer(occurrence.scope_ref) and occurrence.scope_ref > 0,
         true <- is_map(current_scope) and Map.get(current_scope, :visible, true),
         true <- Map.take(current_scope, @scope_fields) == Map.take(occurrence, @scope_fields),
         true <- rule.period != nil and rule.start <= occurrence.boundary,
         true <- rule.authorization != :unknown,
         true <- rule.authorization == occurrence.authorization,
         {generation, start} <- Map.get(rule.channels, channel) do
      generation != nil and start <= occurrence.boundary
    else
      _ -> false
    end
  end

  defp notice(occurrence, rule, mention, current_scope) do
    reasons =
      if qualifies?(rule, occurrence, :inbox, current_scope) do
        [{:subscription, rule.subscription_id, rule.condition}]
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
    refute qualifies?(@rule, occurrence(1, %{scope_ref: nil}), :inbox, @scope)
    refute qualifies?(@rule, occurrence(1, %{scope_ref: 0}), :inbox, @scope)
    refute qualifies?(@rule, occurrence(1, %{scope_type: :unknown}), :inbox, @scope)
  end

  test "同秒反序提交按边界裁决，直接角色独立" do
    a = {:commit, {:publish, :p1}}
    b = {:commit, {:rule, @rule}}
    %{events: [before_rule], rule: rule} = committed([a, b])
    %{events: [after_rule], rule: ^rule} = committed([b, a])
    assert before_rule.occurred_at == after_rule.occurred_at

    assert {{:bob, :binding, 101, :publication, :p1}, [{:mention, :r1}]} =
             notice(before_rule, @rule, :r1, @scope)

    assert {{:bob, :binding, 101, :publication, :p1},
            [{:mention, :r1}, {:subscription, :s1, :c1}]} =
             notice(after_rule, @rule, :r1, @scope)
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

    assert qualifies?(current, fact, :inbox, @scope)
  end

  test "暂停、恢复、重订和改选不借新代次补旧事实" do
    paused = %{@rule | period: nil}
    resumed = %{@rule | period: :a2, start: 3}
    restarted = %{resumed | subscription_id: :s2, condition: :c2, start: 4}
    reselected = %{resumed | condition: :c3, start: 5}
    refute qualifies?(paused, occurrence(1), :inbox, @scope)

    for old <- [occurrence(1), occurrence(2)] do
      refute qualifies?(resumed, old, :inbox, @scope)
    end

    assert qualifies?(resumed, occurrence(3), :inbox, @scope)
    refute qualifies?(restarted, occurrence(3), :inbox, @scope)
    assert qualifies?(restarted, occurrence(4), :inbox, @scope)
    refute qualifies?(reselected, occurrence(4), :inbox, @scope)
    assert qualifies?(reselected, occurrence(5), :inbox, @scope)
  end

  defp email_schedule(rule, occurrence, current_scope) do
    if qualifies?(rule, occurrence, :email, current_scope) do
      {generation, _start} = rule.channels.email

      key =
        {rule.subscription_id, rule.condition, occurrence.scope_type, occurrence.scope_ref,
         occurrence.occurrence_type, occurrence.occurrence_ref}

      %{key: key, generation: generation, frequency: rule.frequency}
    end
  end

  test "邮件关开与站内独立，改频只重排同一原资格" do
    old = occurrence(1)
    closed = %{@rule | channels: %{inbox: {:i1, 1}}}
    reopened = %{closed | channels: %{inbox: {:i1, 1}, email: {:e2, 3}}}
    refute qualifies?(closed, old, :email, @scope)
    refute qualifies?(reopened, old, :email, @scope)
    assert qualifies?(reopened, old, :inbox, @scope)
    assert qualifies?(reopened, occurrence(3), :email, @scope)
    instant = email_schedule(@rule, old, @scope)
    assert %{frequency: :instant, generation: :e1} = instant
    weekly = email_schedule(%{@rule | frequency: :weekly}, old, @scope)
    assert weekly == %{instant | frequency: :weekly}
    refute email_schedule(%{reopened | frequency: :weekly}, old, @scope)

    assert %{frequency: :weekly, generation: :e2} =
             email_schedule(%{reopened | frequency: :weekly}, occurrence(3), @scope)
  end

  test "私有实例退出再加入不承接旧资格，缺证不放行" do
    original = occurrence(1, %{authorization: :m1})
    assert qualifies?(%{@rule | authorization: :m1}, original, :inbox, @scope)
    refute qualifies?(%{@rule | authorization: :m2}, original, :inbox, @scope)
    refute qualifies?(%{@rule | authorization: :unknown}, original, :inbox, @scope)

    refute qualifies?(
             %{@rule | authorization: :unknown},
             %{original | authorization: :unknown},
             :inbox,
             @scope
           )
  end

  test "同一物理行迁出再回迁，旧资格终止，新编辑只按新实例判断" do
    original = occurrence(1)
    moved = %{@scope | scope_ref: 102, community: :y}
    returned = %{@scope | scope_ref: 103}
    assert qualifies?(@rule, original, :inbox, @scope)
    refute qualifies?(@rule, original, :inbox, moved)
    refute qualifies?(@rule, original, :inbox, returned)
    refute qualifies?(@rule, original, :inbox, nil)

    # 回迁时只改变实例，旧发生、社区、条件和渠道仍相同。
    {old_key, reasons} = notice(original, @rule, nil, @scope)
    assert reasons == [{:subscription, :s1, :c1}]
    assert {^old_key, []} = notice(original, @rule, nil, returned)
    {other_key, _} = notice(%{original | scope_ref: 103}, @rule, nil, returned)
    refute old_key == other_key

    edited = occurrence(3, %{scope_ref: 103, occurrence_type: :edit, occurrence_ref: :edit_2})
    assert qualifies?(@rule, edited, :inbox, returned)
    refute qualifies?(@rule, edited, :inbox, @scope)
    {new_key, ^reasons} = notice(edited, @rule, nil, returned)
    assert MapSet.delete(MapSet.new([old_key, new_key]), old_key) == MapSet.new([new_key])
  end

  test "合并终止源资格，目标隐藏后恢复沿用原命中" do
    source = occurrence(1)
    target = occurrence(1, %{scope_ref: 102, community: :y, occurrence_ref: :p2})
    target_scope = %{@scope | community: :y, scope_ref: 102}
    target_rule = %{@rule | community: :y, subscription_id: :s2, condition: :c2}
    assert qualifies?(@rule, source, :inbox, @scope)
    assert {:matched, history} = claim_topic(%{}, target_rule, target, target_scope)

    # 合并后只有目标实例仍有效，源和目标的原依据独立。
    refute qualifies?(@rule, source, :inbox, target_scope)
    assert {:ineligible, ^history} = claim_topic(history, @rule, source, target_scope)
    assert qualifies?(target_rule, target, :inbox, target_scope)
    hidden = Map.put(target_scope, :visible, false)
    refute qualifies?(target_rule, target, :inbox, hidden)
    assert {:suspended, ^history} = claim_topic(history, target_rule, target, hidden)

    restored = Map.put(hidden, :visible, true)
    assert qualifies?(target_rule, target, :inbox, restored)
    assert {:duplicate, ^history} = claim_topic(history, target_rule, target, restored)
    assert Map.values(history) == [:p2]

    assert {:ineligible, ^history} =
             claim_topic(history, target_rule, target, %{target_scope | scope_ref: 103})
  end

  # 编辑须先核对前序归属。仅当来源已证明编辑本身首次有效时才取该编辑。
  defp claim_topic(matches, rule, occurrence, current_scope, evidence \\ :unknown) do
    key =
      {rule.condition, occurrence.scope_type, occurrence.scope_ref, occurrence.target_type,
       occurrence.target_ref}

    trigger = first_trigger(occurrence, evidence)

    cond do
      current_scope == Map.put(Map.take(occurrence, @scope_fields), :visible, false) ->
        {:suspended, matches}

      not qualifies?(rule, occurrence, :inbox, current_scope) ->
        {:ineligible, matches}

      Map.has_key?(matches, key) ->
        {:duplicate, matches}

      trigger == :pending ->
        {:pending, matches}

      qualifies?(rule, trigger, :inbox, current_scope) ->
        {:matched, Map.put(matches, key, trigger.occurrence_ref)}

      true ->
        {:ineligible, matches}
    end
  end

  defp first_trigger(_occurrence, {:equivalent, prior}), do: prior
  defp first_trigger(occurrence, :first_eligible), do: occurrence
  defp first_trigger(%{occurrence_type: :publication} = occurrence, :unknown), do: occurrence
  defp first_trigger(_, _), do: :pending

  test "编辑先到时缺证待查，已证等价归原发生，首次有效编辑可独立认领" do
    first = occurrence(1)
    edit = occurrence(3, %{occurrence_type: :edit, occurrence_ref: :edit_2})
    assert {:pending, %{}} = claim_topic(%{}, @rule, edit, @scope)
    assert {:matched, history} = claim_topic(%{}, @rule, edit, @scope, {:equivalent, first})
    assert Map.values(history) == [:p1]
    assert {:duplicate, ^history} = claim_topic(history, @rule, first, @scope)

    later_rule = %{@rule | start: 2}
    assert {:ineligible, %{}} = claim_topic(%{}, later_rule, first, @scope)
    assert {:ineligible, %{}} = claim_topic(%{}, later_rule, edit, @scope, {:equivalent, first})
    assert {:matched, edited} = claim_topic(%{}, later_rule, edit, @scope, :first_eligible)
    assert Map.values(edited) == [:edit_2]
  end

  test "暂停恢复保留话题首次命中，重建条件才允许重新认领" do
    first = occurrence(1)
    edit = occurrence(3, %{occurrence_type: :edit, occurrence_ref: :edit_2})
    paused = %{@rule | period: nil}
    resumed = %{@rule | period: :a2, start: 3}
    assert {:matched, history} = claim_topic(%{}, @rule, first, @scope)
    assert {:ineligible, ^history} = claim_topic(history, paused, edit, @scope)
    assert {:ineligible, ^history} = claim_topic(history, resumed, first, @scope)
    assert qualifies?(resumed, edit, :inbox, @scope)
    assert {:duplicate, ^history} = claim_topic(history, resumed, edit, @scope)
    assert Map.values(history) == [:p1]

    unseen = occurrence(3, %{target_ref: :post_b, occurrence_ref: :pb, scope_ref: 102})
    other_scope = %{@scope | target_ref: :post_b, scope_ref: 102}
    assert {:matched, both} = claim_topic(history, resumed, unseen, other_scope)
    assert map_size(both) == 2
    assert {:ineligible, ^both} = claim_topic(both, %{resumed | period: nil}, edit, @scope)

    rebuilt = %{resumed | condition: :c2, period: :a3, start: 4}
    assert {:ineligible, ^both} = claim_topic(both, rebuilt, edit, @scope)
    next_edit = %{edit | occurrence_ref: :edit_3, boundary: 4}
    assert {:matched, updated} = claim_topic(both, rebuilt, next_edit, @scope, :first_eligible)
    assert map_size(updated) == 3
    assert {:duplicate, ^updated} = claim_topic(updated, rebuilt, next_edit, @scope)
  end

  test "两目标各自认领，恢复沿用原发生" do
    a = occurrence(1, %{occurrence_ref: :pa})
    b = occurrence(1, %{occurrence_ref: :pb, target_ref: :post_b, scope_ref: 102})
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
    {key_a, _} = notice(a, @rule, :r1, @scope)
    {key_b, _} = notice(b, @rule, :r2, %{@scope | target_ref: :post_b, scope_ref: 102})
    refute key_a == key_b
    assert notice(restored, @rule, :r1, @scope) == notice(a, @rule, :r1, @scope)
    {same_key, other_reasons} = notice(a, %{@rule | condition: :c2}, :r1, @scope)
    assert same_key == key_a
    assert {:subscription, :s1, :c2} in other_reasons
    refute qualifies?(%{@rule | start: 2}, restored, :inbox, @scope)
    refute qualifies?(%{@rule | community: :y}, restored, :inbox, @scope)
  end
end

defmodule GroupherServer.Test.CMS.Communities.SubsPostSourceTest do
  @moduledoc """
  核对现役 CMS 迁移时的物理行与连续绑定实例。
  """
  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Articles.{BindingInstances, BindingPersist}
  alias CMS.Model.ArticleBinding

  test "跨社区迁出再迁回可能复用同一物理绑定行" do
    {source, post, _, owner} = mock_article(:post)
    {:ok, destination} = mock_community(owner)
    original = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: source.id)

    assert {:ok, first} = active_instance(original)

    moves = [{source, destination}, {destination, source}]

    final =
      Enum.reduce(moves, first, fn {from, to}, previous ->
        assert {:ok, _} =
                 Repo.transact_result(fn ->
                   BindingPersist.move(post, from, to, Ecto.UUID.generate())
                 end)

        current = Repo.get!(ArticleBinding, original.id)
        assert current.community_id == to.id
        refute Repo.get_by(ArticleBinding, article_id: post.id, community_id: from.id)
        assert {:ok, instance} = active_instance(current)
        assert instance.id != previous.id
        assert instance.community_ref == to.ref
        assert {:ok, closed} = BindingInstances.history(previous.id)
        assert closed.close_reason == :move
        instance
      end)

    assert final.id != first.id
    assert final.physical_binding_id == first.physical_binding_id
  end

  defp active_instance(binding) do
    Repo.transact_result(fn ->
      with {:ok, [instance]} <- BindingInstances.resolve_active_scopes_in_transaction([binding]) do
        {:ok, instance}
      end
    end)
  end
end
