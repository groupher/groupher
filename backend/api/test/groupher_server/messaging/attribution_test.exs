defmodule GroupherServer.Messaging.AttributionTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Messaging
  alias Messaging.Attribution

  @empty %{
    shape: nil,
    withdrawn: false,
    display: nil,
    read: false,
    confirmed: MapSet.new(),
    pending: false,
    email: false,
    delta: %{mention: 0, notification: 0}
  }
  @valid %{authorized: true, revoked: false, inbox: {1, 1}, email: {2, 2}}
  @mention {:mention, :r1}
  @reply {:reply, :reply1}
  @comment {:comment, :comment1}
  @sub {:subscription, :match1}
  @other {:subscription, :match2}

  # 从完整集合重算，不调用生产裁决、顺序表或计数函数。
  defp reference(reasons, history, access, accepted?) do
    roles = MapSet.new(Map.keys(reasons))
    replies = for {:reply, _} = key <- roles, do: key
    comments = for {:comment, _} = key <- roles, into: MapSet.new(), do: key
    excluded = if replies == [], do: MapSet.new(), else: comments

    live =
      for key <- MapSet.difference(roles, excluded),
          not reasons[key].revoked,
          access != :withdrawn and not history.withdrawn,
          into: MapSet.new(),
          do: key

    authorized = for key <- live, reasons[key].authorized == true, into: MapSet.new(), do: key

    enabled = fn channel ->
      for key <- live,
          {a, b} <- [reasons[key][channel]],
          a != nil,
          a == b,
          into: MapSet.new(),
          do: key
    end

    candidates = MapSet.union(enabled.(:inbox), history.confirmed)
    inbox = MapSet.intersection(candidates, authorized)

    unknown =
      for {kind, _} = key <- live,
          key in candidates,
          reasons[key].authorized == :unknown,
          do: kind

    types = MapSet.new(inbox, &elem(&1, 0))

    {kind, waiting} =
      cond do
        :mention in types -> {:mention, false}
        :mention in unknown -> {nil, true}
        :reply in types -> {:reply, false}
        :comment in types -> {:comment, false}
        :subscription in types and history.shape == :single -> {:subscription, false}
        :reply in unknown or :comment in unknown -> {nil, true}
        :subscription in types -> {:subscription, false}
        :subscription in unknown -> {nil, true}
        true -> {nil, false}
      end

    display =
      if access == :visible and kind != nil do
        case kind do
          :mention -> {:single, :mention, kind}
          :subscription -> {:single, :notification, kind}
          _ -> {history.shape || :group, :notification, kind}
        end
      end

    confirmed = if display, do: MapSet.union(history.confirmed, inbox), else: history.confirmed

    delta =
      for stream <- [:mention, :notification], into: %{} do
        count = fn row ->
          Enum.count(
            [row],
            &(&1 != nil and not history.read and match?({:single, ^stream, _}, &1))
          )
        end

        {stream, count.(display) - count.(history.display)}
      end

    %{
      history
      | display: display,
        shape: (display && elem(display, 0)) || history.shape,
        withdrawn: history.withdrawn or access == :withdrawn,
        confirmed: confirmed,
        pending: waiting,
        delta: delta,
        email:
          access == :visible and not accepted? and
            not MapSet.disjoint?(enabled.(:email), authorized)
    }
  end

  defp check(reasons, history \\ @empty, access \\ :visible, accepted? \\ false) do
    expected = reference(reasons, history, access, accepted?)
    assert {:ok, ^expected} = Attribution.decide(reasons, history, access, accepted?)
    expected
  end

  defp permutations([]), do: [[]]

  defp permutations(keys) do
    for key <- keys, tail <- permutations(keys -- [key]), do: [key | tail]
  end

  test "同人双角色及两条订阅的 120 种顺序，未决上级不提前入组，重放无增量" do
    for order <- permutations([@mention, @comment, @reply, @sub, @other]) do
      {reasons, row} =
        Enum.reduce(order, {%{}, @empty}, fn key, {seen, history} ->
          seen = Map.put(seen, key, @valid)
          # CMS 可同时核定双角色，未到达的直接依据仍须占位。
          snapshot =
            seen
            |> Map.put_new(@mention, %{@valid | authorized: :unknown})
            |> Map.put_new(@reply, %{@valid | authorized: :unknown})

          next = check(snapshot, history)

          if @mention in Map.keys(seen) do
            assert next.display == {:single, :mention, :mention}
          else
            assert next.pending and next.display == nil
          end

          {seen, next}
        end)

      assert row.confirmed == MapSet.new([@mention, @reply, @sub, @other])
      assert row.email
      replay = check(reasons, row, :visible, true)
      refute replay.email
      assert replay.delta == @empty.delta
      fallback = check(Map.delete(reasons, @mention), %{row | read: true})
      assert fallback.display == {:single, :notification, :reply}
      assert fallback.read and fallback.delta == @empty.delta
    end
  end

  test "首次互动入组，单行回落保留阅读，迟到依据复用原形态" do
    assert check(%{@reply => @valid, @comment => @valid}).display ==
             {:group, :notification, :reply}

    assert check(%{@comment => @valid}).display == {:group, :notification, :comment}
    row = check(%{@mention => @valid, @sub => @valid})
    assert row.delta == %{mention: 1, notification: 0}
    revoked = %{@mention => %{@valid | revoked: true}}

    fallback =
      check(
        Map.merge(revoked, %{@sub => @valid, @reply => %{@valid | authorized: :unknown}}),
        row
      )

    assert fallback.display == {:single, :notification, :subscription}
    assert fallback.delta == %{mention: -1, notification: 1}
    removed = check(revoked, %{row | read: true})
    assert removed.display == nil
    restored = check(Map.put(revoked, @reply, @valid), removed, :visible, true)
    assert restored.display == {:single, :notification, :reply}
    assert restored.read and restored.delta == @empty.delta
    refute restored.email
    assert check(%{@reply => @valid}, restored, :withdrawn).display == nil
  end

  test "未知订阅暂缓，站内已关闭的未知提及不阻塞合法回复" do
    unknown = %{@valid | authorized: :unknown}
    result = check(%{@sub => unknown})
    assert result.pending and result.display == nil
    refute result.email

    for disabled <- [nil, {1, 2}] do
      row = check(%{@mention => %{unknown | inbox: disabled}, {:reply, :other} => @valid})
      refute row.pending
      assert row.display == {:group, :notification, :reply}
    end
  end

  test "CMT-03 角色未知先暂缓，确定没有 Reply 才能按 Comment 认领" do
    unknown = %{@valid | authorized: :unknown}
    waiting = check(%{@reply => unknown, @comment => @valid})
    assert waiting.pending and waiting.display == nil
    refute waiting.email
    assert waiting.confirmed == MapSet.new()

    resolved = check(%{@comment => @valid}, waiting)
    assert resolved.display == {:group, :notification, :comment}
    assert resolved.email
  end

  test "CMT-03 双角色中撤销 Reply 后，Comment 不能贡献站内或邮件" do
    roles = %{@reply => @valid, @comment => @valid}
    revoked = Map.put(roles, @reply, %{@valid | revoked: true})

    for history <- [@empty, check(roles)] do
      removed = check(revoked, history)
      assert removed.display == nil
      refute removed.email
      refute MapSet.member?(removed.confirmed, @comment)

      subscribed = check(Map.put(revoked, @sub, %{@valid | email: nil}), history)
      assert subscribed.display == {:single, :notification, :subscription}
      refute subscribed.email
      refute MapSet.member?(subscribed.confirmed, @comment)
      assert MapSet.member?(subscribed.confirmed, @sub)
      assert check(Map.put(revoked, @sub, @valid), history).email
    end
  end

  test "互动撤回后普通订阅独立展示，整体撤回凭据拒绝迟到创建" do
    reply = {:reply, :other}
    comment = {:comment, :another}
    group = check(%{reply => @valid, comment => @valid, @sub => @valid})
    assert group.display == {:group, :notification, :reply}
    refute MapSet.member?(group.confirmed, comment)

    single =
      check(%{reply => %{@valid | revoked: true}, comment => @valid, @sub => @valid}, group)

    assert single.display == {:single, :notification, :subscription}
    assert single.delta.notification == 1
    terminal = check(%{@sub => @valid}, single, :withdrawn)
    replay = check(%{reply => @valid, @sub => @valid}, terminal)
    assert replay.withdrawn and replay.display == nil
    refute replay.email
    assert replay.delta == @empty.delta
  end

  test "关开、仅邮件、退订、失权和恢复分别核验" do
    disabled = %{@valid | inbox: {1, 2}, email: {nil, nil}}
    assert check(%{@mention => disabled}).display == nil
    refute check(%{@mention => disabled}).email
    email = check(%{@sub => %{@valid | inbox: nil}})
    assert email.email and email.display == nil and MapSet.size(email.confirmed) == 0
    seen = check(%{@sub => @valid})
    unsubscribed = check(%{@sub => disabled}, seen)
    assert unsubscribed.display == seen.display
    refute unsubscribed.email
    hidden = check(%{@sub => disabled}, unsubscribed, :hidden)
    assert hidden.display == nil and hidden.delta.notification == -1
    refute hidden.email
    assert check(%{@sub => disabled}, hidden).delta.notification == 1
    assert check(%{@mention => @valid}, @empty, :hidden).shape == nil
  end

  test "同一父变化 PA 两条件与 PB 独立，范围和收件人参与唯一键" do
    pa = key(:bob, :none, :pa)
    pb = key(:bob, :none, :pb)
    assert pa == key(:bob, :none, :pa)
    assert MapSet.size(MapSet.new([pa, pb, key(:alice, :none, :pa), key(:bob, :x, :pa)])) == 4
    assert {:error, :missing_identity} = Attribution.notice_key(:bob, nil, :pa)
    rows = %{pa => check(%{@sub => @valid, @other => @valid}), pb => check(%{@sub => @valid})}
    assert rows[pa].delta.notification == 1
    rows = Map.update!(rows, pa, &check(%{@other => @valid}, %{&1 | read: true}))
    assert rows[pa].read and rows[pa].display != nil
    refute rows[pb].read
  end

  test "共享 Doc 的 X、Y、明确共享和未证范围，双向到达及解绑改定位" do
    for {scope, count} <- [x: 2, y: 2, shared: 3], order <- [[:x, :y], [:y, :x]] do
      direct = key(:bob, scope, :p1)

      claims =
        Enum.reduce(order, MapSet.new([direct]), fn binding, set ->
          MapSet.put(set, key(:bob, binding, :p1))
        end)

      assert MapSet.size(claims) == count
      location = %{notice: direct, binding: :x}
      relocated = %{location | binding: :y}
      assert MapSet.member?(claims, relocated.notice)
      assert elem(relocated.notice, 1) == scope
    end

    assert {:ok, :pending} = Attribution.notice_key(:bob, :unknown, :p1)
  end

  test "V1 两处、V2 移位、V3 首次公开，恢复沿用 P1，R2 独立于迟到撤销" do
    draft = %{
      source: :post,
      target: {:user, :bob},
      author: :alice,
      confirmed: true,
      mention_instance: :r1,
      positions: [1, 4],
      occurrence: nil,
      scope: :x
    }

    moved = %{draft | positions: [7]}
    assert {:error, :missing_identity} = Attribution.mention_identity(draft)
    assert {:error, :missing_identity} = Attribution.mention_identity(moved)
    published = %{moved | occurrence: :p1}
    original = key(:bob, :x, published.occurrence)
    assert {:ok, {^original, @mention}} = Attribution.mention_identity(published)

    assert Attribution.mention_identity(published) ==
             Attribution.mention_identity(%{published | positions: [2, 3]})

    assert published.positions == [7]
    row = check(%{@mention => @valid, @sub => @valid})
    hidden = check(%{@mention => @valid}, %{row | read: true}, :hidden)
    restored = check(%{@mention => @valid}, hidden)
    assert restored.read and restored.delta == @empty.delta
    added = key(:bob, :x, :edit2)

    assert {:ok, {^added, {:mention, :r2}}} =
             Attribution.mention_identity(%{
               published
               | mention_instance: :r2,
                 occurrence: :edit2
             })

    rows = %{original => restored, added => check(%{{:mention, :r2} => @valid})}
    rows = Map.update!(rows, original, &check(%{@mention => %{@valid | revoked: true}}, &1))
    assert rows[original].display == nil
    assert rows[added].display == {:single, :mention, :mention}
    refute rows[added].read
  end

  test "只有 CMS 确认的直接 User 关系可以进入提醒，失败与空正文分开" do
    candidates = [
      {:post, :user, :bob, :confirmed},
      {:doc, :user, :bob, :confirmed},
      {:comment, :user, :bob, :confirmed},
      {:ticket, :user, :bob, :excluded},
      {:post, :user, :alice, :self},
      {:post, :user, :bob, :denied},
      {:post, :user, :bob, :deleted},
      {:post, :url, :bob, :link},
      {:post, :code, :bob, :text},
      {:post, :doc, :doc1, :link},
      {:post, :comment, :c1, :link},
      {:post, :ticket, :t1, :link}
    ]

    for {source, target, id, proof} <- candidates do
      evidence = %{
        source: source,
        target: {target, id},
        author: :alice,
        mention_instance: :r1,
        scope: :x,
        occurrence: :p1,
        confirmed: proof not in [:deleted, :denied]
      }

      identity = Attribution.mention_identity(evidence)

      if source in [:post, :doc, :comment] and target == :user and proof == :confirmed do
        assert identity == {:ok, {key(:bob, :x, :p1), @mention}}
      else
        assert identity == {:ok, :excluded}
      end
    end

    assert {:ok, :pending} = Attribution.mention_identity(%{confirmed: :unknown})

    row = check(%{@mention => @valid})

    assert {:error, :invalid_evidence} =
             Attribution.decide({:error, :parse}, row, :visible, false)

    assert check(%{}, row).display == nil
  end

  defp key(user, scope, occurrence) do
    {:ok, key} = Attribution.notice_key(user, scope, occurrence)
    key
  end
end
