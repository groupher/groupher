Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.DocReleaseTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Performance}
  alias CMS.DocTree.Commands.{CreateWorkspaceNode, Enqueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{Article, ArticleBinding, ArticleWorkingCopy, DocsRelease}
  alias Performance.SqlCase
  alias Test.ArticleContentFixture

  @moduletag :performance
  @tag scenario_case: "doc.publish/queue-release"
  test "releases an isolated queued draft through GraphQL and replays the same command" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = ArticleContentFixture.community(owner)
    {:ok, community} = CMS.Docs.Collections.ensure_default(community)
    tab = create_node(community, owner, %{type: :tab, title: "Docs"})

    group =
      create_node(community, owner, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

    draft =
      create_node(community, owner, %{
        type: :page,
        title: "Scenario publication",
        parent_node_id: group.node_id
      })

    article = Repo.get!(Article, draft.article_id)
    work = Repo.get!(ArticleWorkingCopy, draft.working_copy_id)

    assert {:ok, saved} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               article,
               community,
               work.id,
               %{
                 title: "Scenario publication",
                 body_bag: mock_body_bag(mock_rich_text("Publication body"))
               },
               work.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(community)

    assert {:ok, _} =
             Enqueue.execute(
               community,
               queue.queue_revision,
               [%{article_id: article.id, default_revision: saved.revision}],
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, queued} = Queue.read(community)
    refute "Scenario publication" in public_page_titles(community)

    variables = %{
      community: community.slug,
      collectionId: community.docs_collection_id,
      queueRevision: queued.queue_revision,
      commandId: Ecto.UUID.generate()
    }

    conn = simu_conn(:user, owner)
    {first_data, first_sample} = SqlCase.request(conn, "ReleaseDocsQueue", variables)
    {replay_data, replay_sample} = SqlCase.request(conn, "ReleaseDocsQueue", variables)

    assert %{"releaseDocsQueue" => %{"releaseId" => release_id, "queueRevision" => revision}} =
             first_data

    assert revision > queued.queue_revision
    assert replay_data == first_data
    assert Repo.get!(DocsRelease, release_id).sealed

    assert Repo.aggregate(from(r in DocsRelease, where: r.community_id == ^community.id), :count) ==
             1

    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    guest_path = %{community: community.slug, thread: "DOC", innerId: to_string(binding.inner_id)}
    public = gq_query(simu_conn(:guest), SqlCase.document("Doc"), %{article: guest_path})
    assert %{"title" => "Scenario publication", "body" => %{"html" => html}} = public
    assert html =~ "Publication body"
    assert "Scenario publication" in public_page_titles(community)

    key = "doc.publish/queue-release"
    SqlCase.publish(key, first_sample, %{identity: "owner", size: 1, attempt: "first"})
    SqlCase.publish(key, replay_sample, %{identity: "owner", size: 1, attempt: "replay"})
  end

  defp public_page_titles(community) do
    variables = %{community: community.slug, collectionId: community.docs_collection_id}
    result = gq_query(simu_conn(:guest), SqlCase.document("DocPublicTree"), variables)

    for tab <- result["tabs"], group <- tab["groups"], page <- group["pages"] do
      page["title"]
    end
  end

  defp create_node(community, owner, attrs) do
    assert {:ok, queue} = Queue.read(community)

    assert {:ok, node} =
             CreateWorkspaceNode.execute(
               community,
               queue.tree_lock_version,
               attrs,
               owner,
               Ecto.UUID.generate()
             )

    node
  end
end
