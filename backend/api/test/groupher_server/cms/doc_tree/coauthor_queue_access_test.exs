defmodule GroupherServer.Test.CMS.DocTree.CoauthorQueueAccessTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.CoAuthors.Commands.{CreateRequest, DecideRequest, RemoveMember}
  alias CMS.Articles.Commands.{ForkSnapshot, SaveWorkingCopy}

  alias CMS.DocTree.Commands.{
    ApproveQueue,
    BeginEdit,
    CreateWorkspaceNode,
    Enqueue,
    MergeQueue,
    QueueAccess,
    SaveQueue
  }

  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    Article,
    ArticleCoAuthor,
    ArticleWorkingCopy,
    CommandReceipt,
    DocsPublishApproval,
    DocsQueueArticle,
    DocsTreeNode
  }

  @permissions %{"article.read_draft" => true, "article.update" => true}

  test "queue save resolver distinguishes stale queue and copy revisions" do
    fixture = doc_with_queue_member()

    assert {:ok, %{working_copy: work, queue_revision: revision}} =
             QueueAccess.read_member(fixture.community, fixture.article_id, fixture.actor)

    args = %{
      community: fixture.community,
      article_id: fixture.article_id,
      queue_revision: revision - 1,
      working_copy_revision: work.revision,
      command_id: Ecto.UUID.generate(),
      cur_user: fixture.actor,
      title: "Local change"
    }

    assert {:error, %ErrorCat.Error{reason: :docs_queue_version_conflict}} =
             GroupherServerWeb.Resolvers.CMS.Docs.save_docs_queue_copy(nil, args, nil)

    assert {:error, %ErrorCat.Error{reason: :docs_queue_copy_revision_conflict}} =
             GroupherServerWeb.Resolvers.CMS.Docs.save_docs_queue_copy(
               nil,
               %{
                 args
                 | queue_revision: revision,
                   working_copy_revision: work.revision + 1,
                   command_id: Ecto.UUID.generate()
               },
               nil
             )

    assert Repo.get!(ArticleWorkingCopy, work.id).revision == work.revision
  end

  test "a site Queue editor can read and save another author's existing Queue member" do
    fixture = doc_with_queue_member()
    {:ok, editor} = db_insert(:user)

    member =
      Repo.insert!(
        CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
          community_id: fixture.community.id,
          user_id: editor.id,
          permissions: %{"doc.queue.write" => true, "doc.queue.preview" => true}
        })
      )

    assert {:ok, %{working_copy: work, queue_revision: revision}} =
             QueueAccess.read_member(fixture.community, fixture.article_id, editor)

    assert work.id == fixture.member.working_copy_id

    assert {:error, _} =
             CMS.DocTree.DefaultCopy.read(fixture.community, fixture.article_id, editor)

    assert {:ok, _} =
             SaveQueue.execute(
               fixture.community,
               revision,
               fixture.article_id,
               work.revision,
               %{title: "Site editor change"},
               editor,
               Ecto.UUID.generate()
             )

    member
    |> CMS.Model.CommunityAdmin.changeset(%{permissions: %{"doc.queue.preview" => true}})
    |> Repo.update!()

    assert {:error, _} = QueueAccess.read_member(fixture.community, fixture.article_id, editor)
  end

  test "co-author reads and saves the existing Queue copy for the granted Doc" do
    fixture = doc_with_queue_member()
    {coauthor, _member} = grant_coauthor(fixture)

    assert {:ok, %{queue_revision: queue_revision, working_copy: work}} =
             QueueAccess.read_member(fixture.community, fixture.article_id, coauthor)

    assert work.id == fixture.member.working_copy_id
    assert work.scope_type == :workspace

    save_command_id = Ecto.UUID.generate()

    assert {:ok, saved} =
             SaveQueue.execute(
               fixture.community,
               queue_revision,
               fixture.article_id,
               work.revision,
               %{title: "Co-author Queue edit"},
               coauthor,
               save_command_id
             )

    saved_queue_revision = saved.queue_revision
    saved_revision = saved.working_copy_revision
    assert saved_queue_revision > queue_revision
    assert saved_revision > work.revision
    assert Repo.get!(ArticleWorkingCopy, work.id).title == "Co-author Queue edit"

    save_receipt = Repo.get_by!(CommandReceipt, command_id: save_command_id)
    assert save_receipt.command == "docs.save_queue"
    assert save_receipt.resource_id == Integer.to_string(fixture.community.id)
    assert save_receipt.confirmation["operation"] == "docs.save_queue"

    assert save_receipt.confirmation["data"] == %{
             "community_id" => fixture.community.id,
             "collection_id" => fixture.community.docs_collection_id,
             "article_id" => fixture.article_id,
             "queue_revision" => saved_queue_revision,
             "working_copy_revision" => saved_revision
           }

    assert {:ok, ^saved} =
             SaveQueue.execute(
               fixture.community,
               queue_revision,
               fixture.article_id,
               work.revision,
               %{title: "Co-author Queue edit"},
               coauthor,
               save_command_id
             )

    assert {:error, _} =
             SaveQueue.execute(
               fixture.community,
               queue_revision,
               fixture.article_id,
               work.revision,
               %{title: "Changed intent with reused command id"},
               coauthor,
               save_command_id
             )

    merge_command_id = Ecto.UUID.generate()

    assert {:ok, merged} =
             MergeQueue.execute(
               fixture.community,
               saved_queue_revision,
               fixture.article_id,
               fixture.default_work.revision,
               saved_revision,
               %{},
               coauthor,
               merge_command_id
             )

    merge_receipt = Repo.get_by!(CommandReceipt, command_id: merge_command_id)
    assert merge_receipt.command == "docs.merge_queue"
    assert merge_receipt.resource_id == Integer.to_string(fixture.community.id)
    assert merge_receipt.confirmation["operation"] == "docs.merge_queue"

    assert merge_receipt.confirmation["data"] == %{
             "community_id" => fixture.community.id,
             "collection_id" => fixture.community.docs_collection_id,
             "article_id" => fixture.article_id,
             "queue_revision" => merged.queue_revision,
             "working_copy_revision" => merged.working_copy_revision
           }

    assert {:ok, ^merged} =
             MergeQueue.execute(
               fixture.community,
               saved_queue_revision,
               fixture.article_id,
               fixture.default_work.revision,
               saved_revision,
               %{},
               coauthor,
               merge_command_id
             )
  end

  test "co-author cannot read or save a Queue member from another Doc" do
    fixture = doc_with_queue_member()
    {coauthor, _member} = grant_coauthor(fixture)
    {:ok, queue} = Queue.read(fixture.community)

    parent_node_id =
      Repo.get_by!(DocsTreeNode,
        community_id: fixture.community.id,
        collection_id: fixture.community.docs_collection_id,
        stage: :draft,
        doc_id: fixture.article_id
      ).parent_node_id

    assert {:ok, other} =
             CreateWorkspaceNode.execute(
               fixture.community,
               queue.tree_lock_version,
               %{type: :page, title: "Unrelated Doc", parent_node_id: parent_node_id},
               fixture.actor,
               Ecto.UUID.generate()
             )

    other_work = Repo.get!(ArticleWorkingCopy, other.working_copy_id)

    assert {:error, _} =
             QueueAccess.read_member(fixture.community, other.article_id, coauthor)

    assert {:error, _} =
             SaveQueue.execute(
               fixture.community,
               queue.queue_revision,
               other.article_id,
               other_work.revision,
               %{title: "Unauthorized edit"},
               coauthor,
               Ecto.UUID.generate()
             )

    assert Repo.get!(ArticleWorkingCopy, other_work.id).title == other_work.title
  end

  test "co-author cannot use the granted Doc through another Community" do
    fixture = doc_with_queue_member()
    {coauthor, _member} = grant_coauthor(fixture)
    {:ok, other_community} = mock_community(fixture.actor)
    {:ok, other_community} = CMS.Docs.Collections.ensure_default(other_community)

    assert {:error, _} =
             QueueAccess.read_member(other_community, fixture.article_id, coauthor)

    assert {:error, _} =
             SaveQueue.execute(
               other_community,
               0,
               fixture.article_id,
               fixture.work.revision,
               %{title: "Wrong Community edit"},
               coauthor,
               Ecto.UUID.generate()
             )

    assert Repo.get!(ArticleWorkingCopy, fixture.work.id).title == fixture.work.title
  end

  test "co-author Queue read returns empty after the member is removed without creating a copy" do
    fixture = doc_with_queue_member()
    {coauthor, _member} = grant_coauthor(fixture)
    Repo.delete!(fixture.member)

    copies_before =
      Repo.all(
        from(copy in ArticleWorkingCopy,
          where: copy.article_id == ^fixture.article_id,
          order_by: copy.id,
          select: {copy.id, copy.scope_type, copy.scope_id}
        )
      )

    assert {:ok, nil} = QueueAccess.read_member(fixture.community, fixture.article_id, coauthor)

    assert Repo.all(
             from(copy in ArticleWorkingCopy,
               where: copy.article_id == ^fixture.article_id,
               order_by: copy.id,
               select: {copy.id, copy.scope_type, copy.scope_id}
             )
           ) == copies_before
  end

  test "Queue editor read requires read_draft even when a malformed grant retains update" do
    fixture = doc_with_queue_member()
    {coauthor, member} = grant_coauthor(fixture)

    Repo.update_all(
      from(row in ArticleCoAuthor, where: row.id == ^member.id),
      set: [permissions: %{"article.update" => true}]
    )

    assert {:error, _} = QueueAccess.read_member(fixture.community, fixture.article_id, coauthor)
  end

  test "Queue editor admission requires update even when the grant retains read_draft" do
    fixture = doc_with_queue_member()
    {coauthor, member} = grant_coauthor(fixture)

    Repo.update_all(
      from(row in ArticleCoAuthor, where: row.id == ^member.id),
      set: [permissions: %{"article.read_draft" => true}]
    )

    assert {:error, _} = QueueAccess.read_member(fixture.community, fixture.article_id, coauthor)

    assert {:error, _} =
             SaveQueue.execute(
               fixture.community,
               fixture.queue.queue_revision,
               fixture.article_id,
               fixture.work.revision,
               %{title: "Update permission missing"},
               coauthor,
               Ecto.UUID.generate()
             )

    assert Repo.get!(ArticleWorkingCopy, fixture.work.id).title == fixture.work.title
  end

  test "共同作者可编辑 D，不能通过通用入口修改 Q 或恢复历史" do
    fixture = doc_with_queue_member()
    {coauthor, _member} = grant_coauthor(fixture)

    assert {:ok, %{errors: [_ | _], data: nil}} =
             Absinthe.run(
               """
               query DefaultCopies($articleId: ID!, $community: String!) {
                 articleWorkingCopies(articleId: $articleId, community: $community) { id title }
               }
               """,
               GroupherServerWeb.Schema,
               variables: %{
                 "articleId" => fixture.article_id,
                 "community" => fixture.community.slug
               },
               context: %{cur_user: coauthor}
             )

    assert {:ok, %{data: %{"docsEditor" => %{"workingCopy" => %{"id" => id}}}}} =
             Absinthe.run(
               """
               query DocsEditor($articleId: ID!, $community: String!, $collectionId: ID!) {
                 docsEditor(articleId: $articleId, community: $community, collectionId: $collectionId) { workingCopy { id } }
               }
               """,
               GroupherServerWeb.Schema,
               variables: %{
                 "articleId" => fixture.article_id,
                 "community" => fixture.community.slug,
                 "collectionId" => fixture.community.docs_collection_id
               },
               context: %{cur_user: coauthor}
             )

    assert id == fixture.default_work.id

    save_query = """
    mutation SaveDefaultDocCopy(
      $articleId: ID!,
      $workingCopyId: ID!,
      $revision: Int!,
      $community: String!,
      $commandId: ID!
    ) {
      saveWorkingCopy(
        articleId: $articleId,
        workingCopyId: $workingCopyId,
        revision: $revision,
        community: $community,
        title: "Default draft",
        commandId: $commandId
      ) { id title }
    }
    """

    mutation_result =
      :user
      |> simu_conn(coauthor)
      |> post("/graphql",
        query: save_query,
        variables: %{
          articleId: fixture.article_id,
          workingCopyId: fixture.default_work.id,
          revision: fixture.default_work.revision,
          community: fixture.community.slug,
          commandId: Ecto.UUID.generate()
        }
      )
      |> json_response(200)

    assert %{"data" => %{"saveWorkingCopy" => %{"id" => ^id, "title" => "Default draft"}}} =
             mutation_result

    assert {:error, _} =
             SaveWorkingCopy.execute(
               Repo.get!(Article, fixture.article_id),
               fixture.community,
               fixture.work.id,
               %{title: "Forbidden queue edit"},
               fixture.work.revision,
               coauthor,
               Ecto.UUID.generate()
             )

    assert {:ok, %{working_copy_id: ^id}} =
             BeginEdit.execute(
               fixture.community,
               fixture.article_id,
               fixture.public_snapshot_id,
               coauthor,
               Ecto.UUID.generate()
             )

    assert {:error, _} =
             ForkSnapshot.execute(
               fixture.public_snapshot_id,
               fixture.community,
               :default,
               fixture.article_id,
               coauthor,
               Ecto.UUID.generate()
             )

    assert {:error, _} =
             CMS.DocTree.Commands.RestoreSnapshot.execute(
               fixture.community,
               fixture.article_id,
               fixture.public_snapshot_id,
               fixture.default_work.id,
               fixture.default_work.revision,
               coauthor,
               Ecto.UUID.generate()
             )

    assert Repo.get!(ArticleWorkingCopy, fixture.default_work.id).title == "Default draft"
    assert Repo.get!(ArticleWorkingCopy, fixture.work.id).title == fixture.work.title
  end

  test "只读授权能读取 D，不能创建或保存 D，也不能读取 Q" do
    fixture = doc_with_queue_member()
    {reader, _member} = grant_coauthor(fixture, %{"article.read_draft" => true})
    id = fixture.default_work.id

    assert {:ok, %{working_copy: %{id: ^id}}} =
             CMS.DocTree.DefaultCopy.read(fixture.community, fixture.article_id, reader)

    assert {:error, _} = save_default(fixture, reader, Ecto.UUID.generate())
    assert {:error, _} = QueueAccess.read_member(fixture.community, fixture.article_id, reader)

    assert {:error, _} =
             BeginEdit.execute(
               fixture.community,
               fixture.article_id,
               fixture.public_snapshot_id,
               reader,
               Ecto.UUID.generate()
             )
  end

  test "共同作者可以创建全局 D，撤权后拒绝读取、保存和重放" do
    {community, public, _, owner} = mock_article(:doc)
    fixture = %{community: community, article_id: public.id, actor: owner}
    {editor, member} = grant_coauthor(fixture)
    command = Ecto.UUID.generate()

    assert {:ok, %{working_copy: nil}} =
             CMS.DocTree.DefaultCopy.read(community, public.id, editor)

    assert {:ok, opened} =
             BeginEdit.execute(community, public.id, public.snapshot_id, editor, command)

    default = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
    fixture = Map.put(fixture, :default_work, default)
    assert {:ok, nil} = QueueAccess.read_member(community, public.id, editor)
    {:ok, other} = CMS.Docs.Collections.create(community, %{slug: "other", title: "Other"})

    assert {:ok, %{working_copy: %{id: id}}} =
             CMS.DocTree.DefaultCopy.read(other, public.id, editor)

    assert id == default.id
    assert {:ok, nil} = QueueAccess.read_member(other, public.id, editor)

    save_command = Ecto.UUID.generate()
    assert {:ok, saved} = save_default(fixture, editor, save_command)
    assert {:ok, ^saved} = save_default(fixture, editor, save_command)
    assert {:error, _} = save_default(fixture, owner, Ecto.UUID.generate())

    assert {:ok, _} =
             RemoveMember.execute(
               Repo.get!(Article, public.id),
               member.id,
               member.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:error, _} = CMS.DocTree.DefaultCopy.read(community, public.id, editor)

    assert {:error, _} =
             BeginEdit.execute(community, public.id, public.snapshot_id, editor, command)

    assert {:error, _} = save_default(fixture, editor, save_command)

    assert {:error, _} =
             save_default(%{fixture | default_work: saved}, editor, Ecto.UUID.generate())

    assert Repo.get!(ArticleWorkingCopy, default.id).revision == saved.revision
  end

  test "co-author body access does not grant Enqueue or Queue Release" do
    fixture = doc_with_queue_member()
    {coauthor, _member} = grant_coauthor(fixture)

    assert {:error, _} =
             Enqueue.execute(
               fixture.community,
               fixture.queue.queue_revision,
               [%{article_id: fixture.article_id, default_revision: fixture.work.revision}],
               coauthor,
               Ecto.UUID.generate()
             )

    assert {:error, _} =
             CMS.DocTree.Commands.ReleaseQueue.execute(
               fixture.community,
               fixture.queue.queue_revision,
               coauthor,
               Ecto.UUID.generate()
             )

    draft_nodes_before =
      Repo.all(
        from(node in DocsTreeNode,
          where:
            node.community_id == ^fixture.community.id and
              node.collection_id == ^fixture.community.docs_collection_id and
              node.stage == :draft,
          order_by: node.node_id,
          select: node.node_id
        )
      )

    assert {:error, _} =
             CreateWorkspaceNode.execute(
               fixture.community,
               fixture.queue.tree_lock_version,
               %{type: :group, title: "Unauthorized Queue tree change"},
               coauthor,
               Ecto.UUID.generate()
             )

    assert Repo.all(
             from(node in DocsTreeNode,
               where:
                 node.community_id == ^fixture.community.id and
                   node.collection_id == ^fixture.community.docs_collection_id and
                   node.stage == :draft,
               order_by: node.node_id,
               select: node.node_id
             )
           ) == draft_nodes_before

    assert {:error, _} =
             ApproveQueue.execute(
               fixture.community,
               fixture.queue.queue_revision,
               coauthor,
               Ecto.UUID.generate()
             )

    refute Repo.exists?(
             from(approval in DocsPublishApproval,
               where:
                 approval.community_id == ^fixture.community.id and
                   approval.collection_id == ^fixture.community.docs_collection_id
             )
           )
  end

  test "removing the co-author revokes Queue read and save admission" do
    fixture = doc_with_queue_member()
    {coauthor, member} = grant_coauthor(fixture)

    assert {:ok, _} =
             RemoveMember.execute(
               Repo.get!(Article, fixture.article_id),
               member.id,
               member.revision,
               fixture.actor,
               Ecto.UUID.generate()
             )

    assert {:error, _} = QueueAccess.read_member(fixture.community, fixture.article_id, coauthor)

    assert {:error, _} =
             SaveQueue.execute(
               fixture.community,
               fixture.queue.queue_revision,
               fixture.article_id,
               fixture.work.revision,
               %{title: "Edit after removal"},
               coauthor,
               Ecto.UUID.generate()
             )

    assert Repo.get!(ArticleWorkingCopy, fixture.work.id).title == fixture.work.title
  end

  defp save_default(fixture, actor, command) do
    SaveWorkingCopy.execute(
      Repo.get!(Article, fixture.article_id),
      fixture.community,
      fixture.default_work.id,
      %{title: "Shared default"},
      fixture.default_work.revision,
      actor,
      command
    )
  end

  defp grant_coauthor(fixture, permissions \\ @permissions) do
    article = Repo.get!(Article, fixture.article_id) |> Repo.preload(:author)
    {:ok, coauthor} = db_insert(:user)

    assert {:ok, request} =
             CreateRequest.execute(
               article,
               coauthor,
               :invite,
               permissions,
               fixture.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, {_decided, member}} =
             DecideRequest.execute(
               article,
               request.id,
               request.revision,
               :accept,
               permissions,
               coauthor,
               Ecto.UUID.generate()
             )

    {coauthor, member}
  end

  defp doc_with_queue_member do
    {community, public, _, actor} = mock_article(:doc)

    assert {:ok, opened} =
             BeginEdit.execute(
               community,
               public.id,
               public.snapshot_id,
               actor,
               Ecto.UUID.generate()
             )

    work = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
    assert {:ok, queue} = Queue.read(community)

    assert {:ok, _} =
             Enqueue.execute(
               community,
               queue.queue_revision,
               [%{article_id: public.id, default_revision: work.revision}],
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(community)
    member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: public.id)

    %{
      community: community,
      actor: actor,
      article_id: public.id,
      public_snapshot_id: public.snapshot_id,
      default_work: work,
      queue: queue,
      member: member,
      work: Repo.get!(ArticleWorkingCopy, member.working_copy_id)
    }
  end
end
