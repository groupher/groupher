defmodule GroupherServer.CMS.Docs.ReviewBatchTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{AlertWall, ReviewBot}
  alias AlertWall.Model.{Action, Item}
  alias CMS.DocTree.Publish.ContentState

  alias CMS.Model.{
    Article,
    ArticleAssetRef,
    ArticleLifecycle,
    ArticlePublic,
    ArticleSnapshot,
    ArtimentReview,
    CommunityAsset
  }

  alias CMS.Outbox.Event
  alias CMS.Review.RequestSubmission

  setup do
    {site, first, _, actor} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, actor)
    {_, outside, _, _} = mock_article(:doc, site, actor)
    assert {:ok, configs} = ReviewBot.configs_for_target(nil, :article)

    entries =
      for {doc, trigger} <- [{second, :edit}, {first, :publish}] do
        article = Repo.get!(Article, doc.id)
        public = Repo.get!(ArticlePublic, doc.id)
        snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id)
        lifecycle = Repo.get_by!(ArticleLifecycle, article_id: doc.id)
        assert {:ok, candidate} = ContentState.load(snapshot)

        {%{row: %{article: article}, snapshot: snapshot, candidate: candidate}, lifecycle,
         trigger}
      end

    %{
      site: site,
      entries: entries,
      configs: configs,
      outside: outside,
      operation: Ecto.UUID.generate()
    }
  end

  test "同批保留各篇审核文本、触发类型和事件身份，失效范围仅限本批", ctx do
    [{first, _, _}, {second, _, _}] = ctx.entries
    ids = [first.row.article.id, second.row.article.id]
    old = Enum.map(ids, &Repo.get_by!(ArtimentReview, article_id: &1))
    outside = Repo.get_by!(ArtimentReview, article_id: ctx.outside.id)
    items = Enum.map([hd(ids), hd(ids) <> ":platform", List.last(ids)], &wall_item/1)
    untouched = wall_item(ctx.outside.id)

    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               RequestSubmission.register_docs_batch_in_transaction(
                 ctx.entries,
                 ctx.configs,
                 ctx.operation
               )
             end)

    for previous <- old do
      changed = Repo.get!(ArtimentReview, previous.id)
      assert changed.replaced_at && changed.outdated_at
      assert changed.payload == %{}
    end

    assert Repo.get!(ArtimentReview, outside.id) == outside
    assert Repo.get!(Item, untouched.id) == untouched

    for item <- items do
      assert Repo.get!(Item, item.id).status == :superseded
      assert [%{action: :supersede}] = Repo.all_by(Action, item_id: item.id, action: :supersede)
    end

    for {resource, _, trigger} <- ctx.entries do
      id = resource.row.article.id
      request = Repo.get_by!(ArtimentReview, article_id: id, operation_ref: ctx.operation)
      assert request.policy_snapshot["trigger"] == Atom.to_string(trigger)
      assert request.payload["text"]["title"] == resource.snapshot.title
      assert request.payload["text"]["body"] == resource.candidate.body.plain_text
      assert request.payload["images"] == []

      assert [%{operation_ref: operation, data: %{"request_id" => request_id}}] =
               Repo.all_by(Event, event: "cms.artiment_review", resource_id: request.id)

      assert operation == ctx.operation
      assert request_id == request.id
    end
  end

  test "图片按快照分别排序，保留版本，排除附件和归档资源", ctx do
    [{first, _, _}, {second, _, _}] = ctx.entries

    inputs = [
      {1, :inline, :active},
      {0, :cover, :active},
      {2, :attachment, :active},
      {3, :inline, :archived}
    ]

    for {position, usage, status} <- inputs do
      asset =
        %CommunityAsset{}
        |> CommunityAsset.changeset(%{
          community_id: ctx.site.id,
          url: "https://assets.example/#{Ecto.UUID.generate()}.png",
          size_bytes: 64,
          asset_type: :image,
          status: status,
          content_hash: "version-#{position}"
        })
        |> Repo.insert!()

      Repo.insert!(%ArticleAssetRef{
        snapshot_id: first.snapshot.id,
        community_id: ctx.site.id,
        asset_id: asset.id,
        usage: usage,
        position: position
      })
    end

    assert {:ok, images} =
             CMS.Review.Media.article_snapshot_images_batch([
               second.snapshot.id,
               first.snapshot.id
             ])

    assert images[first.snapshot.id] ==
             CMS.Review.Media.article_snapshot_images(first.snapshot.id)

    assert Enum.map(images[first.snapshot.id], & &1.immutable_version) == ~w(version-0 version-1)
    refute Map.has_key?(images, second.snapshot.id)
  end

  test "错配或整批回滚时，旧审核、告警和事件保持原状态", ctx do
    [{resource, lifecycle, _}, {other, _, _}] = ctx.entries
    id = resource.row.article.id
    old = Repo.get_by!(ArtimentReview, article_id: id)
    item = wall_item(id)
    invalid = [{resource, lifecycle, :edit}, {other, lifecycle, :edit}]

    assert {:error, _} =
             Repo.transact_result(fn ->
               RequestSubmission.register_docs_batch_in_transaction(
                 invalid,
                 ctx.configs,
                 ctx.operation
               )
             end)

    assert {:error, :rollback} =
             Repo.transact_result(fn ->
               assert {:ok, :pass} =
                        RequestSubmission.register_docs_batch_in_transaction(
                          ctx.entries,
                          ctx.configs,
                          ctx.operation
                        )

               {:error, :rollback}
             end)

    assert Repo.get!(ArtimentReview, old.id) == old
    assert Repo.get!(Item, item.id) == item
    assert Repo.all_by(ArtimentReview, operation_ref: ctx.operation) == []
    assert Repo.all_by(Event, operation_ref: ctx.operation) == []
  end

  test "撤下只失效指定文章及其作用域，重复调用不重复登记告警动作", ctx do
    ids = Enum.map(ctx.entries, fn {resource, _, _} -> resource.row.article.id end)
    item = wall_item(hd(ids) <> ":community:1")
    other = wall_item(ctx.outside.id)

    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               assert {:ok, :pass} =
                        RequestSubmission.mark_docs_changed_batch_in_transaction(
                          ids,
                          ctx.operation
                        )

               RequestSubmission.mark_docs_changed_batch_in_transaction(ids, ctx.operation)
             end)

    assert [%{action: :supersede}] = Repo.all_by(Action, item_id: item.id, action: :supersede)
    assert Repo.get!(Item, other.id) == other

    for id <- ids do
      assert %{payload: %{}, outdated_at: %DateTime{}, replaced_at: %DateTime{}} =
               Repo.get_by!(ArtimentReview, article_id: id)
    end
  end

  defp wall_item(id) do
    attrs = %{
      owner: :cms,
      target_type: :article,
      target_id: id,
      community_id: nil,
      ai_source_ref: nil,
      sus_notes: [],
      summary: "review"
    }

    assert {:ok, item} =
             Repo.transact_result(fn ->
               AlertWall.add_in_transaction(attrs, Ecto.UUID.generate())
             end)

    item
  end
end
