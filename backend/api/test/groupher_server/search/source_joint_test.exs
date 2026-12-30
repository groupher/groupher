defmodule GroupherServer.Search.SourceJointTest do
  @moduledoc "隔离注册表下的真实 Post 操作与领取事务。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Performance, Repo, Search}
  alias CMS.Model.{ArticlePublic, ArticleWorkingCopy, BindingInstance, SearchRevisionHead}
  alias EventHub.Model.Event
  alias Search.Model.Document
  alias Performance.SqlCapture

  setup do
    previous = Application.get_env(:groupher_server, :event_hub_live_scopes)
    Application.put_env(:groupher_server, :event_hub_live_scopes, [:search])
    EventHub.install_registry!()

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:groupher_server, :event_hub_live_scopes)
      else
        Application.put_env(:groupher_server, :event_hub_live_scopes, previous)
      end

      EventHub.install_registry!()
    end)

    %{registry: EventHub.registry!()}
  end

  test "发布、评论编辑和删除由原命令登记，停流后只交付最新投影", %{registry: registry} do
    {site, article, _, actor} = mock_article(:post)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               site,
               :post,
               article.inner_id,
               mock_comment("原正文"),
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Comments.update_comment_result(
               comment,
               mock_comment("最新正文"),
               1,
               actor,
               Ecto.UUID.generate(),
               site.slug
             )

    assert [created, added, updated] = events(article.id)
    refute Repo.exists?(from(d in Document, where: d.article_id == ^article.id))
    assert Enum.all?([created, added, updated], &(&1.dispatch_status == :pending))
    for event <- [created, added, updated], do: handoff(registry, event)

    {result, capture} =
      SqlCapture.capture(article.id, "恢复三条积压", fn ->
        EventHub.consume(registry, :artiment_search, 0, 3)
      end)

    assert {:ok, completed} = result
    assert length(completed) == 3
    assert Enum.all?(completed, &(&1.status == :completed))
    counts = SqlCapture.counts(capture.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "Post 恢复")

    assert %{state: :active, resource_revision: 2, plain_text: "最新正文"} =
             document(article, :comment)

    assert {:ok, _} =
             CMS.Comments.delete_comment_result(comment, actor, Ecto.UUID.generate(), site.slug)

    assert [_, _, _, deleted] = events(article.id)
    handoff(registry, deleted)

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 1)

    assert %{state: :deleted, plain_text: nil, resource_revision: 3} = document(article, :comment)
    assert %{state: :active, article_revision: 1} = document(article, :article)
    assert {:ok, []} = EventHub.consume(registry, :artiment_search, 0, 1)
  end

  test "评论通知与搜索共用原事务，回滚时双方均不留事实" do
    for key <- [:direct_preferences, :post_comment_joint] do
      previous = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {site, article, _, owner} = mock_article(:post)
    {:ok, reader} = db_insert(:user)

    assert {:ok, _} =
             GroupherServer.Messaging.update_direct_preferences(
               owner,
               Ecto.UUID.generate(),
               %{enabled: true, generation: 0}
             )

    command = Ecto.UUID.generate()

    create = fn ->
      CMS.Comments.create_comment(
        site,
        :post,
        article.inner_id,
        mock_comment("共同写入"),
        reader,
        command
      )
    end

    assert {:error, {:rollback, operation}} =
             Repo.transact_result(fn ->
               assert {:ok, comment} = create.()

               operation =
                 Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

               assert Repo.get_by!(Event, operation_ref: operation, type: "post_comment_noticed").payload[
                        "comment_id"
                      ] == comment.id

               assert Repo.get_by!(Event,
                        operation_ref: operation,
                        type: "artiment_search_source"
                      ).payload[
                        "resource_ref"
                      ] == Integer.to_string(comment.id)

               {:error, {:rollback, operation}}
             end)

    refute Repo.exists?(from(e in Event, where: e.operation_ref == ^operation))
    assert {:ok, comment} = create.()
    assert {:ok, %{id: id}} = create.()
    assert id == comment.id
    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

    for type <- ["post_comment_noticed", "artiment_search_source"] do
      assert Repo.aggregate(
               from(e in Event, where: e.operation_ref == ^operation and e.type == ^type),
               :count
             ) == 1
    end
  end

  test "父文再次发布由后台展开原实例，评论修订不随父文递增", %{registry: registry} do
    {site, article, _, actor} = mock_article(:post)

    assert {:ok, _} =
             CMS.Comments.create_comment(
               site,
               :post,
               article.inner_id,
               mock_comment("稳定评论"),
               actor,
               Ecto.UUID.generate()
             )

    for event <- events(article.id), do: handoff(registry, event)
    assert {:ok, [_, _]} = EventHub.consume(registry, :artiment_search, 0, 2)
    public = Repo.get!(ArticlePublic, article.id)
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               site,
               copy.id,
               %{title: "新标题"},
               copy.revision,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
               :last_publish_time,
               actor,
               minutes: -60
             )

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               site,
               %{working_copy_id: saved.id, revision: saved.revision},
               public.snapshot_id,
               actor,
               Ecto.UUID.generate()
             )

    assert [_, _, published] = events(article.id)
    assert published.payload["target_type"] == "article"
    assert %{article_revision: 1} = document(article, :comment)
    handoff(registry, published)

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 1)

    assert %{title: "新标题", article_revision: 2} = document(article, :article)

    assert %{article_revision: 2, resource_revision: 1, plain_text: "稳定评论"} =
             document(article, :comment)
  end

  test "同社区镜像解绑重绑，迟到旧范围不覆盖新实例", %{registry: registry} do
    {site, article, _, actor} = mock_article(:post)
    {:ok, other} = mock_community(actor)

    for community <- [site, other] do
      assert {:ok, _} =
               GroupherServer.Test.PassportFixture.grant_community(
                 actor,
                 community.slug,
                 %{"article.mirror" => true}
               )
    end

    assert {:ok, _} =
             CMS.Comments.create_comment(
               site,
               :post,
               article.inner_id,
               mock_comment("共享评论"),
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} = CMS.mirror_article(other, article.id, [], actor, site, Ecto.UUID.generate())
    old = Repo.get_by!(BindingInstance, article_id: article.id, community_id: other.id)
    assert {:ok, _} = CMS.unmirror_article(other, article.id, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.mirror_article(other, article.id, [], actor, site, Ecto.UUID.generate())

    fresh =
      Repo.one!(
        from(i in BindingInstance,
          where:
            i.article_id == ^article.id and
              i.community_id == ^other.id and is_nil(i.closed_at)
        )
      )

    refute fresh.id == old.id
    all = events(article.id)
    assert length(all) == 5
    for event <- Enum.reverse(all), do: handoff(registry, event)
    assert {:ok, completed} = EventHub.consume(registry, :artiment_search, 0, 5)
    assert length(completed) == 5
    assert Enum.all?(completed, &(&1.status == :completed))

    assert [_, _] =
             Repo.all(
               from(d in Document,
                 where: d.scope_ref == ^old.id and d.state == :deleted and is_nil(d.plain_text)
               )
             )

    assert [_, _] =
             Repo.all(from(d in Document, where: d.scope_ref == ^fresh.id and d.state == :active))
  end

  test "撤回、恢复和物理删除逐次收敛父文及评论", %{registry: registry} do
    {site, article, _, actor} = mock_article(:post)

    assert {:ok, _} =
             CMS.Comments.create_comment(
               site,
               :post,
               article.inner_id,
               mock_comment("随父文变化"),
               actor,
               Ecto.UUID.generate()
             )

    for event <- events(article.id), do: handoff(registry, event)
    assert {:ok, [_, _]} = EventHub.consume(registry, :artiment_search, 0, 2)

    assert {:ok, item} = CMS.Articles.trash(article, actor)
    assert [_, _, withdrawn] = events(article.id)
    handoff(registry, withdrawn)

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 1)

    assert %{state: :withdrawn, article_revision: 2} = document(article, :article)
    assert %{state: :withdrawn, article_revision: 2} = document(article, :comment)

    assert {:ok, _} = CMS.Articles.restore_trashed(item.hash_id, actor)
    assert [_, _, _, restored] = events(article.id)
    handoff(registry, restored)

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 1)

    assert %{state: :active, article_revision: 3} = document(article, :comment)

    assert {:ok, item} = CMS.Articles.trash(article, actor)
    assert {:ok, %{done: true}} = CMS.Articles.permanently_delete_trashed(item.hash_id, actor)
    assert [_, _, _, _, late, closed] = events(article.id)
    assert closed.payload["phase"] == "closed"
    refute Repo.get(CMS.Model.Article, article.id)
    for event <- [closed, late], do: handoff(registry, event)

    assert {:ok, [%{status: :completed}, %{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 2)

    assert %{state: :deleted, article_revision: 5, plain_text: nil} = document(article, :article)
    assert %{state: :deleted, article_revision: 5, plain_text: nil} = document(article, :comment)
  end

  test "父文每页最多 100 键，第二页沿原事件续取", %{registry: registry} do
    {site, article, _, actor} = mock_article(:post)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               site,
               :post,
               article.inner_id,
               mock_comment("分页评论"),
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, :done} =
             Repo.transact_result(fn ->
               first = Repo.get!(CMS.Model.Comment, comment.id)

               fields = [
                 :article_id,
                 :author_id,
                 :thread,
                 :inserted_at,
                 :updated_at,
                 :meta,
                 :emotions
               ]

               rows =
                 for n <- 1..99 do
                   Map.merge(Map.take(first, fields), %{
                     inner_id: first.inner_id + n,
                     floor: first.floor + n
                   })
                 end

               {99, comments} = Repo.insert_all(CMS.Model.Comment, rows, returning: [:id])

               for model <- [CMS.Model.CommentBody, CMS.Model.CommentLifecycle] do
                 row = Repo.get_by!(model, comment_id: first.id)
                 fields = model.__schema__(:fields) -- [:id, :comment_id]

                 rows =
                   for item <- comments, do: Map.put(Map.take(row, fields), :comment_id, item.id)

                 {99, _} = Repo.insert_all(model, rows)
               end

               changes =
                 for item <- comments do
                   %{
                     target_type: :comment,
                     article_id: article.id,
                     thread: :post,
                     action: :create,
                     comment_id: item.id
                   }
                 end

               assert {:ok, _} =
                        CMS.SearchArtiments.Revisions.record_in_transaction(
                          Ecto.UUID.generate(),
                          changes
                        )

               {:ok, :done}
             end)

    assert [root, _] = events(article.id)
    handoff(registry, root)

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 1)

    assert 100 == Repo.aggregate(from(d in Document, where: d.article_id == ^article.id), :count)

    page =
      Repo.one!(
        from(e in Event,
          where: e.type == "artiment_search_page" and e.payload["source_event_id"] == ^root.id
        )
      )

    assert page.causation_id == root.id
    assert page.operation_ref == root.operation_ref
    handoff(registry, page)

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 1)

    assert 101 == Repo.aggregate(from(d in Document, where: d.article_id == ^article.id), :count)
    assert {:ok, []} = EventHub.consume(registry, :artiment_search, 0, 1)
  end

  test "社区审核拒绝与解除只推进受影响实例", %{registry: registry} do
    {site, article, _, _} = mock_article(:post)
    {:ok, reviewer} = db_insert(:user)

    assert {:ok, _} =
             GroupherServer.Test.PassportFixture.grant_community(
               reviewer,
               site.slug,
               %{"review.decide" => true}
             )

    [initial] = events(article.id)
    deliver(registry, initial)
    target = "article:#{article.id}"
    scope = "community:#{site.id}"

    assert {:ok, _} =
             CMS.decide_review_target(target, scope, :reject, reviewer, Ecto.UUID.generate())

    blocked = Enum.find(events(article.id), &(&1.payload["binding_revision"] == 2))
    deliver(registry, blocked)

    assert %{state: :withdrawn, binding_revision: 2, article_revision: 1} =
             document(article, :article)

    assert {:ok, _} =
             CMS.decide_review_target(target, scope, :approve, reviewer, Ecto.UUID.generate())

    restored = Enum.find(events(article.id), &(&1.payload["binding_revision"] == 3))
    deliver(registry, restored)

    assert %{state: :active, binding_revision: 3, article_revision: 1} =
             document(article, :article)
  end

  test "模块开关只登记社区事件，领取后再推进原实例", %{registry: registry} do
    {site, article, _, actor} = mock_article(:post)
    [initial] = events(article.id)
    deliver(registry, initial)

    for {enabled, expected, rev} <- [{false, :withdrawn, 2}, {true, :active, 3}] do
      command = Ecto.UUID.generate()
      assert {:ok, _} = CMS.Dashboard.update(site, :enable, %{post: enabled}, actor, command)
      receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command)

      module_event =
        Repo.get_by!(Event, type: "artiment_search_module", operation_ref: receipt.operation_ref)

      refute Enum.any?(events(article.id), &(&1.operation_ref == receipt.operation_ref))
      deliver(registry, module_event)
      source = Enum.find(events(article.id), &(&1.operation_ref == receipt.operation_ref))
      deliver(registry, source)

      assert %{state: ^expected, binding_revision: ^rev, article_revision: 1} =
               document(article, :article)
    end
  end

  test "模块变化反序领取时旧页停止，最新范围仍完整登记", %{registry: registry} do
    {site, article, _, actor} = mock_article(:post)
    [initial] = events(article.id)
    deliver(registry, initial)

    [old, latest] =
      for enabled <- [false, true] do
        command = Ecto.UUID.generate()
        assert {:ok, _} = CMS.Dashboard.update(site, :enable, %{post: enabled}, actor, command)
        receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command)
        Repo.get_by!(Event, type: "artiment_search_module", operation_ref: receipt.operation_ref)
      end

    deliver(registry, latest)
    deliver(registry, old)
    registered = events(article.id)
    assert length(registered) == 2
    refute Enum.any?(registered, &(&1.operation_ref == old.operation_ref))
    assert [source] = Enum.filter(registered, &(&1.operation_ref == latest.operation_ref))
    deliver(registry, source)

    assert %{state: :active, binding_revision: 2, article_revision: 1} =
             document(article, :article)
  end

  test "社区模块停流后按 50 加 1 原范围恢复，旧页重放不重复推进", %{registry: registry} do
    {site, first, _, actor} = mock_article(:post)

    articles =
      [
        first
        | for n <- 1..50 do
            attrs = mock_attrs(:post, %{title: "模块恢复 #{n}"})
            assert {:ok, article} = create_published_article(site, :post, attrs, actor)
            article
          end
      ]

    ids = Enum.map(articles, & &1.id)
    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Dashboard.update(site, :enable, %{post: false}, actor, command)
    receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command)

    module_event =
      Repo.get_by!(Event, type: "artiment_search_module", operation_ref: receipt.operation_ref)

    sources =
      from(e in Event,
        where: e.type == "artiment_search_source" and e.operation_ref == ^receipt.operation_ref
      )

    refute Repo.exists?(sources)

    {_, capture} =
      SqlCapture.capture(site.ref, "module page 1", fn ->
        deliver(registry, module_event)
      end)

    assert capture.status == "collected"
    assert Repo.aggregate(sources, :count) == 50
    handoff(registry, module_event)
    assert {:ok, []} = EventHub.consume(registry, :artiment_search, 0, 1)

    continuation =
      Repo.get_by!(Event, type: "artiment_search_module", causation_id: module_event.id)

    assert continuation.operation_ref == receipt.operation_ref
    assert String.to_integer(continuation.payload["after_scope"]) > 0
    deliver(registry, continuation)
    events = Repo.all(sources)
    assert length(events) == 51
    assert MapSet.new(events, & &1.payload["article_id"]) == MapSet.new(ids)
    assert Enum.all?(events, &(&1.payload["binding_revision"] == 2))
    for source <- events, do: handoff(registry, source)
    assert {:ok, completed} = EventHub.consume(registry, :artiment_search, 0, 51)
    assert length(completed) == 51
    assert Enum.all?(completed, &(&1.status == :completed))

    assert Repo.aggregate(
             from(d in Document, where: d.article_id in ^ids and d.state == :withdrawn),
             :count
           ) == 51

    assert {:ok, []} = EventHub.consume(registry, :artiment_search, 0, 1)

    IO.inspect({length(capture.queries), Enum.sum(Enum.map(capture.queries, & &1.queryUs))},
      label: "模块首批 SQL"
    )
  end

  test "Doc 工作区和封存发布按真实选版推进，迟到草稿不覆盖", %{registry: registry} do
    {site, doc, _, actor} = mock_article(:doc)
    [draft, published] = events(doc.id)
    assert draft.payload["thread"] == "doc"
    assert published.payload["article_revision"] == 2
    deliver(registry, published)
    deliver(registry, draft)
    assert %{state: :active, article_revision: 2} = document(doc, :article)

    assert {:ok, _} =
             CMS.Seeds.Docs.update(site, doc.id, %{title: "新版搜索证据"}, actor, Ecto.UUID.generate())

    [updated] = Enum.filter(events(doc.id), &(&1.payload["article_revision"] == 3))
    deliver(registry, updated)
    assert %{state: :active, title: "新版搜索证据", article_revision: 3} = document(doc, :article)
  end

  test "单站撤下 Doc 只刷新本站绑定，不撤下其他镜像的文章修订" do
    {site, doc, _, actor} = mock_article(:doc)
    {:ok, peer} = mock_community(actor)
    GroupherServer.Test.DocsPublicReadFixture.publish_peer(doc, peer)
    binding = Repo.get_by!(BindingInstance, article_id: doc.id, community_id: site.id)
    before_events = events(doc.id)
    published = Enum.max_by(before_events, & &1.payload["article_revision"])

    node =
      Repo.get_by!(CMS.Model.DocsTreeNode, community_id: site.id, stage: :draft, doc_id: doc.id)

    assert {:ok, queue} = CMS.DocTree.Publish.Queue.read(site)

    assert {:ok, _} =
             CMS.DocTree.Commands.DeleteWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               queue.queue_revision,
               node.node_id,
               nil,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, pending} = CMS.DocTree.Publish.Queue.read(site)

    assert {:ok, _} =
             CMS.DocTree.Commands.ReleaseQueue.execute(
               site,
               pending.queue_revision,
               actor,
               Ecto.UUID.generate()
             )

    assert [changed] = events(doc.id) -- before_events
    assert changed.payload["scope_ref"] == binding.id
    assert changed.payload["article_revision"] == published.payload["article_revision"]
    assert changed.payload["binding_revision"] > published.payload["binding_revision"]
  end

  test "Doc 移除与清除按原实例交付终局，迟到发布不能复活", %{registry: registry} do
    {site, doc, _, actor} = mock_article(:doc)
    [_, published] = events(doc.id)
    deliver(registry, published)
    assert {:ok, _} = CMS.Seeds.Docs.delete(site, doc.id, actor)
    [closed] = Enum.filter(events(doc.id), &(&1.payload["phase"] == "closed"))
    assert closed.payload["scope_ref"] == published.payload["scope_ref"]
    deliver(registry, closed)
    assert %{state: :deleted} = document(doc, :article)

    [removed] =
      Enum.filter(
        events(doc.id),
        &(&1.payload["article_revision"] == 3 and &1.payload["phase"] == "current")
      )

    deliver(registry, removed)
    assert %{state: :deleted} = document(doc, :article)
  end

  test "社区挂起与恢复按真实可读状态推进每个原范围", %{registry: registry} do
    {site, article, _, _} = mock_article(:post)
    [initial] = events(article.id)
    deliver(registry, initial)
    blocked = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Communities.Lifecycle.apply_blocker(
               site.slug,
               %{blocker_type: :moderation_suspend, cause_code: "search_visibility"},
               operation_ref: blocked
             )

    for {operation, state, revision} <- [
          {blocked, :withdrawn, 2},
          {Ecto.UUID.generate(), :active, 3}
        ] do
      if state == :active do
        assert {:ok, _} =
                 CMS.Communities.Lifecycle.release_blocker(site.slug, :moderation_suspend, nil,
                   operation_ref: operation
                 )
      end

      roots =
        Repo.all(
          from(e in Event,
            where: e.type == "artiment_search_module" and e.operation_ref == ^operation
          )
        )

      assert MapSet.new(roots, & &1.payload["thread"]) == MapSet.new(~w(post blog changelog doc))
      assert Enum.all?(roots, &(&1.payload["type"] == "community"))
      for root <- roots, do: deliver(registry, root)
      assert [source] = Enum.filter(events(article.id), &(&1.operation_ref == operation))
      deliver(registry, source)
      assert %{state: ^state, binding_revision: ^revision} = document(article, :article)
    end
  end

  test "普通文章按真实线程和原绑定交付", %{registry: registry} do
    for thread <- [:blog, :changelog] do
      {_, article, _, _} = mock_article(thread)
      [event] = events(article.id)
      assert event.payload["thread"] == Atom.to_string(thread)
      deliver(registry, event)
      assert %{state: :active, thread: ^thread} = document(article, :article)
    end
  end

  test "来源事务回滚时绑定、修订和事件均不可见" do
    assert {:error, :forced} =
             Repo.transact_result(fn ->
               {_, article, _, _} = mock_article(:post)
               assert [_] = events(article.id)
               send(self(), {:rolled_back, article.id})
               {:error, :forced}
             end)

    assert_receive {:rolled_back, id}
    refute Repo.exists?(from(h in SearchRevisionHead, where: h.article_id == ^id))
    refute Repo.exists?(from(i in BindingInstance, where: i.article_id == ^id))
    assert events(id) == []
  end

  defp events(id) do
    Repo.all(
      from(e in Event,
        where: e.type == "artiment_search_source" and e.payload["article_id"] == ^id,
        order_by: [
          asc: fragment("(? ->> 'article_revision')::bigint", e.payload),
          asc: e.payload["target_type"],
          asc: fragment("(? ->> 'resource_revision')::bigint", e.payload),
          asc: e.id
        ]
      )
    )
  end

  defp deliver(registry, event) do
    handoff(registry, event)

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 1)
  end

  defp handoff(registry, event) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
  end

  defp document(article, type), do: Repo.get_by!(Document, article_id: article.id, type: type)
end
