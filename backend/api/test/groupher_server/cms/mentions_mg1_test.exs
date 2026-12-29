defmodule GroupherServer.Test.CMS.MentionsMG1Test do
  @moduledoc """
  使用命令产出的正文和来源事实替身验证引用事务。
  """

  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Jobs, Messaging, Repo}
  alias CMS.Articles.{BindingInstances, BindingPersist, BindingTrashPersist}
  alias CMS.Mentions
  alias CMS.Model.{Article, ArticleBinding, ArticlePublic, ArticleSnapshot, CommandReceipt}
  alias CMS.Outbox.Event, as: OutboxEvent
  alias CMS.Model.Mentions.{Receipt, Relation}

  @p1 "a0000000-0000-4000-8000-000000000001"
  @p2 "b0000000-0000-4000-8000-000000000002"

  setup do
    {community, _, attrs, author} = mock_article(:post)
    {:ok, bob} = db_insert(:user)
    node = mention(bob)
    json = Jason.encode!([%{"type" => "p", "id" => "p1", "children" => [node, node]}])
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(json))

    {:ok, %{article: post}} =
      CMS.Articles.create_and_publish_article(community, :post, attrs, author,
        command_id: Ecto.UUID.generate()
      )

    {:ok, community: community, post: post, bob: bob, author: author}
  end

  test "真实选版事务读回双向边，社区隐藏和恢复重新裁剪两端", ctx do
    selection = selected(ctx.post, ctx.community)
    public = Repo.get!(ArticlePublic, ctx.post.id)
    snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id) |> Repo.preload(:body)
    binding = Repo.get!(ArticleBinding, selection.binding_id)

    assert {:ok, %{current: [row]}} =
             Repo.transact_result(fn ->
               Mentions.capture_article_in_transaction(
                 public,
                 snapshot,
                 binding,
                 Ecto.UUID.generate()
               )
             end)

    focus = {:article, ctx.post.id}
    target = {:user, ctx.bob.id}

    assert {:ok, %{entries: [edge], next_cursor: nil}} =
             Mentions.mentions(ctx.community.slug, focus)

    assert edge.id == row.id
    assert edge.source.type == :post
    assert edge.target.login == ctx.bob.login
    assert edge.occurrences_count == 2
    assert {:ok, %{entries: [^edge]}} = Mentions.mentioned_by(ctx.community.slug, target)

    {:ok, other} = mock_community(ctx.author)
    assert {:error, :mention_focus_unavailable} = Mentions.mentions(other.slug, focus)
    assert {:ok, %{entries: []}} = Mentions.mentioned_by(other.slug, target)

    article = Repo.get!(Article, ctx.post.id)

    assert {:ok, %{row: hidden}} =
             Repo.transact_result(fn ->
               BindingTrashPersist.hide(article, ctx.community, ctx.author)
             end)

    assert {:error, :mention_focus_unavailable} = Mentions.mentions(ctx.community.slug, focus)
    assert {:ok, %{entries: []}} = Mentions.mentioned_by(ctx.community.slug, target)
    assert Repo.get!(Relation, row.id).id == row.id

    assert {:ok, _} =
             Repo.transact_result(fn ->
               BindingTrashPersist.restore(article, ctx.community, hidden.id, "1")
             end)

    assert {:ok, %{entries: [^edge]}} = Mentions.mentions(ctx.community.slug, focus)
  end

  test "真实命令与关系写入共同回滚，旧选版不能覆盖新版本", ctx do
    binding =
      Repo.get_by!(ArticleBinding, article_id: ctx.post.id, community_id: ctx.community.id)

    node = mention(ctx.bob)
    body = mock_body_bag(Jason.encode!([node, node]))
    op = Ecto.UUID.generate()

    assert {:error, :fixture_rollback} =
             Repo.transact_result(fn ->
               assert {:ok, comment} =
                        CMS.Comments.create_comment(
                          ctx.community,
                          :post,
                          binding.inner_id,
                          body,
                          ctx.author,
                          op
                        )

               scope = active_scope(binding)

               assert {:ok,
                       %{entries: [%{id: instance, source: %{type: :comment, inner_id: inner}}]}} =
                        Mentions.mentions(ctx.community.slug, {:comment, comment.id})

               assert inner == comment.inner_id
               selection = selected_comment(comment, scope)
               occurrence = Integer.to_string(comment.id)

               {origin, job} =
                 original_comment_notice(op, instance, comment, scope, ctx.bob, :comment)

               assert origin.payload["occurrence_ref"] == occurrence

               assert {:ok, []} =
                        attach(selection, comment_fact(selection, :comment, occurrence))

               send(self(), {:rollback_fixture, comment.id, instance, origin.id, job.id})
               {:error, :fixture_rollback}
             end)

    assert_received {:rollback_fixture, comment_id, instance_id, origin_id, job_id}
    refute Repo.get(CMS.Model.Comment, comment_id)
    refute Repo.get(Relation, instance_id)
    refute Repo.get_by(Receipt, instance_id: instance_id)
    refute Repo.get(EventHub.Model.Event, origin_id)
    refute Repo.get(OutboxEvent, job_id)
    refute Repo.get_by(CommandReceipt, command_id: op)

    assert {:ok, %{entries: [%{source: %{type: :post}}]}} =
             Mentions.mentioned_by(ctx.community.slug, {:user, ctx.bob.id})
  end

  test "分页按首次时间与 ID 续读，游标不可跨焦点或方向复用", ctx do
    urls = for n <- 1..23, do: %{"type" => "a", "url" => "https://example.org/#{n}"}

    assert {:ok, %{written_references: written}} =
             CMS.FrontDesk.project(urls, [:written_references])

    selection = %{selected(ctx.post, ctx.community) | written_references: written}
    assert {:ok, %{current: rows}} = capture(selection)
    root = {:article, ctx.post.id}

    assert {:ok, %{entries: first, next_cursor: cursor}} =
             Mentions.mentions(ctx.community.slug, root)

    assert length(first) == 20
    assert is_binary(cursor)

    assert {:ok, %{entries: rest, next_cursor: nil}} =
             Mentions.mentions(ctx.community.slug, root, after: cursor)

    assert Enum.map(first ++ rest, & &1.id) == Enum.sort(Enum.map(rows, & &1.id), :desc)

    assert {:error, :invalid_mention_cursor} =
             Mentions.mentioned_by(ctx.community.slug, root, after: cursor)

    assert {:error, :invalid_mention_page} =
             Mentions.mentions(ctx.community.slug, root, first: 21)
  end

  test "父资源永久清理覆盖来边、出边和子评论，保留旧实例的撤销凭据", ctx do
    source = selected(ctx.post, ctx.community)
    assert {:ok, %{current: [row]}} = capture(source)
    assert %Receipt{occurrence_type: :publication} = Repo.get_by!(Receipt, instance_id: row.id)

    {_, other, _, _} = mock_article(:blog, ctx.community, ctx.author)
    incoming = selected(other, ctx.community)
    article_node = %{"type" => "mention", "key" => "post:#{ctx.post.id}"}

    assert {:ok, %{written_references: written}} =
             CMS.FrontDesk.project([article_node], [:written_references])

    assert {:ok, %{current: [reverse]}} = capture(%{incoming | written_references: written})

    assert {:ok, %{entries: [%{id: id}]}} =
             Mentions.mentioned_by(ctx.community.slug, {:article, ctx.post.id})

    assert id == reverse.id
    binding = Repo.get!(ArticleBinding, source.binding_id)
    body = mock_body_bag(Jason.encode!([mention(ctx.bob)]))

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               binding.inner_id,
               body,
               ctx.author,
               Ecto.UUID.generate()
             )

    child = selected_comment(comment, active_scope(binding))
    assert {:ok, %{current: [child_row]}} = capture(child)

    assert {:ok, 3} =
             Repo.transact_result(fn ->
               Mentions.remove_in_transaction({:article, ctx.post.id})
             end)

    for id <- [row.id, reverse.id, child_row.id], do: refute(Repo.get(Relation, id))
    assert Repo.get_by!(Receipt, instance_id: row.id).revoked_at
    assert {:ok, %{entries: []}} = Mentions.mentioned_by(ctx.community.slug, {:user, ctx.bob.id})

    assert {:ok, 0} =
             Repo.transact_result(fn ->
               Mentions.remove_in_transaction({:article, ctx.post.id})
             end)
  end

  test "两处引用共用 R，首次公开只关联一次，重放和冲突均不覆盖原事实", ctx do
    selection = selected(ctx.post, ctx.community)

    assert {:ok, %{current: [row], removed: []}} = capture(selection)
    assert row.occurrences_count == 2
    assert row.target_user_id == ctx.bob.id
    assert Enum.map(row.positions["items"], & &1["path"]) == [[0, 0], [0, 1]]
    assert [receipt] = Repo.all(from(r in Receipt, where: r.instance_id == ^row.id))
    assert receipt.occurrence_type == :publication
    assert receipt.scope_ref == selection.binding_ref
    fact = %{publication(selection, receipt.occurrence_ref) | occurred_at: receipt.occurred_at}
    assert {:ok, []} = attach(selection, fact)

    assert {:error, :conflicting_mention_occurrence} =
             attach(selection, %{fact | occurrence_ref: @p2})

    assert {:error, :unconfirmed_mention_scope} = attach(selection, %{fact | scope_ref: :unknown})

    assert {:error, :unconfirmed_mention_scope} =
             attach(selection, %{fact | scope_ref: 0})

    assert {:ok, %{current: [again]}} = capture(selection)
    assert again.id == row.id
    assert again.first_seen_at == row.first_seen_at
    assert Repo.get_by!(Receipt, instance_id: row.id).occurrence_ref == receipt.occurrence_ref
  end

  test "来源拒绝后整笔回滚，原绑定和选版不匹配时无关系残留", ctx do
    {:ok, destination} = mock_community(ctx.author)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               BindingPersist.mirror(ctx.post, destination, Ecto.UUID.generate())
             end)

    selection = selected(ctx.post, destination)
    fact = publication(selection, @p1)
    before = Repo.get_by!(Relation, source_article_id: ctx.post.id)
    original = Repo.get_by!(Receipt, instance_id: before.id)
    refute Repo.get_by(Receipt, instance_id: before.id, scope_ref: selection.binding_ref)

    assert {:error, :source_rejected} =
             Repo.transact_result(fn ->
               with {:ok, _} <- Mentions.capture_in_transaction(selection),
                    {:ok, [_]} <-
                      Mentions.attach_occurrence_in_transaction(selection.selection_key, fact) do
                 {:error, :source_rejected}
               end
             end)

    assert Repo.get_by!(Relation, source_article_id: ctx.post.id) == before
    assert [^original] = Repo.all(from(r in Receipt, where: r.instance_id == ^before.id))
    refute Repo.get_by(Receipt, instance_id: before.id, scope_ref: selection.binding_ref)
    assert {:error, :stale_mention_selection} = capture(%{selection | community_id: 0})

    assert {:error, :unconfirmed_mention_fact} =
             attach(selection, %{fact | selection_ref: Ecto.UUID.generate()})
  end

  test "同一物理行 X→Y→X 采用独立逻辑实例，旧事实不能复活", ctx do
    {:ok, destination} = mock_community(ctx.author)
    original = selected(ctx.post, ctx.community)
    assert {:ok, %{current: [row]}} = capture(original)
    receipt = Repo.get_by!(Receipt, instance_id: row.id, scope_ref: original.binding_ref)
    occurrence = receipt.occurrence_ref
    fact = %{publication(original, occurrence) | occurred_at: receipt.occurred_at}
    assert {:ok, []} = attach(original, fact)

    assert {:ok, _} = move(ctx.post, ctx.community, destination, original.binding_ref)
    focus = {:article, ctx.post.id}
    target = {:user, ctx.bob.id}

    assert {:error, :mention_focus_unavailable} =
             Mentions.mentions(ctx.community.slug, focus)

    assert {:ok, %{entries: []}} = Mentions.mentioned_by(ctx.community.slug, target)
    middle = selected(ctx.post, destination)
    assert middle.binding_id == original.binding_id
    assert {:error, :stale_mention_selection} = attach(original, fact)
    assert {:ok, %{current: [%{id: id}]}} = capture(middle)
    assert id == row.id

    assert {:ok, %{entries: [%{id: ^id, source: %{url: url}}]}} =
             Mentions.mentioned_by(destination.slug, target)

    assert String.starts_with?(url, "/#{destination.slug}/")
    assert {:ok, _} = move(ctx.post, destination, ctx.community, middle.binding_ref)
    returned = selected(ctx.post, ctx.community)
    assert returned.binding_id == original.binding_id
    assert {:ok, _} = capture(returned)
    assert {:ok, %{entries: []}} = Mentions.mentioned_by(destination.slug, target)
    assert {:ok, %{entries: [%{id: ^id}]}} = Mentions.mentioned_by(ctx.community.slug, target)
    assert {:error, :unconfirmed_mention_scope} = attach(returned, fact)
    assert {:error, :stale_mention_selection} = attach(original, fact)
    assert {:error, :stale_mention_selection} = capture(original)

    assert length(Enum.uniq([original.binding_ref, middle.binding_ref, returned.binding_ref])) ==
             3

    assert [%Receipt{scope_ref: prior, occurrence_ref: ^occurrence, withdrawn_at: %DateTime{}}] =
             Repo.all(from(r in Receipt, where: r.instance_id == ^row.id))

    assert prior == original.binding_ref
  end

  test "同一连续实例的两个独立绑定保留不同发生，解除一个不影响另一份", ctx do
    {:ok, destination} = mock_community(ctx.author)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               BindingPersist.mirror(ctx.post, destination, Ecto.UUID.generate())
             end)

    x = selected(ctx.post, ctx.community)
    y = selected(ctx.post, destination)
    assert {:ok, %{current: [row]}} = capture(x)
    original = Repo.get_by!(Receipt, instance_id: row.id, scope_ref: x.binding_ref)
    assert original.occurrence_type == :publication
    assert is_nil(original.withdrawn_at)

    assert {:ok, %{current: [%{id: id}]}} = capture(y)
    assert id == row.id

    assert {:error, :conflicting_mention_occurrence} =
             attach(y, publication(y, original.occurrence_ref))

    assert {:ok, [_]} = attach(y, publication(y, @p2))
    assert {:ok, _} = move(ctx.post, ctx.community, destination, x.binding_ref)
    refute Repo.get(ArticleBinding, x.binding_id)
    assert Repo.get!(ArticleBinding, y.binding_id).community_id == destination.id
    assert Repo.get_by!(Receipt, instance_id: id, scope_ref: x.binding_ref).withdrawn_at
    assert is_nil(Repo.get_by!(Receipt, instance_id: id, scope_ref: y.binding_ref).withdrawn_at)
    assert {:ok, []} = attach(y, publication(y, @p2))
  end

  test "评论移位延续原实例，移除后重加使用新实例，旧版本不能再次关联", ctx do
    binding =
      Repo.get_by!(ArticleBinding, article_id: ctx.post.id, community_id: ctx.community.id)

    scope = active_scope(binding)
    node = mention(ctx.bob)
    original = mock_body_bag(Jason.encode!([node, node]))

    assert {:ok, _} =
             Messaging.update_direct_preferences(ctx.bob, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    create_id = Ecto.UUID.generate()

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               binding.inner_id,
               original,
               ctx.author,
               create_id
             )

    first = selected_comment(comment, scope)
    assert {:ok, %{current: [row]}} = capture(first)
    assert row.source_binding_ref == scope.instance_id
    assert row.occurrences_count == 2
    fact = comment_fact(first, :comment, Integer.to_string(comment.id))

    {origin, original_job} =
      original_comment_notice(create_id, row.id, comment, scope, ctx.bob, :comment)

    assert origin.payload["occurrence_ref"] == fact.occurrence_ref
    assert {:ok, []} = attach(first, fact)
    assert {:ok, :pass} = deliver_notice(original_job)
    assert {:ok, :pass} = deliver_notice(original_job)

    assert {:ok, %{entries: [%{id: original_id}]}} =
             Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    {moved, _} = edit_comment(comment, ctx.author, first, scope, [%{"text" => "移位"}, node])

    assert {:ok, %{entries: [%{id: same_id, occurrences_count: 1}]}} =
             Mentions.mentions(ctx.community.slug, {:comment, comment.id})

    assert same_id == row.id
    assert {:ok, %{current: [same]}} = capture(moved)
    assert same.id == row.id
    assert same.positions["items"] |> Enum.map(& &1["path"]) == [[1]]
    assert {:error, :stale_mention_selection} = attach(first, fact)
    assert {:ok, []} = attach(moved, comment_fact(moved, :edit, @p2))

    assert Repo.get_by!(Receipt, instance_id: row.id).occurrence_ref ==
             Integer.to_string(comment.id)

    {removed, _} = edit_comment(comment, ctx.author, moved, scope, [%{"text" => "删除所有引用并保留普通正文"}])
    assert {:ok, %{current: [], removed: []}} = capture(removed)
    refute Repo.get(Relation, row.id)
    assert Repo.get_by!(Receipt, instance_id: row.id).revoked_at
    {added, add_id} = edit_comment(comment, ctx.author, removed, scope, [node])
    assert {:ok, %{current: [new]}} = capture(added)
    refute new.id == row.id
    {edit, edit_job} = original_comment_notice(add_id, new.id, comment, scope, ctx.bob, :edit)
    assert {:ok, _} = Ecto.UUID.cast(edit.payload["occurrence_ref"])

    edit_fact = %{
      comment_fact(added, :edit, edit.payload["occurrence_ref"])
      | occurred_at: edit.occurred_at,
        operation_ref: edit.operation_ref
    }

    assert {:ok, []} = attach(added, edit_fact)

    assert {:error, :conflicting_mention_occurrence} =
             attach(added, %{edit_fact | occurrence_ref: Ecto.UUID.generate()})

    assert {:ok, :pass} = deliver_notice(edit_job)
    assert {:ok, :pass} = deliver_notice(edit_job)

    assert {:ok, %{entries: [%{id: edit_id}]}} =
             Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    refute edit_id == original_id
    assert {:error, :stale_mention_selection} = attach(first, fact)
    assert is_nil(Repo.get_by!(Receipt, instance_id: new.id).revoked_at)
  end

  test "共享 Doc 与独立绑定归因互斥，两种到达次序均拒绝覆盖", ctx do
    {_, doc, _, _} = mock_article(:doc, ctx.community, ctx.author)
    selection = selected(doc, ctx.community)

    # 仅用来源替身提供两个互斥触发候选，不假设 Doc 发布已证实多站能力。
    assert {:ok, %{written_references: written}} =
             CMS.FrontDesk.project([mention(ctx.bob)], [:written_references])

    selection = %{selection | written_references: written}
    bound = %{publication(selection, @p1) | target_type: :doc}
    shared = %{bound | scope_type: :shared, scope_ref: 0, occurrence_ref: @p2}

    for {first, conflict} <- [{shared, bound}, {bound, shared}] do
      assert {:error, :fixture_rollback} =
               Repo.transact_result(fn ->
                 assert {:ok, %{current: [row]}} = Mentions.capture_in_transaction(selection)

                 assert {:ok, [_]} =
                          Mentions.attach_occurrence_in_transaction(
                            selection.selection_key,
                            first
                          )

                 assert {:error, :conflicting_mention_scope} =
                          Mentions.attach_occurrence_in_transaction(
                            selection.selection_key,
                            conflict
                          )

                 assert [%Receipt{scope_type: scope_type, occurrence_ref: occurrence}] =
                          Repo.all(from(r in Receipt, where: r.instance_id == ^row.id))

                 assert {scope_type, occurrence} == {first.scope_type, first.occurrence_ref}
                 {:error, :fixture_rollback}
               end)
    end
  end

  test "空范围唯一、两侧实例独立、目标和位置约束由数据库执行", ctx do
    selection = selected(ctx.post, ctx.community)
    assert {:ok, %{current: [row]}} = capture(selection)
    fields = Map.take(row, Relation.__schema__(:fields))
    duplicate = %{fields | id: Ecto.UUID.generate()}
    reject(:unique_violation, duplicate)
    reject(:check_violation, %{duplicate | normalized_url: "https://example.org"})
    reject(:check_violation, %{duplicate | occurrences_count: 1})
    reject(:check_violation, %{duplicate | target_binding_ref: 101})
    reject(:check_violation, %{duplicate | source_binding_ref: 0})
    reject(:foreign_key_violation, %{duplicate | target_user_id: 9_223_372_036_854_775_807})
    assert {1, _} = Repo.insert_all(Relation, [%{duplicate | source_binding_ref: 101}])

    assert {:ok, %{removed: 1}} =
             Repo.transact_result(fn -> Mentions.retire_binding_in_transaction(101) end)

    assert Repo.get!(Relation, row.id).id == row.id
  end

  test "无活动实例的目标路径拒绝捕获且不补建", ctx do
    {_, target, _, _} = mock_article(:blog, ctx.community, ctx.author)
    binding = Repo.get_by!(ArticleBinding, article_id: target.id, community_id: ctx.community.id)
    scope = active_scope(binding)

    assert {:ok, {:closed, [_]}} =
             Repo.transact_result(fn ->
               with {:ok, current} <- BindingInstances.history(scope.instance_id) do
                 BindingInstances.close_in_transaction([current], Ecto.UUID.generate(), :unbind)
               end
             end)

    selection = path_selection(ctx, binding)
    assert {:error, :binding_instance_unverified} = capture(selection)

    assert {:error, :binding_instance_unverified} =
             Repo.transact_result(fn ->
               BindingInstances.resolve_active_scopes_in_transaction([binding])
             end)

    refute Repo.get_by(Relation, target_article_id: target.id)
  end

  test "目标路径核对物理归属后只保存逻辑实例，解绑重建不复用旧边", ctx do
    {_, target, _, _} = mock_article(:blog, ctx.community, ctx.author)
    {:ok, other} = mock_community(ctx.author)

    assert {:ok, _} =
             CMS.Articles.mirror(
               other,
               target.id,
               [],
               ctx.author,
               ctx.community,
               Ecto.UUID.generate()
             )

    binding = Repo.get_by!(ArticleBinding, article_id: target.id, community_id: ctx.community.id)
    scope = active_scope(binding)
    selection = path_selection(ctx, binding)
    assert {:ok, %{current: [first]}} = capture(selection)
    assert first.target_binding_ref == scope.instance_id
    assert first.target_article_id == target.id
    assert is_nil(first.source_binding_ref)

    assert {:ok, :done} =
             CMS.Articles.unmirror(ctx.community, target.id, ctx.author, Ecto.UUID.generate())

    assert is_nil(Repo.get(Relation, first.id))

    assert {:ok, _} =
             CMS.Articles.mirror(
               ctx.community,
               target.id,
               [],
               ctx.author,
               other,
               Ecto.UUID.generate()
             )

    rebuilt = Repo.get_by!(ArticleBinding, article_id: target.id, community_id: ctx.community.id)
    assert {:ok, %{current: [second]}} = capture(path_selection(ctx, rebuilt))
    assert second.target_binding_ref == active_scope(rebuilt).instance_id
    refute second.target_binding_ref == scope.instance_id
    refute first.id == second.id
  end

  defp path_selection(ctx, binding) do
    path = "/#{ctx.community.slug}/blog/#{binding.inner_id}"

    assert {:ok, %{written_references: written}} =
             CMS.FrontDesk.project([%{"type" => "a", "url" => path}], [:written_references])

    %{selected(ctx.post, ctx.community) | written_references: written}
  end

  defp reject(code, attrs) do
    error =
      assert_raise Postgrex.Error, fn -> Repo.insert_all(Relation, [attrs], mode: :savepoint) end

    assert error.postgres.code == code
  end

  defp selected_comment(comment, scope) do
    {:ok, current} = CMS.Comments.Persist.preload_full_body(comment)
    {:ok, selection} = Mentions.project_comment(current, scope, Ecto.UUID.generate())
    selection
  end

  defp edit_comment(comment, author, previous, scope, ast) do
    bag = mock_body_bag(Jason.encode!(ast))
    command_id = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Comments.update_comment(
               comment,
               bag,
               previous.revision.version,
               author,
               command_id
             )

    {selected_comment(comment, scope), command_id}
  end

  defp original_comment_notice(command_id, instance, comment, scope, recipient, type) do
    operation = Repo.get_by!(CommandReceipt, command_id: command_id).operation_ref

    origin =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_comment_noticed",
        operation_ref: operation,
        suboperation_ref: "#{scope.instance_id}:#{recipient.id}"
      )

    assert origin.payload["relation_ref"] == instance
    assert origin.payload["comment_id"] == comment.id
    assert origin.payload["recipient_id"] == recipient.id
    assert origin.payload["scope_ref"] == scope.instance_id
    assert origin.payload["physical_binding_id"] == scope.binding.id

    receipt = Repo.get_by!(Receipt, instance_id: instance, scope_ref: scope.instance_id)
    assert receipt.occurrence_type == type
    assert receipt.occurrence_ref == origin.payload["occurrence_ref"]
    assert receipt.selection_ref == Integer.to_string(origin.payload["selection_ref"])
    assert receipt.occurred_at == origin.occurred_at

    job = Repo.get_by!(OutboxEvent, event: "comment.inbox_delivery", resource_id: origin.id)
    assert job.operation_ref == operation
    assert job.data["origin_ref"] == origin.id
    {origin, job}
  end

  defp deliver_notice(job) do
    Jobs.CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => job.id},
      attempt: 1,
      max_attempts: 5
    })
  end

  defp comment_fact(selection, occurrence_type, occurrence) do
    %{
      target_type: :comment,
      target_ref: selection.source.comment_id,
      scope_type: :binding,
      scope_ref: selection.binding_ref,
      occurrence_type: occurrence_type,
      occurrence_ref: occurrence,
      occurred_at: selection.mentioned_at,
      selection_ref: selection.revision.version,
      operation_ref: selection.operation_ref
    }
  end

  defp mention(user) do
    %{"type" => "mention", "key" => "user:#{user.login}", "children" => [%{"text" => user.login}]}
  end

  defp selected(post, community) do
    public = Repo.get!(ArticlePublic, post.id)
    snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id) |> Repo.preload(:body)
    binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: community.id)
    scope = active_scope(binding)
    {:ok, selection} = Mentions.project_article(public, snapshot, scope, Ecto.UUID.generate())
    selection
  end

  defp active_scope(binding) do
    assert {:ok, scope} = Repo.transact_result(fn -> CMS.Mentions.Query.active_scope(binding) end)
    scope
  end

  defp publication(selection, occurrence) do
    %{
      target_type: :post,
      target_ref: selection.source.article_id,
      scope_type: :binding,
      scope_ref: selection.binding_ref,
      occurrence_type: :publication,
      occurrence_ref: occurrence,
      occurred_at: selection.mentioned_at,
      selection_ref: selection.revision.snapshot_id,
      operation_ref: selection.operation_ref
    }
  end

  defp capture(selection) do
    Repo.transact_result(fn -> Mentions.capture_in_transaction(selection) end)
  end

  defp attach(selection, fact) do
    Repo.transact_result(fn ->
      Mentions.attach_occurrence_in_transaction(selection.selection_key, fact)
    end)
  end

  defp move(post, from, to, _instance) do
    Repo.transact_result(fn ->
      BindingPersist.move(Repo.get!(Article, post.id), from, to, Ecto.UUID.generate())
    end)
  end
end
