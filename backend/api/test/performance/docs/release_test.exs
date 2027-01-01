Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.DocReleaseTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Performance}
  alias CMS.DocTree.Commands.{CreateWorkspaceNode, Enqueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{Article, ArticleBinding, ArticleWorkingCopy, DocsRelease}
  alias Performance.{SqlCapture, SqlCase}
  alias Test.ArticleContentFixture

  @moduletag :performance
  @tag scenario_case: "doc.publish/queue-release"
  @tag timeout: 180_000
  test "measures first publication and replay at three queue sizes" do
    Enum.reduce([1, 10, 50], nil, &measure/2)
  end

  defp measure(size, previous) do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = ArticleContentFixture.community(owner)
    {:ok, community} = CMS.Docs.Collections.ensure_default(community)
    tab = create_node(community, owner, %{type: :tab, title: "Docs"})

    group =
      create_node(community, owner, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

    members = Enum.map(1..size, &prepare_page(community, owner, group, &1))

    assert {:ok, queue} = Queue.read(community)

    assert {:ok, _} =
             Enqueue.execute(
               community,
               queue.queue_revision,
               members,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, queued} = Queue.read(community)
    assert public_page_titles(community) == []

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

    binding =
      Repo.get_by!(ArticleBinding,
        article_id: List.last(members).article_id,
        community_id: community.id
      )

    guest_path = %{community: community.slug, thread: "DOC", innerId: to_string(binding.inner_id)}
    {data, detail} = SqlCase.request(simu_conn(:guest), "Doc", %{article: guest_path})

    {tree_data, tree} =
      SqlCase.request(simu_conn(:guest), "DocPublicTree", %{
        community: community.slug,
        collectionId: community.docs_collection_id
      })

    assert detail.status == "collected" and tree.status == "collected"
    assert %{"doc" => %{"title" => title, "body" => %{"html" => html}}} = data
    assert title == "Scenario publication #{size}"
    assert html =~ "Publication body"

    assert Enum.sort(titles(tree_data["docPublicTree"])) ==
             Enum.sort(for i <- 1..size, do: "Scenario publication #{i}")

    {pre, [%{verb: "BEGIN"} | rest]} =
      Enum.split_while(first_sample.queries, &(&1.verb != "BEGIN"))

    {tx, [%{verb: "COMMIT"} | post]} = Enum.split_while(rest, &(&1.verb != "COMMIT"))
    assert SqlCapture.counts(first_sample.queries)["transactions"] == 2

    metrics = %{
      "pre-tx-sql" => length(pre),
      "tx-sql" => length(tx) + 2,
      "tx-select" => SqlCapture.counts(tx)["select-count"],
      "post-tx-sql" => length(post),
      "guest-doc-sql" => length(detail.queries),
      "guest-tree-sql" => length(tree.queries),
      "guest-doc-us" => detail.elapsedUs,
      "guest-tree-us" => tree.elapsedUs
    }

    metrics = Map.merge(metrics, growth(previous, size, metrics["tx-sql"]))
    key = "doc.publish/queue-release"

    SqlCase.publish(
      key,
      first_sample,
      %{identity: "owner", size: size, attempt: "first"},
      metrics
    )

    SqlCase.publish(key, replay_sample, %{identity: "owner", size: size, attempt: "replay"})
    {size, metrics["tx-sql"]}
  end

  # 相邻规模的线性估算，只用于报告，不设预算。
  defp growth(nil, _, _), do: %{}

  defp growth({n, count}, size, total) do
    slope = (total - count) / (size - n)

    %{
      "tx-from-size" => n,
      "tx-sql-per-page" => slope,
      "tx-fixed-estimate" => total - size * slope
    }
  end

  defp prepare_page(community, owner, group, index) do
    draft =
      create_node(community, owner, %{
        type: :page,
        title: "Scenario publication #{index}",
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
                 title: "Scenario publication #{index}",
                 body_bag: mock_body_bag(mock_rich_text("Publication body"))
               },
               work.revision,
               owner,
               Ecto.UUID.generate()
             )

    %{article_id: article.id, default_revision: saved.revision}
  end

  defp public_page_titles(community) do
    result =
      gq_query(simu_conn(:guest), SqlCase.document("DocPublicTree"), %{
        community: community.slug,
        collectionId: community.docs_collection_id
      })

    titles(result)
  end

  defp titles(result) do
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
