defmodule GroupherServer.Test.CMS.Articles.DocPublicationBatchTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Articles.{Body, Numbering, Public}
  alias CMS.Articles.WorkingCopy.Snapshotter
  alias CMS.DocTree.Commands.BeginEdit

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    ArticleSnapshot,
    CommunityInnerIdCounter
  }

  setup do
    {site, first, _, actor} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, actor)
    {_, third, _, _} = mock_article(:doc, site, actor)
    docs = [first, second, third]
    ids = Enum.map(docs, & &1.id)

    pairs =
      for doc <- docs do
        {Repo.get!(Article, doc.id), Repo.get!(ArticleSnapshot, doc.snapshot_id)}
      end

    resources =
      for {article, snapshot} <- pairs do
        %{
          row: %{article: article},
          snapshot: Repo.preload(snapshot, :body),
          candidate: %{body: Body.document(snapshot)},
          previous: Repo.get!(ArticlePublic, article.id)
        }
      end

    %{site: site, actor: actor, resources: resources, ids: ids, now: DateTime.utc_now(:second)}
  end

  test "空批次不读写计数器或公开头", ctx do
    assert {:ok, []} = Numbering.assign_binding_inner_ids([])
    assert {:ok, []} = Public.select_snapshots([], ctx.actor, ctx.now)
  end

  test "批量初始化只补缺失统计，保留已有计数和修订，重放不重复写入", ctx do
    [first, second, third] = ctx.ids
    articles = Enum.map(ctx.resources, & &1.row.article)
    assert {:ok, :pass} = CMS.ArticleStats.initialize_batch([])
    assert {:ok, _} = CMS.ArticleStats.increment_views(:doc, first)
    existing = Repo.get_by!(CMS.Model.ArticleStats, thread: :doc, article_id: first)

    for id <- [second, third] do
      if row = Repo.get_by(CMS.Model.ArticleStats, thread: :doc, article_id: id) do
        Repo.delete!(row)
      end
    end

    assert {:ok, :pass} =
             Repo.transact(fn -> CMS.ArticleStats.initialize_batch(Enum.reverse(articles)) end)

    rows = Enum.map(ctx.ids, &Repo.get_by!(CMS.Model.ArticleStats, thread: :doc, article_id: &1))
    assert [^existing, fresh, another] = rows

    for row <- [fresh, another] do
      assert row.views == 0
      assert row.views_revision == 0
      assert row.comments_count == 0
      assert row.comments_revision == 1
      assert row.comments_participants == []
    end

    assert {:ok, :pass} = Repo.transact(fn -> CMS.ArticleStats.initialize_batch(articles) end)

    assert Enum.map(ctx.ids, &Repo.get_by!(CMS.Model.ArticleStats, thread: :doc, article_id: &1)) ==
             rows
  end

  test "按文章身份分配连续编号，保留已有编号且重放不推进计数器", ctx do
    {:ok, peer} = mock_community(ctx.actor)

    assert {:ok, :pass} =
             Repo.transact(fn ->
               bindings =
                 for id <- ctx.ids do
                   %ArticleBinding{}
                   |> ArticleBinding.changeset(%{community_id: peer.id, article_id: id})
                   |> Repo.insert!()
                 end

               {:ok, existing} = Numbering.assign_binding_inner_id(hd(bindings))
               next = Repo.get!(CommunityInnerIdCounter, peer.id).next_inner_id
               inputs = [existing | tl(bindings)] |> Enum.reverse()
               assert {:ok, assigned} = Numbering.assign_binding_inner_ids(inputs)
               assert Enum.map(assigned, & &1.id) == Enum.map(inputs, & &1.id)
               by_id = Map.new(assigned, &{&1.article_id, &1})
               assert by_id[existing.article_id].inner_id == existing.inner_id

               for {id, offset} <- Enum.with_index(Enum.sort(tl(ctx.ids))) do
                 assert by_id[id].inner_id == next + offset
                 assert Repo.get!(ArticleBinding, by_id[id].id).inner_id == next + offset
               end

               assert {:ok, ^assigned} =
                        Numbering.assign_binding_inner_ids(assigned)

               assert Repo.get!(CommunityInnerIdCounter, peer.id).next_inner_id == next + 2
               {:ok, :pass}
             end)
  end

  test "拒绝重复身份与跨社区混批，计数器不推进", ctx do
    [first, second | _] = ctx.ids
    binding = Repo.get_by!(ArticleBinding, article_id: first, community_id: ctx.site.id)
    other = Repo.get_by!(ArticleBinding, article_id: second, community_id: ctx.site.id)
    counter = Repo.get!(CommunityInnerIdCounter, ctx.site.id)

    assert {:ok, :pass} =
             Repo.transact(fn ->
               assert {:error, _} = Numbering.assign_binding_inner_ids([binding, binding])

               assert {:error, _} =
                        Numbering.assign_binding_inner_ids([
                          binding,
                          %{other | community_id: ctx.site.id + 1}
                        ])

               assert Repo.get!(CommunityInnerIdCounter, ctx.site.id) == counter
               {:ok, :pass}
             end)
  end

  test "首次公开与重新选版混批，按输入顺序返回完整正文", ctx do
    [first | _] = ctx.ids
    Repo.delete!(Repo.get!(ArticlePublic, first))
    resources = [%{hd(ctx.resources) | previous: nil} | tl(ctx.resources)]

    assert {:ok, selected} =
             Repo.transact(fn ->
               Public.select_snapshots(Enum.reverse(resources), ctx.actor, ctx.now)
             end)

    assert Enum.map(selected, & &1.article_id) == Enum.reverse(ctx.ids)

    for {resource, result} <- Enum.zip(Enum.reverse(resources), selected) do
      snapshot = resource.snapshot
      assert result.snapshot_id == snapshot.id
      assert result.published_by_id == ctx.actor.id
      assert {:ok, public} = Public.body(result)
      assert public == CMS.Articles.Body.document(snapshot)
      assert {:ok, {stored, _}} = Public.current(resource.row.article.id)
      assert stored == result
    end
  end

  test "选版身份错配拒绝整批，公开头和正文均不变", ctx do
    [first, second | _] = ctx.resources
    before = Enum.map(ctx.ids, &Public.current/1)

    assert {:error, :snapshot_owner_mismatch} =
             Repo.transact(fn ->
               Public.select_snapshots(
                 [first, %{second | snapshot: first.snapshot}],
                 ctx.actor,
                 ctx.now
               )
             end)

    assert Enum.map(ctx.ids, &Public.current/1) == before
  end

  test "同篇旧正文错配新快照时，整批拒绝且公开头、正文和修订均不变", ctx do
    [first, second | _] = Enum.sort_by(ctx.resources, & &1.row.article.id)
    article = second.row.article

    assert {:ok, opened} =
             BeginEdit.execute(
               ctx.site,
               article.id,
               second.snapshot.id,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               ctx.site,
               opened.working_copy_id,
               %{body_bag: mock_body_bag(mock_rich_text("新版本正文"))},
               opened.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, snapshot} =
             Repo.transact(fn ->
               Snapshotter.freeze_in_transaction(
                 opened.working_copy_id,
                 saved.revision,
                 ctx.actor,
                 Ecto.UUID.generate()
               )
             end)

    snapshot = Repo.preload(snapshot, :body)
    refute snapshot.id == second.snapshot.id
    refute Body.document(snapshot) == second.candidate.body

    before =
      Enum.map(ctx.ids, &{Public.current(&1), Repo.get!(Article, &1).doc_publication_revision})

    assert {:error, :snapshot_owner_mismatch} =
             Repo.transact(fn ->
               Public.select_snapshots(
                 [first, %{second | snapshot: snapshot}],
                 ctx.actor,
                 ctx.now
               )
             end)

    assert Enum.map(
             ctx.ids,
             &{Public.current(&1), Repo.get!(Article, &1).doc_publication_revision}
           ) ==
             before
  end

  test "回滚同时撤销公开头、正文和修订推进", ctx do
    [first | _] = ctx.ids
    Repo.delete!(Repo.get!(ArticlePublic, first))
    revision = Repo.get!(Article, first).doc_publication_revision

    assert {:error, :rollback} =
             Repo.transact(fn ->
               resources = [%{hd(ctx.resources) | previous: nil} | tl(ctx.resources)]
               assert {:ok, _} = Public.select_snapshots(resources, ctx.actor, ctx.now)
               assert {:ok, _} = Public.current(first)
               assert Repo.get!(Article, first).doc_publication_revision == revision + 1
               {:error, :rollback}
             end)

    assert {:error, :public_not_found} = Public.current(first)
    assert Repo.get!(Article, first).doc_publication_revision == revision
  end
end
