defmodule GroupherServer.CMS.MentionsMG0Test do
  use ExUnit.Case, async: true

  alias GroupherServer.{CMS, Messaging}
  alias CMS.FrontDesk
  alias Messaging.Attribution

  @history %{
    shape: nil,
    withdrawn: false,
    display: nil,
    read: false,
    confirmed: MapSet.new(),
    pending: false,
    inbox_pending: false,
    email_pending: false,
    email: false,
    delta: %{mention: 0, notification: 0}
  }

  @eligible %{role: :proven, authorized: true, revoked: false, inbox: {1, 1}, email: {2, 2}}
  @comment %{
    source: :comment,
    target: {:user, 2},
    author: 1,
    reference_kind: :inline_mention,
    mention_instance: "r1",
    scope: 17,
    occurrence: "comment/123",
    confirmed: true,
    parent_access: :allowed
  }

  test "有序候选只将结构化用户节点送入直接提及，普通用户链接不认领" do
    bob = %{"type" => "mention", "key" => "user:bob", "children" => [%{"text" => "Bob"}]}
    link = %{"type" => "a", "url" => "/u/bob"}
    text = %{"type" => "code_block", "children" => [%{"text" => "@bob"}]}
    ast = [%{"type" => "p", "id" => "p1", "children" => [bob, link, bob]}, text]

    assert {:ok, %{written_references: [first, url, second]}} =
             FrontDesk.project(ast, [:written_references])

    assert %{type: :user, value: "bob", occurrence: %{path: [0, 0]}} = first
    assert %{mentioned_type: :url, occurrence: %{path: [0, 1], raw_url: "/u/bob"}} = url
    assert %{type: :user, value: "bob", occurrence: %{path: [0, 2]}} = second

    # 用固定授权夹具模拟 CMS 将两处 bob 确认为同一用户及同一连续实例。
    for candidate <- [first, second] do
      assert candidate.occurrence.mention_case == :inline_mention
      evidence = %{@comment | reference_kind: candidate.occurrence.mention_case}

      assert {:ok, {{2, 17, "comment/123"}, {:mention, "r1"}}} =
               Attribution.mention_identity(evidence)
    end

    assert url.occurrence.mention_case == :link

    assert {:ok, :excluded} =
             Attribution.mention_identity(%{
               @comment
               | reference_kind: url.occurrence.mention_case
             })

    assert {:ok, %{written_references: []}} = FrontDesk.project([], [:written_references])

    assert {:error, _} =
             FrontDesk.project([%{"type" => "p", "children" => "bad"}], [:written_references])
  end

  test "同一评论的三份证据共用发生，撤销提及后保留原阅读" do
    assert {:ok, {{2, 17, "comment/123"}, {:mention, "r1"}}} =
             Attribution.mention_identity(@comment)

    reasons = %{
      {:comment, "comment/123"} => @eligible,
      {:reply, "reply/123"} => @eligible,
      {:mention, "r1"} => @eligible
    }

    assert {:ok, first} = Attribution.decide(reasons, @history, :visible, false)
    assert first.display == {:single, :mention, :mention}
    assert first.confirmed == MapSet.new([{:reply, "reply/123"}, {:mention, "r1"}])
    assert first.delta == %{mention: 1, notification: 0}

    removed = Map.put(reasons, {:mention, "r1"}, %{@eligible | revoked: true})
    assert {:ok, row} = Attribution.decide(removed, %{first | read: true}, :visible, true)
    assert row.display == {:single, :notification, :reply}
    assert row.read and not row.email
    assert row.delta == %{mention: 0, notification: 0}

    withdrawn = Map.put(removed, {:reply, "reply/123"}, %{@eligible | revoked: true})
    assert {:ok, final} = Attribution.decide(withdrawn, row, :visible, false)
    assert final.display == nil
    refute final.email
  end

  test "未知回复即使渠道关闭仍可能排除评论，已证提及可先展示" do
    unknown = %{@eligible | role: :unknown, inbox: nil, email: nil}
    reasons = %{{:reply, "reply/123"} => unknown, {:comment, "comment/123"} => @eligible}
    assert {:ok, waiting} = Attribution.decide(reasons, @history, :visible, false)
    assert waiting.inbox_pending and waiting.email_pending
    assert waiting.display == nil
    refute waiting.email

    with_mention = Map.put(reasons, {:mention, "r1"}, @eligible)
    assert {:ok, row} = Attribution.decide(with_mention, waiting, :visible, false)
    assert row.display == {:single, :mention, :mention}
    assert row.email and row.email_pending
    refute row.inbox_pending
  end

  test "位置和访问路径不改变原发生，重加与旧撤销各自独立" do
    original = %{@comment | source: :doc, occurrence: "publication/p1"}
    moved = Map.merge(original, %{block_id: "p2", path: [0, 1], current_binding: 18})

    assert {:ok, {{2, 17, "publication/p1"}, {:mention, "r1"}}} =
             Attribution.mention_identity(moved)

    added = %{moved | occurrence: "edit/e2", mention_instance: "r2"}
    assert {:ok, {{2, 17, "edit/e2"}, {:mention, "r2"}}} = Attribution.mention_identity(added)
    assert {:ok, :pending} = Attribution.mention_identity(%{original | scope: :unknown})
    assert {:ok, :pending} = Attribution.mention_identity(%{original | occurrence: :unknown})
    assert {:ok, :pending} = Attribution.mention_identity(%{original | target: {:user, :unknown}})
  end

  test "共享发布与绑定订阅按原范围分别合并" do
    for {scope, count} <- [{17, 2}, {18, 2}, {:shared, 3}] do
      for order <- [[scope, 17, 18], [18, 17, scope]] do
        keys =
          for original <- order, into: MapSet.new() do
            assert {:ok, key} = Attribution.notice_key(2, original, "publication/p1")
            key
          end

        assert MapSet.size(keys) == count
      end
    end

    assert {:ok, {2, :none, "publication/p1"}} =
             Attribution.notice_key(2, :none, "publication/p1")
  end

  test "规范发生和连续实例分列保存，模型标量保留命名空间" do
    publication = "a0000000-0000-4000-8000-000000000001"
    edit = "b0000000-0000-4000-8000-000000000002"
    r1 = "c0000000-0000-4000-8000-000000000003"
    r2 = "d0000000-0000-4000-8000-000000000004"
    r3 = "e0000000-0000-4000-8000-000000000005"

    for uuid <- [publication, edit, r1, r2, r3] do
      assert {:ok, ^uuid} = Ecto.UUID.cast(uuid)
    end

    # 夹具分列值对应 notice_facts 与 notice_reasons，各自保留原始 ref。
    facts = [
      {:post, "publication", publication, r1},
      {:post, "edit", edit, r2},
      {:comment, "comment", "123", r3}
    ]

    for {source, occurrence_type, ref, instance} <- facts do
      notice = %{
        recipient_id: 2,
        scope_type: "binding",
        scope_ref: 17,
        occurrence_type: occurrence_type,
        occurrence_ref: ref
      }

      reason = %{type: "mention", instance_ref: instance}
      scope = "#{notice.scope_type}/#{notice.scope_ref}"
      occurrence = "#{notice.occurrence_type}/#{notice.occurrence_ref}"

      evidence = %{
        @comment
        | source: source,
          scope: scope,
          occurrence: occurrence,
          mention_instance: reason.instance_ref
      }

      assert {:ok, {{2, "binding/17", ^occurrence}, {:mention, ^instance}}} =
               Attribution.mention_identity(evidence)

      assert String.split(occurrence, "/", parts: 2) == [occurrence_type, ref]
      assert String.split(scope, "/", parts: 2) == ["binding", "17"]
      refute occurrence == reason.instance_ref
    end

    assert {:ok, {2, "binding/17", "comment/123"}} =
             Attribution.notice_key(2, "binding/17", "comment/123")

    assert {:ok, {2, "binding/17", "follow/123"}} =
             Attribution.notice_key(2, "binding/17", "follow/123")

    assert {:ok, {2, "community/17", "comment/123"}} =
             Attribution.notice_key(2, "community/17", "comment/123")
  end

  test "普通用户链接、Ticket、本人和父级拒绝不会认领直接提及" do
    for evidence <- [
          %{@comment | reference_kind: :link},
          %{@comment | source: :ticket},
          %{@comment | target: {:ticket, 77}},
          %{@comment | author: 2},
          %{@comment | parent_access: :denied}
        ] do
      assert {:ok, :excluded} = Attribution.mention_identity(evidence)
    end

    assert {:ok, :pending} = Attribution.mention_identity(%{@comment | parent_access: :unknown})

    assert {:error, :invalid_evidence} =
             Attribution.mention_identity(Map.delete(@comment, :parent_access))
  end
end
