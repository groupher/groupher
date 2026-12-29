defmodule GroupherServer.Test.CMS.Assets.WidgetUploadsTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Assets.Completeness

  alias CMS.Model.{
    ArticleAssetRef,
    ArticlePublic,
    ArticleWorkingCopy,
    AssetUpload,
    CommentAssetRef,
    Community,
    CommunityAsset,
    CommunityWidget,
    PageAnnotation
  }

  alias CMS.Outbox.Event
  alias CMS.Widgets.UploadClaims

  setup context do
    if context[:concurrent_claim], do: :ok, else: prepare_post()
  end

  defp prepare_post do
    {community, post, _, author} = mock_article(:post)
    origin = "https://customer.example"

    {:ok, install} =
      CMS.save_widget_installation(community, author, %{allowed_origins: [origin], enabled: true})

    {:ok, widget} = CMS.resolve_widget_installation(install.public_id, origin)
    {:ok, _} = Completeness.complete(community.id)

    %{
      community: community,
      post: post,
      user: author,
      widget: widget,
      now: ~U[2002-04-10 12:00:00Z]
    }
  end

  defp upload(ctx, age, opts \\ []) do
    key = Ecto.UUID.generate()
    date = DateTime.add(ctx.now, -age, :second)

    asset =
      %CommunityAsset{}
      |> CommunityAsset.changeset(%{
        community_id: ctx.community.id,
        public_ref: "asset_" <> key,
        url: "https://assets.example/" <> key,
        size_bytes: 3,
        storage: "r2",
        storage_key: key
      })
      |> Ecto.Changeset.change(requires_reader_access: true, inserted_at: date)
      |> Repo.insert!()

    Repo.insert!(%AssetUpload{
      asset_id: asset.id,
      community_id: ctx.community.id,
      widget_id: ctx.widget.id,
      submission_command_id: Keyword.get(opts, :command, Ecto.UUID.generate()),
      uploader_id: ctx.user.id,
      asset_public_ref: asset.public_ref,
      object_key: key,
      canonical_url: asset.url,
      upload_ref: key,
      idempotency_key: key,
      purpose: "community_asset",
      declared_filename: "example.txt",
      declared_mime_type: "text/plain",
      declared_size_bytes: 3,
      declared_asset_type: "file",
      declared_thread: "post",
      capability_expires_at: date,
      state: :completed,
      completed_at: date
    })
  end

  @tag concurrent_claim: true, timeout: 60_000
  test "a second database connection skips an upload claimed in an open speech transaction" do
    parent = self()
    now = ~U[1801-03-15 00:00:00Z]

    {community, asset} =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, fixtures} =
          Repo.transaction(fn ->
            key = Ecto.UUID.generate()
            # Account rows cannot be physically deleted. Reuse one dedicated author
            # for committed, multi-connection fixtures in this test database.
            login = "widget_upload_claim_test"

            Repo.insert!(%Accounts.Model.User{login: login, avatar: "race.png"},
              on_conflict: :nothing,
              conflict_target: :login
            )

            user = Repo.get_by!(Accounts.Model.User, login: login)

            community =
              Repo.insert!(%Community{
                user_id: user.id,
                slug: key,
                title: key,
                desc: key,
                logo: "race.png"
              })

            widget =
              Repo.insert!(%CommunityWidget{
                community_id: community.id,
                public_id:
                  "w_" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
              })

            {:ok, _} = Completeness.complete(community.id)

            upload =
              upload(%{community: community, user: user, widget: widget, now: now}, 8 * 86_400)

            {community, upload}
          end)

        fixtures
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete!(asset)
        Repo.delete_all(from(a in CommunityAsset, where: a.id == ^asset.asset_id))
        Repo.delete!(community)
      end)
    end)

    locker =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            assert {:ok, _} = UploadClaims.resolve([asset.upload_ref], scope(asset), false)
            send(parent, {:holding_claim, self()})

            receive do
              :finish -> {:ok, :pass}
            after
              15_000 -> {:error, :timeout}
            end
          end)
        end)
      end)

    assert_receive {:holding_claim, session}, 10_000

    try do
      Sandbox.unboxed_run(Repo, fn ->
        assert {:ok, _} = CMS.expire_widget_uploads(now)
        assert Repo.get!(AssetUpload, asset.id).state == :completed
        assert Repo.get!(CommunityAsset, asset.asset_id).status == :active
      end)
    after
      send(session, :finish)
      assert {:ok, :pass} = Task.await(locker)
    end
  end

  defp scope(upload) do
    %{
      widget_id: upload.widget_id,
      upload_scope: %{
        author_id: upload.uploader_id,
        community_id: upload.community_id,
        command_id: upload.submission_command_id
      }
    }
  end

  test "expires only abandoned Widget uploads after seven days and records one provider delete",
       ctx do
    old = upload(ctx, 7 * 86_400)
    young = upload(ctx, 7 * 86_400 - 1)
    regular = upload(ctx, 12 * 86_400, command: nil)

    assert {:ok, _} = CMS.expire_widget_uploads(ctx.now)
    assert Repo.get!(AssetUpload, old.id).state == :expired
    assert Repo.get!(CommunityAsset, old.asset_id).status == :deleted

    assert {:error, :invalid_upload_claim} =
             UploadClaims.resolve([old.upload_ref], scope(old), false)

    assert {:ok, _} = CMS.expire_widget_uploads(ctx.now)

    events =
      from(e in Event,
        where: e.event == "asset.provider_delete" and e.resource_id == ^to_string(old.asset_id)
      )

    assert Repo.aggregate(events, :count) == 1

    for keep <- [young, regular] do
      assert Repo.get!(CommunityAsset, keep.asset_id).status == :active
      assert Repo.get!(AssetUpload, keep.id).state == :completed
    end
  end

  test "protects WorkingCopy, Snapshot, Comment, annotation image and thumbnail, and incomplete usage scopes",
       ctx do
    [wc, snap, file, image, thumbnail, orphan] = for _ <- 1..6, do: upload(ctx, 8 * 86_400)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: ctx.post.id, scope_type: :default)
    public = Repo.get_by!(ArticlePublic, article_id: ctx.post.id)

    for {u, owner} <- [
          {wc, %{working_copy_id: work.id}},
          {snap, %{snapshot_id: public.snapshot_id}}
        ] do
      Repo.insert!(
        struct!(
          ArticleAssetRef,
          Map.merge(owner, %{
            community_id: ctx.community.id,
            asset_id: u.asset_id,
            usage: :attachment
          })
        )
      )
    end

    source = %{
      widget_id: ctx.widget.id,
      public_id: ctx.widget.public_id,
      origin: "https://customer.example",
      path: "/cart"
    }

    {:ok, %{comment: comment}} =
      CMS.Comments.Commands.Create.widget_comment(
        %{ctx.post | community: ctx.community},
        mock_comment("Attachment owner"),
        ctx.user,
        Ecto.UUID.generate(),
        source
      )

    Repo.insert!(%CommentAssetRef{comment_id: comment.id, asset_id: file.asset_id, position: 0})

    Repo.insert!(%PageAnnotation{
      comment_id: comment.id,
      item_key: "entry",
      position: 0,
      note: "note",
      anchor: %{},
      visibility: :admins_only,
      image_asset_id: image.asset_id,
      thumbnail_asset_id: thumbnail.asset_id
    })

    assert {:ok, _} = Completeness.mark_pending(ctx.community.id)
    assert {:ok, _} = CMS.expire_widget_uploads(ctx.now)
    assert Repo.get!(AssetUpload, orphan.id).state == :completed
    assert {:ok, _} = Completeness.complete(ctx.community.id)
    assert {:ok, _} = CMS.expire_widget_uploads(ctx.now)
    assert Repo.get!(AssetUpload, orphan.id).state == :expired

    for keep <- [wc, snap, file, image, thumbnail] do
      assert Repo.get!(AssetUpload, keep.id).state == :completed
      assert Repo.get!(CommunityAsset, keep.asset_id).status == :active
    end
  end
end
