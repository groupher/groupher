defmodule GroupherServer.CMS.Import.CommitSyncTest do
  @moduledoc """
  使用本仓库 docs/import/README.md 两次提交中同一条索引的变更片段。
  从清单回调开始验证同步，正文使用隔离的 Plate 测试数据。
  """

  use GroupherServer.TestMate, async: false

  alias CMS.Import.{Datasets, FlowHelpers, Staging}
  alias CMS.Import.Model.ContentMapping

  @first "1953b636fc0b91fa47eda9946d16f6a23236f526"
  @second "5f412dadc1606b1a044bdfdb644980feed89d67d"

  test "重复 A 零正文写入，B 复用文章与映射并推进正文基线" do
    FlowHelpers.secret()
    {:ok, actor} = db_insert(:user)
    {:ok, community} = db_insert(:community)

    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          community.slug => %{permissions: %{"doc.import" => true, "doc.queue.write" => true}}
        },
        community_permissions: %{}
      }
    )

    {:ok, site} = CMS.Docs.Collections.ensure_default(community)
    first = snapshot(@first, "import-refactor-plan.md")
    second = snapshot(@second, "roadmap/import-refactor-plan.md")
    assert {:ok, %{"articles" => created}} = sync(site, actor, first, "create")
    assert map_size(created) == 1

    mapping =
      Repo.get_by!(ContentMapping, collection_id: site.docs_collection_id, content_key: "intro")

    assert mapping.baseline["sourceRevision"] == @first

    assert {:ok, %{"articles" => repeated}} = sync(site, actor, first, "skip")
    assert repeated == %{}
    assert Repo.get!(ContentMapping, mapping.id) == mapping

    assert {:ok, %{"articles" => changed}} = sync(site, actor, second, "update")
    assert Map.keys(changed) == [mapping.article_id]
    updated = Repo.get!(ContentMapping, mapping.id)
    assert updated.article_id == mapping.article_id
    assert updated.baseline["sourceRevision"] == @second
    assert updated.baseline["localDigest"] == Datasets.digest(second.body.json)
    assert updated.baseline["localDigest"] != mapping.baseline["localDigest"]
    assert Repo.all_by(ContentMapping, collection_id: site.docs_collection_id) == [updated]
  end

  defp snapshot(revision, text) do
    body = mock_body_bag(mock_rich_text(text))
    digest = Datasets.digest(text)
    dataset = FlowHelpers.dataset() |> put_in(["source", "revision"], revision)
    [content] = dataset["contents"]
    content = %{content | "sourceDigest" => digest, "normalizedContentDigest" => digest}
    %{dataset: %{dataset | "contents" => [content]}, body: body, digest: digest}
  end

  defp sync(site, actor, snapshot, decision) do
    reviewed = FlowHelpers.review(site, actor, snapshot.dataset)
    selected = FlowHelpers.select(site, actor, reviewed, [FlowHelpers.target(site)])
    assert selected.plan["conflicts"] == []

    assert [%{"contentDecision" => ^decision}] =
             Enum.filter(selected.plan["operations"], &(&1["contentKey"] == "intro"))

    assert {:ok, _} =
             CMS.confirm_doc_import(site, selected.job_id, actor, %{
               plan_revision: selected.plan_revision,
               command_id: Ecto.UUID.generate(),
               decisions: []
             })

    [unit] = selected.plan["units"]
    id = unit["unitId"]
    revision = selected.plan_revision

    key = %{
      job_id: selected.job_id,
      phase: "apply",
      attempt: 1,
      unit_id: id,
      plan_revision: revision,
      instance_id: "import-#{selected.job_id}-apply-1-#{revision}-#{id}"
    }

    principal = FlowHelpers.principal()
    assert {:ok, claim} = CMS.claim_doc_import(principal, key)
    key = Map.merge(key, Map.take(claim, [:dataset_digest, :plan_digest]))

    if decision != "skip" do
      item = %{
        content_key: "intro",
        source_digest: snapshot.digest,
        body_bag: snapshot.body |> Jason.encode!() |> Jason.decode!()
      }

      items = [item]

      assert {:ok, _} =
               Staging.stage(
                 principal,
                 Map.merge(key, %{items: items, request_bytes: byte_size(Jason.encode!(items))})
               )
    end

    CMS.DocTree.Workflows.Import.apply(principal, key)
  end
end
