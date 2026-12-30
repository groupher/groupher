defmodule GroupherServer.CMS.DocTree.BindingReentryTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{EventHub, Subs}
  alias CMS.Docs.{Collections, Impact}
  alias CMS.Docs.Commands.MirrorPage

  alias CMS.DocTree.Commands.{
    BeginEdit,
    CreateWorkspaceNode,
    DeleteWorkspaceNode,
    Enqueue,
    PurgeWorkspaceTrash,
    ReleaseQueue,
    RestoreWorkspaceNode,
    SaveQueue,
    UnbindPage
  }

  alias CMS.DocTree.CommunityTrashQuery
  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    ArticleBinding,
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    CommandReceipt,
    DocsQueueArticle,
    DocsTrashedArticle,
    DocsTreeNode
  }

  @moduletag sandbox_isolation: "REPEATABLE READ"

  setup context do
    if context[:subscriptions], do: enable_subscriptions()

    {source, doc, _, owner} = mock_article(:doc)
    {:ok, community} = mock_community(owner)
    {:ok, target} = Collections.ensure_default(community)
    mirror_page(source, target, owner, doc.id)
    release(target, owner)
    instance = active_instance(target, doc.id)

    attrs = %{
      article_id: doc.id,
      source_community: source.slug,
      source_collection_id: source.docs_collection_id,
      binding_instance_id: instance.id
    }

    %{source: source, target: target, owner: owner, id: doc.id, instance: instance, attrs: attrs}
  end

  test "只撤下一处时拒绝解绑，最后一处撤下后还须通过双侧授权", f do
    {:ok, peer} = Collections.create(f.target, %{slug: "peer", title: "Peer"})
    mirror_page(f.source, peer, f.owner, f.id)
    release(peer, f.owner)
    removed = withdraw(f.target, f.owner, f.id)
    release(f.target, f.owner)
    assert {:ok, item} = CommunityTrashQuery.get(f.target, f.owner, removed.trash_action_id)
    assert item.can_restore
    refute item.can_purge
    assert {:ok, pagi} = GroupherServer.Pagi.from_input(%{offset: %{page: 1, size: 1}})

    assert {:ok, %{entries: [%{binding_active: true, can_unbind: false}]}} =
             CommunityTrashQuery.members(f.target, f.owner, item.id, item.record_revision, pagi)

    assert {:error, :docs_binding_in_use} =
             UnbindPage.execute(f.target, f.attrs, f.owner, Ecto.UUID.generate())

    withdraw(peer, f.owner, f.id)
    release(peer, f.owner)

    assert {:ok, %{entries: [%{binding_active: true, can_unbind: true}]}} =
             CommunityTrashQuery.members(f.target, f.owner, item.id, item.record_revision, pagi)

    {:ok, outsider} = db_insert(:user)
    assert {:error, _} = UnbindPage.execute(f.target, f.attrs, outsider, Ecto.UUID.generate())
    assert active_instance(f.target, f.id) == f.instance

    assert {:ok, %{done: true}} =
             UnbindPage.execute(f.target, f.attrs, f.owner, Ecto.UUID.generate())
  end

  @tag :subscriptions
  test "显式解绑后重新挂入建立新实例，重放和迟到请求都不能关闭新实例", f do
    domain = Repo.get_by!(Subs.Model.RuleDomain, community_ref: f.target.ref)
    assert is_integer(domain.post_enabled_from_boundary)

    event = publish_revision(f)
    assert event.payload.scope_ref == f.instance.id

    assert {:ok, {:ok, :current}} =
             Repo.transaction(fn -> CMS.verify_doc_subscription_in_transaction(event) end)

    public = Repo.get!(ArticlePublic, f.id)
    source = active_instance(f.source, f.id)
    withdraw(f.target, f.owner, f.id)

    assert {:error, :docs_binding_in_use} =
             UnbindPage.execute(f.target, f.attrs, f.owner, Ecto.UUID.generate())

    release(f.target, f.owner)
    command_id = Ecto.UUID.generate()
    assert {:ok, %{done: true}} = UnbindPage.execute(f.target, f.attrs, f.owner, command_id)

    assert %{close_reason: :unbind, closed_at: %DateTime{}} =
             Repo.get!(BindingInstance, f.instance.id)

    refute Repo.get(ArticleBinding, f.instance.physical_binding_id)
    assert active_instance(f.source, f.id) == source
    assert Repo.get!(ArticlePublic, f.id) == public

    mirror_page(f.source, f.target, f.owner, f.id)
    release(f.target, f.owner)
    replacement = active_instance(f.target, f.id)
    refute replacement.id == f.instance.id
    refute replacement.physical_binding_id == f.instance.physical_binding_id

    assert {:ok, {:ok, :terminated}} =
             Repo.transaction(fn -> CMS.verify_doc_subscription_in_transaction(event) end)

    assert {:ok, %{done: true}} = UnbindPage.execute(f.target, f.attrs, f.owner, command_id)

    assert {:error, :binding_scope_mismatch} =
             UnbindPage.execute(f.target, f.attrs, f.owner, Ecto.UUID.generate())

    assert active_instance(f.target, f.id) == replacement
    assert Repo.get!(ArticlePublic, f.id) == public
  end

  test "GraphQL 读取原实例并显式解绑，旧回收成员随后标记为失效", f do
    removed = withdraw(f.target, f.owner, f.id)
    release(f.target, f.owner)
    conn = simu_conn(:user, f.owner)

    query = """
    query Trash($community: String!, $collection: ID!, $action: ID!) {
      communityArticleTrash(communityRef: $community, collectionId: $collection, thread: DOC, id: $action) {
        ... on CommunityDocTreeTrashItem {
          canRestore
          canPurge
          pagedMembers { entries { articleId bindingInstanceId bindingActive canUnbind } }
        }
      }
    }
    """

    variables = %{
      "community" => f.target.slug,
      "collection" => f.target.docs_collection_id,
      "action" => removed.trash_action_id
    }

    read = fn ->
      conn
      |> post("/graphql", query: query, variables: variables)
      |> json_response(200)
      |> get_in(["data", "communityArticleTrash"])
    end

    assert %{
             "canRestore" => true,
             "canPurge" => false,
             "pagedMembers" => %{
               "entries" => [
                 %{
                   "articleId" => id,
                   "bindingInstanceId" => instance,
                   "bindingActive" => true,
                   "canUnbind" => true
                 }
               ]
             }
           } = read.()

    assert id == f.id
    assert instance == to_string(f.instance.id)

    mutation = """
    mutation Unbind($community: String!, $collection: ID!, $article: ID!, $instance: ID!,
                    $source: String!, $sourceCollection: ID!, $command: ID!) {
      unbindDocsPage(community: $community, collectionId: $collection, articleId: $article,
                     bindingInstanceId: $instance, sourceCommunity: $source,
                     sourceCollectionId: $sourceCollection, commandId: $command) { done }
    }
    """

    input = %{
      "community" => f.target.slug,
      "collection" => f.target.docs_collection_id,
      "article" => id,
      "instance" => instance,
      "source" => f.source.slug,
      "sourceCollection" => f.source.docs_collection_id,
      "command" => Ecto.UUID.generate()
    }

    assert %{"data" => %{"unbindDocsPage" => %{"done" => true}}} =
             conn |> post("/graphql", query: mutation, variables: input) |> json_response(200)

    assert %{
             "canRestore" => false,
             "canPurge" => false,
             "pagedMembers" => %{
               "entries" => [
                 %{
                   "bindingInstanceId" => ^instance,
                   "bindingActive" => false,
                   "canUnbind" => false
                 }
               ]
             }
           } = read.()
  end

  test "同集合二次撤下保留原回收记录，旧恢复和清理都拒绝新实例", f do
    first = withdraw(f.target, f.owner, f.id)
    release(f.target, f.owner)

    assert {:ok, %{done: true}} =
             UnbindPage.execute(f.target, f.attrs, f.owner, Ecto.UUID.generate())

    mirror_page(f.source, f.target, f.owner, f.id)
    release(f.target, f.owner)
    replacement = active_instance(f.target, f.id)

    refute Repo.exists?(
             from(t in CMS.Docs.Trash.memberships(f.target), where: t.article_id == ^f.id)
           )

    second = withdraw(f.target, f.owner, f.id)
    release(f.target, f.owner)
    refute second.trash_action_id == first.trash_action_id

    ids =
      Repo.all(
        from(t in DocsTrashedArticle,
          where: t.collection_id == ^f.target.docs_collection_id and t.article_id == ^f.id,
          order_by: t.id,
          select: t.binding_instance_id
        )
      )

    assert ids == [f.instance.id, replacement.id]
    assert {:ok, old} = CommunityTrashQuery.get(f.target, f.owner, first.trash_action_id)
    queue = queue!(f.target)
    public = Repo.get!(ArticlePublic, f.id)

    assert {:error, :binding_scope_mismatch} =
             RestoreWorkspaceNode.execute(
               f.target,
               queue.tree_lock_version,
               queue.queue_revision,
               old.id,
               old.record_revision,
               :restore_original,
               nil,
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:error, :binding_scope_mismatch} =
             PurgeWorkspaceTrash.execute(
               f.target,
               queue.queue_revision,
               old.id,
               f.owner,
               Ecto.UUID.generate()
             )

    assert active_instance(f.target, f.id) == replacement
    assert queue!(f.target) == queue
    assert Repo.get!(ArticlePublic, f.id) == public
    assert {:ok, current} = CommunityTrashQuery.get(f.target, f.owner, second.trash_action_id)

    assert {:ok, _} =
             RestoreWorkspaceNode.execute(
               f.target,
               queue.tree_lock_version,
               queue.queue_revision,
               current.id,
               current.record_revision,
               :restore_original,
               nil,
               f.owner,
               Ecto.UUID.generate()
             )

    assert active_instance(f.target, f.id) == replacement
    assert node(f.target, f.id, :draft)
  end

  defp active_instance(site, id) do
    Repo.one!(
      from(i in BindingInstance,
        where: i.community_id == ^site.id and i.article_id == ^id and is_nil(i.closed_at)
      )
    )
  end

  defp enable_subscriptions do
    key = :event_hub_live_scopes
    old = Application.fetch_env(:groupher_server, key)
    scopes = Application.get_env(:groupher_server, key, [])
    enabled = Enum.uniq(scopes ++ [:direct_mentions, :post_subscriptions])
    Application.put_env(:groupher_server, key, enabled)

    on_exit(fn ->
      case old do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end

      EventHub.install_registry!()
    end)

    EventHub.install_registry!()
  end

  defp publish_revision(f) do
    public = Repo.get!(ArticlePublic, f.id)

    assert {:ok, opened} =
             BeginEdit.execute(f.target, f.id, public.snapshot_id, f.owner, Ecto.UUID.generate())

    entries = [%{article_id: f.id, default_revision: opened.revision}]

    assert {:ok, _} =
             Enqueue.execute(
               f.target,
               queue!(f.target).queue_revision,
               entries,
               f.owner,
               Ecto.UUID.generate()
             )

    queue = queue!(f.target)
    member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: f.id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

    assert {:ok, _} =
             SaveQueue.execute(
               f.target,
               queue.queue_revision,
               f.id,
               copy.revision,
               %{title: "Shared revision"},
               f.owner,
               Ecto.UUID.generate()
             )

    command_id = release(f.target, f.owner)
    operation = Repo.get_by!(CommandReceipt, command_id: command_id).operation_ref

    scan =
      Repo.get_by!(EventHub.Model.Event, type: "subs_doc_release_scan", operation_ref: operation)

    assert {:ok, event} =
             EventHub.source_event(
               Subs.ResourceEvents.registry!(),
               scan.id,
               :subs_doc_release_scan,
               1
             )

    event
  end

  defp queue!(site) do
    assert {:ok, queue} = Queue.read(site)
    queue
  end

  defp release(site, owner) do
    command_id = Ecto.UUID.generate()
    assert {:ok, %{token: token}} = Impact.preview(site, owner)

    assert {:ok, _} =
             ReleaseQueue.execute(site, queue!(site).queue_revision, owner, command_id, token)

    command_id
  end

  defp node(site, id, stage) do
    Repo.get_by!(DocsTreeNode, collection_id: site.docs_collection_id, stage: stage, doc_id: id)
  end

  defp withdraw(site, owner, id) do
    queue = queue!(site)

    assert {:ok, removed} =
             DeleteWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               queue.queue_revision,
               node(site, id, :draft).node_id,
               nil,
               owner,
               Ecto.UUID.generate()
             )

    removed
  end

  defp mirror_page(source, target, owner, id) do
    group =
      Repo.get_by(DocsTreeNode,
        collection_id: target.docs_collection_id,
        stage: :draft,
        type: :group
      )

    parent =
      if group do
        group.node_id
      else
        tab = create_node(target, owner, %{type: :tab, title: "Docs"})

        group =
          create_node(target, owner, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

        group.node_id
      end

    attrs = %{
      article_id: id,
      source_community: source.slug,
      source_collection_id: source.docs_collection_id,
      parent_node_id: parent
    }

    assert {:ok, _} =
             MirrorPage.execute(
               target,
               queue!(target).tree_lock_version,
               attrs,
               owner,
               Ecto.UUID.generate()
             )
  end

  defp create_node(site, owner, attrs) do
    assert {:ok, node} =
             CreateWorkspaceNode.execute(
               site,
               queue!(site).tree_lock_version,
               attrs,
               owner,
               Ecto.UUID.generate()
             )

    node
  end
end
