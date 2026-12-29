defmodule GroupherServer.Test.CMS.WidgetItemEditsTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Article, ArticleWorkingCopy, CommentAssetRef, PageAnnotation}
  alias CMS.Widgets.ItemEdits

  setup do
    {community, post, _, user} = mock_article(:post)
    origin = "https://host.example"

    {:ok, widget} =
      CMS.save_widget_installation(community, user, %{allowed_origins: [origin], enabled: true})

    rect = %{"left" => 10, "top" => 20, "width" => 200, "height" => 100}
    box = %{"x" => 0.0, "y" => 0.0, "width" => 0.5, "height" => 0.5}

    anchor = %{
      "type" => "region",
      "inner" => box,
      "region" => %{
        "containerViewport" => rect,
        "outerViewport" => rect,
        "innerViewport" => %{"left" => 5, "top" => 8, "width" => 120, "height" => 60}
      }
    }

    other = %{"id" => "point", "note" => "Another mark", "anchor" => %{"type" => "point"}}

    source = %{
      widget_id: widget.id,
      public_id: widget.public_id,
      origin: origin,
      path: "/cart",
      annotations: [%{"id" => "box", "note" => "Area", "anchor" => anchor}, other]
    }

    path = %{
      community: community.slug,
      thread: :post,
      inner_id: to_string(article_inner_id(post, community))
    }

    {:ok, %{community: community, user: user, post: post, source: source, path: path}}
  end

  defp reply(ctx, additions \\ %{}) do
    {:ok, %{comment: reply}} =
      CMS.Comments.Commands.Create.widget_comment(
        %{ctx.post | community: ctx.community},
        mock_comment("Initial reply body"),
        ctx.user,
        Ecto.UUID.generate(),
        Map.merge(ctx.source, additions)
      )

    {reply, %{article: ctx.path, comment_inner_id: to_string(reply.inner_id)}}
  end

  defp save(ctx, reply, version, command, edits) do
    CMS.Comments.Commands.Update.execute(
      reply,
      mock_comment("Updated reply body"),
      version,
      ctx.user,
      command,
      ctx.community,
      [],
      edits
    )
  end

  defp file(ctx, target, type, id, command, filename) do
    attrs = %{filename: filename, mime_type: "image/png", size_bytes: 80}
    {:ok, intent} = ItemEdits.upload(ctx.user, ctx.community, target, type, id, command, attrs)
    [encoded, _signature] = String.split(intent.capability, ".")
    payload = encoded |> Base.url_decode64!(padding: false) |> Jason.decode!()

    {:ok, asset} =
      CMS.Assets.complete_upload(%{
        upload_ref: intent.upload_ref,
        idempotency_key: intent.upload_ref,
        asset_public_ref: intent.asset_public_ref,
        community_id: ctx.community.id,
        content_hash: "sha256:" <> filename,
        filename: filename,
        mime_type: "image/png",
        asset_type: :image,
        size_bytes: 80,
        storage: "r2",
        storage_key: intent.object_key,
        url: payload["canonicalUrl"],
        thread: :post,
        uploader_id: ctx.user.id
      })

    {intent.upload_ref, asset}
  end

  test "reply region, paired images and removal share owner, version and command", ctx do
    {reply, target} = reply(ctx)
    {:ok, outsider} = db_insert(:user)
    assert {:ok, [%{id: "box"}, %{id: "point"}]} = ItemEdits.list(ctx.user, ctx.community, target)
    refute match?({:ok, [_ | _]}, ItemEdits.list(outsider, ctx.community, target))

    assert {:error, _} =
             ItemEdits.upload(
               outsider,
               ctx.community,
               target,
               :annotation,
               "box",
               Ecto.UUID.generate(),
               %{}
             )

    command = Ecto.UUID.generate()
    {original, image} = file(ctx, target, :annotation, "box", command, "area.png")
    {thumbnail, thumb} = file(ctx, target, :annotation, "box", command, "small.png")
    box = %{x: 0.25, y: 0.25, width: 0.5, height: 0.5}
    remove = %{id: "point", item_type: :annotation, remove: true}

    edits = [
      remove,
      %{
        id: "box",
        item_type: :annotation,
        upload_ref: original,
        thumbnail_upload_ref: thumbnail,
        region: box
      }
    ]

    assert {:error, _} = save(ctx, reply, 2, command, edits)
    assert {:error, :invalid_upload_claim} = save(ctx, reply, 1, Ecto.UUID.generate(), edits)
    assert Repo.get_by!(PageAnnotation, comment_id: reply.id, item_key: "point")
    assert {:ok, _} = save(ctx, reply, 1, command, edits)
    assert {:ok, _} = save(ctx, reply, 1, command, edits)
    row = Repo.get_by!(PageAnnotation, comment_id: reply.id)
    assert {row.image_asset_id, row.thumbnail_asset_id} == {image.id, thumb.id}
    assert row.anchor["inner"]["x"] == 0.25

    assert row.anchor["region"]["innerViewport"] == %{
             "left" => 65,
             "top" => 38,
             "width" => 120,
             "height" => 60
           }
  end

  test "replacement retains the logical attachment and its access policy, removal retains the asset",
       ctx do
    {reply, target} = reply(ctx)
    seed = Ecto.UUID.generate()
    {_, initial} = file(ctx, target, :annotation, "box", seed, "initial.png")

    ref =
      Repo.insert!(%CommentAssetRef{
        comment_id: reply.id,
        asset_id: initial.id,
        position: 4,
        visibility: :admins_only
      })

    command = Ecto.UUID.generate()
    {replacement, asset} = file(ctx, target, :attachment, "4", command, "replacement.png")

    assert {:ok, _} =
             save(ctx, reply, 1, command, [
               %{id: "4", item_type: :attachment, upload_ref: replacement}
             ])

    assert %{asset_id: new_id, position: 4, visibility: :admins_only} = Repo.reload!(ref)
    assert new_id == asset.id
    assert {:ok, []} = CMS.Widgets.Discussion.attachments(ctx.post.id, ctx.community.id, nil)

    assert {:ok, _} =
             save(ctx, reply, 2, Ecto.UUID.generate(), [
               %{id: "4", item_type: :attachment, remove: true}
             ])

    refute Repo.get(CommentAssetRef, ref.id)
    assert Repo.reload!(asset)

    for previous <- [initial, asset] do
      Repo.update!(
        Ecto.Changeset.change(previous,
          inserted_at: DateTime.add(DateTime.utc_now(:second), -8, :day)
        )
      )
    end

    assert {:ok, _} = CMS.Assets.backfill_usage(ctx.community)
    assert {:ok, candidates} = CMS.Assets.gc_candidates(ctx.community)

    assert Enum.all?([initial, asset], fn former ->
             Enum.any?(candidates, &(&1.asset.id == former.id))
           end)
  end

  test "working copy item removal preserves the public snapshot and respects per-item moderation",
       ctx do
    attrs = %{
      title: "Post",
      body_bag: mock_body_bag(mock_rich_text("A post with page annotations"))
    }

    {:ok, %{article: article, snapshot: snapshot}} =
      CMS.Articles.create_and_publish_article(ctx.community, :post, attrs, ctx.user,
        command_id: Ecto.UUID.generate(),
        widget_submission: ctx.source
      )

    work = Repo.get!(ArticleWorkingCopy, snapshot.source_working_copy_id)
    path = %{ctx.path | inner_id: to_string(article_inner_id(article, ctx.community))}
    target = %{article: path, working_copy_id: work.id}
    assert {:ok, [_, _]} = ItemEdits.list(ctx.user, ctx.community, target)
    {_, asset} = file(ctx, target, :annotation, "box", Ecto.UUID.generate(), "private.png")

    protected =
      Repo.insert!(%CMS.Model.ArticleAssetRef{
        asset_id: asset.id,
        community_id: ctx.community.id,
        usage: :attachment,
        working_copy_id: work.id,
        position: 0,
        meta: %{"visibility" => "admins_only"}
      })

    {:ok, entries} =
      CMS.Widgets.Discussion.management_items(article.id, ctx.community, ctx.user)

    first = Enum.find(entries, &(&1.item_type == "annotation"))

    {:ok, _} =
      CMS.Widgets.Discussion.moderate_item(article.id, ctx.community, ctx.user, %{
        submission_id: first.submission_id,
        item_type: :annotation,
        item_key: first.item_key,
        command_id: Ecto.UUID.generate(),
        removed: true
      })

    assert {:ok, [editable, %{item_type: "attachment"}]} =
             ItemEdits.list(ctx.user, ctx.community, target)

    save = fn id ->
      CMS.save_article_working_copy(
        Repo.get!(Article, article.id),
        ctx.community,
        work.id,
        %{asset_refs: [], item_edits: [%{id: id, item_type: :annotation, remove: true}]},
        work.revision,
        ctx.user,
        Ecto.UUID.generate()
      )
    end

    assert {:error, _} = save.(first.item_key)
    assert {:ok, _} = save.(editable.id)
    assert Repo.get_by!(PageAnnotation, working_copy_id: work.id).item_key == first.item_key
    assert Repo.get_by!(PageAnnotation, snapshot_id: snapshot.id, item_key: editable.id)
    assert Repo.reload!(protected).asset_id == asset.id
  end
end
