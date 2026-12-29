defmodule GroupherServer.CMS.Widgets.Discussion do
  @moduledoc """
  Returns published Post and reply annotations visible in the requested Community.

  社区讨论 -> Gate 与条目可见范围 -> 当前读者的标注与资产引用
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Gate.Context.Scope

  alias CMS.Model.{
    Article,
    ArticlePublic,
    ArticleAssetRef,
    CommentAssetRef,
    Comment,
    CommunityAdmin,
    CommunityAsset,
    PageAnnotation,
    WidgetItemDecision,
    WidgetSubmission
  }

  @locator "widget-page-annotation"
  @locator_ttl 300

  def annotations(root_id, community_id, reader) do
    rows = readable(root_id, community_id, reader)

    entries =
      Repo.all(
        from(a in rows,
          select: %{
            root_id: type(^root_id, Ecto.UUID),
            comment_id: a.comment_id,
            row_id: a.id,
            installation: as(:installation).public_id,
            enabled: as(:installation).enabled,
            origins: as(:installation).allowed_origins,
            origin: as(:submission).origin,
            image_id: a.image_asset_id,
            thumbnail_id: a.thumbnail_asset_id,
            id: a.item_key,
            note: a.note,
            anchor: a.anchor,
            visibility: a.visibility,
            comment_inner_id: as(:reply).inner_id
          }
        )
      )

    {:ok,
     Enum.map(entries, fn entry ->
       path = "/api/annotation-images/#{community_id}/#{root_id}/#{entry.row_id}/"

       entry
       |> Map.drop([
         :row_id,
         :image_id,
         :thumbnail_id,
         :installation,
         :enabled,
         :origins,
         :origin
       ])
       |> Map.put(:host_url, host_url(entry, community_id))
       |> Map.put(:image_url, if(entry.image_id, do: path <> "original"))
       |> Map.put(:thumbnail_url, if(entry.thumbnail_id, do: path <> "thumbnail"))
     end)}
  end

  defp host_url(entry, community) do
    path = entry.anchor["pathname"]

    with true <- entry.enabled and entry.origin in entry.origins,
         {:ok, [origin]} <- CMS.Widgets.Policy.origins([entry.origin]),
         {:ok, ^path} <- CMS.Widgets.Policy.submission_path(path, []) do
      origin <> path <> "#groupher-annotation=" <> locator_ref(entry, community)
    else
      _ -> nil
    end
  end

  defp locator_ref(entry, community) do
    Phoenix.Token.encrypt(
      GroupherServerWeb.Endpoint,
      @locator,
      {entry.installation, entry.origin, community, entry.root_id, entry.row_id}
    )
  end

  @doc "Rechecks the current published row, installation and reader before returning an anchor."
  def resolve_locator(ref, installation, origin, reader) when is_binary(ref) do
    with {:ok, {^installation, ^origin, community, root, row}} <-
           Phoenix.Token.decrypt(GroupherServerWeb.Endpoint, @locator, ref, max_age: @locator_ttl),
         rows = readable(root, community, reader),
         %{} = entry <-
           Repo.one(
             from(a in rows,
               where:
                 a.id == ^row and as(:installation).enabled and
                   as(:installation).public_id == ^installation and
                   ^origin in as(:installation).allowed_origins and
                   as(:submission).origin == ^origin,
               select: %{
                 image_available: not is_nil(a.image_asset_id),
                 id: a.item_key,
                 anchor: a.anchor,
                 note: a.note,
                 comment_inner_id: as(:reply).inner_id
               }
             )
           ) do
      {:ok, Map.put(entry, :image_reference, {root, community, row})}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Lists currently readable annotations in a root discussion after locator admission."
  def locator_items({root, community, selected}, reader, installation, origin, slug) do
    rows = readable(root, community, reader)

    entries =
      from(a in rows,
        join: post in Article,
        on: post.id == ^root,
        join: author in assoc(post, :author),
        join: user in GroupherServer.Accounts.Model.User,
        on: user.id == coalesce(as(:reply).author_id, author.user_id),
        select: %{
          id: a.item_key,
          anchor: a.anchor,
          note: a.note,
          origin: as(:submission).origin,
          widget: as(:installation).id,
          installation: as(:installation).public_id,
          enabled: as(:installation).enabled,
          origins: as(:installation).allowed_origins,
          root_id: type(^root, Ecto.UUID),
          row_id: a.id,
          number: as(:submission).author_number,
          image_available: not is_nil(a.image_asset_id),
          comment_inner_id: as(:reply).inner_id,
          user: struct(user, [:id, :type, :login, :nickname, :avatar])
        }
      )

    with {:ok, binding} <- CMS.FrontDesk.resolve_binding(root, community) do
      url = CMS.Widgets.Content.post_url(slug, binding.inner_id)

      items =
        Enum.map(Repo.all(entries), fn entry ->
          {:ok, signature} =
            GroupherServer.Accounts.public_author(entry.user, entry.widget, root)

          local = entry.installation == installation and entry.origin == origin
          image_available = local and entry.image_available

          Map.take(entry, [:id, :note, :comment_inner_id])
          |> Map.merge(%{
            anchor: if(local, do: entry.anchor),
            origin: if(local, do: origin),
            author: Map.put(signature, :number, entry.number),
            selected: entry.row_id == selected,
            image_available: image_available,
            locator: if(image_available, do: locator_ref(entry, community)),
            speech_url:
              if(entry.comment_inner_id,
                do: "#{url}#comment-#{entry.comment_inner_id}",
                else: url
              )
          })
        end)

      if is_nil(selected) or Enum.any?(items, & &1.selected) do
        {:ok, %{items: items, post_inner_id: binding.inner_id}}
      else
        {:error, :not_found}
      end
    end
  end

  @doc "Returns the first readable note on the published Post for its source label."
  def post_summary(root_id, community_id, reader) do
    rows = readable(root_id, community_id, reader)

    summary =
      Repo.one(
        from(a in rows,
          where: not is_nil(a.snapshot_id),
          limit: 1,
          select: fragment("left(?, 120)", a.note)
        )
      )

    {:ok, summary}
  end

  @doc "Resolves one protected image for the current reader and current published version."
  def image(root_id, community_id, reader, annotation_id, variant)
      when variant in [:original, :thumbnail] do
    field_name = if variant == :original, do: :image_asset_id, else: :thumbnail_asset_id
    rows = readable(root_id, community_id, reader)

    from(a in rows,
      join: asset in CommunityAsset,
      on: asset.id == field(a, ^field_name),
      where:
        a.id == ^annotation_id and asset.community_id == ^community_id and
          asset.requires_reader_access and asset.asset_type == :image and asset.status == :active and
          is_nil(asset.deleted_at) and not is_nil(asset.storage_key),
      select: asset
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      asset -> {:ok, asset}
    end
  end

  def environment(root, comment_id, community, %{type: :registered, id: user} = reader) do
    {posts, comments} = speech_scope(root, community, reader)
    admins = community_admins(user, community)

    query =
      from(s in WidgetSubmission,
        join: w in assoc(s, :widget),
        where: w.community_id == ^community and exists(admins),
        select: s.environment
      )

    visible =
      if comment_id do
        where(query, [s], s.comment_id == ^comment_id and s.comment_id in subquery(comments))
      else
        where(query, [s], s.article_id in subquery(posts))
      end

    {:ok, Repo.one(visible)}
  end

  def environment(_, _, _, _), do: {:ok, nil}

  def recoverable_replies(root, community, %{type: :registered} = reader) do
    if may_moderate?(reader, %CMS.Model.Community{id: community}) do
      recoverable_reply_ids(root, community, reader)
    else
      {:ok, []}
    end
  end

  def recoverable_replies(_, _, _), do: {:ok, []}

  defp recoverable_reply_ids(root, community, %{id: user} = reader) do
    admins = community_admins(user, community)
    {posts, _} = speech_scope(root, community, reader)

    query =
      Comment
      |> CMS.Gate.scope(reader, :list, Scope.Comment.for_thread(:post, community_id: community))
      |> where(
        [c, gate_comment_lifecycle: life],
        c.article_id in subquery(posts) and life.state == :deleted and exists(admins)
      )

    {:ok,
     Repo.all(
       from(c in query,
         join: s in WidgetSubmission,
         on: s.comment_id == c.id,
         join: w in assoc(s, :widget),
         on: w.community_id == ^community,
         join: b in CMS.Model.CommentBody,
         on: b.comment_id == c.id,
         where: not is_nil(b.body_before_deletion),
         order_by: [asc: c.inner_id],
         select: c.inner_id
       )
     )}
  end

  defp speech_scope(root_id, community_id, reader) do
    posts =
      Article
      |> CMS.Gate.scope(reader, :list, Scope.Article.public(:post))
      |> where(
        [article, gate_community: community],
        article.id == ^root_id and community.id == ^community_id
      )
      |> select([article], article.id)

    comments =
      Comment
      |> CMS.Gate.scope(
        reader,
        :list,
        Scope.Comment.for_thread(:post, community_id: community_id)
      )
      |> where([comment], comment.article_id in subquery(posts))
      |> where([gate_comment_lifecycle: lifecycle], lifecycle.state == :visible)
      |> select([comment], comment.id)

    {posts, comments}
  end

  defp readable(root_id, community_id, reader, mode \\ :visible) do
    {posts, comments} = speech_scope(root_id, community_id, reader)

    snapshots =
      from(p in ArticlePublic, where: p.article_id in subquery(posts), select: p.snapshot_id)

    from(a in PageAnnotation,
      as: :annotation,
      left_join: comment in Comment,
      as: :reply,
      on: comment.id == a.comment_id,
      join: submission in WidgetSubmission,
      as: :submission,
      on:
        submission.comment_id == a.comment_id or
          (not is_nil(a.snapshot_id) and submission.article_id == ^root_id),
      join: widget in assoc(submission, :widget),
      as: :installation,
      on: widget.community_id == ^community_id,
      where: a.snapshot_id in subquery(snapshots) or a.comment_id in subquery(comments),
      order_by: [asc: a.inserted_at, asc: a.position, asc: a.id]
    )
    |> visible(reader, community_id)
    |> CMS.Widgets.Moderation.with_decision(:annotation, mode)
  end

  @doc "Lists protected attachment references on the published Post and its readable replies."
  def attachments(root_id, community_id, reader) do
    rows = attachment_refs(root_id, community_id, reader)

    {:ok,
     Repo.all(
       from(r in rows,
         order_by: [asc_nulls_first: r.comment_inner_id, asc: r.position, asc: r.id],
         select: %{
           id: r.id,
           owner: r.owner,
           comment_inner_id: r.comment_inner_id,
           filename: r.filename
         }
       )
     )}
  end

  @doc "Checks the exact reference again before delivering an attachment."
  def attachment(root_id, community_id, reader, owner, reference_id)
      when owner in ["post", "comment"] do
    rows = attachment_refs(root_id, community_id, reader)

    case Repo.one(
           from(r in rows,
             join: a in CommunityAsset,
             on: a.id == r.asset_id,
             where: r.owner == ^owner and r.id == ^reference_id,
             select: a
           )
         ) do
      nil -> {:error, :not_found}
      asset -> {:ok, asset}
    end
  end

  defp attachment_refs(root_id, community_id, reader, mode \\ :visible) do
    {posts, comments} = speech_scope(root_id, community_id, reader)

    post_refs =
      from(r in ArticleAssetRef,
        join: p in ArticlePublic,
        on: p.snapshot_id == r.snapshot_id,
        left_join: s in WidgetSubmission,
        on: s.article_id == p.article_id,
        where:
          p.article_id in subquery(posts) and r.community_id == ^community_id and
            r.usage == :attachment,
        select: %{
          id: r.id,
          submission_id: s.id,
          owner: type(^"post", :string),
          comment_inner_id: type(^nil, :integer),
          position: r.position,
          asset_id: r.asset_id,
          visibility: type(fragment("?->>'visibility'", r.meta), :string)
        }
      )

    comment_refs =
      from(r in CommentAssetRef,
        join: c in Comment,
        on: c.id == r.comment_id,
        left_join: s in WidgetSubmission,
        on: s.comment_id == c.id,
        where: c.id in subquery(comments),
        select: %{
          id: r.id,
          submission_id: s.id,
          owner: type(^"comment", :string),
          comment_inner_id: c.inner_id,
          position: r.position,
          asset_id: r.asset_id,
          visibility: type(r.visibility, :string)
        }
      )

    refs = union_all(post_refs, ^comment_refs)

    rows =
      from(r in subquery(refs),
        join: a in CommunityAsset,
        on: a.id == r.asset_id,
        where:
          a.community_id == ^community_id and a.requires_reader_access and a.status == :active and
            is_nil(a.deleted_at),
        select: %{
          id: r.id,
          owner: r.owner,
          comment_inner_id: r.comment_inner_id,
          position: r.position,
          asset_id: r.asset_id,
          submission_id: r.submission_id,
          filename: a.filename,
          visibility: r.visibility
        }
      )

    authorized =
      case reader do
        %{type: :registered, id: id} ->
          admins = community_admins(id, community_id)
          where(rows, [r], r.visibility == "inherit" or exists(admins))

        _ ->
          where(rows, [r], r.visibility == "inherit")
      end

    from(r in subquery(authorized), as: :attachment)
    |> CMS.Widgets.Moderation.with_decision(:attachment, mode)
  end

  def management_items(root, community, user) do
    if may_moderate?(user, community) do
      {:ok,
       Repo.all(management_query(:annotation, root, community.id, user)) ++
         Repo.all(management_query(:attachment, root, community.id, user))}
    else
      {:ok, []}
    end
  end

  defp management_query(:annotation, root, community, user) do
    marks = readable(root, community, user, :management)

    from(a in marks,
      select: %{
        submission_id: as(:submission).id,
        item_type: type(^"annotation", :string),
        item_key: a.item_key,
        label: a.note,
        removed: coalesce(as(:decision).removed, false)
      }
    )
  end

  defp management_query(:attachment, root, community, user) do
    files = attachment_refs(root, community, user, :management)

    from(a in files,
      where: not is_nil(a.submission_id),
      select: %{
        submission_id: a.submission_id,
        item_type: type(^"attachment", :string),
        item_key: type(fragment("?::text", a.position), :string),
        label: a.filename,
        removed: coalesce(as(:decision).removed, false)
      }
    )
  end

  def moderate_item(root, community, user, args) do
    with {:ok, command} <- Ecto.UUID.cast(args.command_id),
         {source, ""} <- Integer.parse(to_string(args.submission_id)),
         true <- args.item_type in [:annotation, :attachment] do
      Repo.transact(fn ->
        with true <- may_moderate?(user, community),
             {:ok, true} <- CMS.Communities.Lifecycle.can_write(community),
             %{} <- Repo.one(from(a in Article, where: a.id == ^root, lock: "FOR UPDATE")),
             true <-
               Repo.exists?(
                 from(l in CMS.Model.ArticleLifecycle,
                   where: l.article_id == ^root and l.state == :published
                 )
               ),
             query = management_query(args.item_type, root, community.id, user),
             %{removed: removed} <-
               Repo.one(
                 from(i in subquery(query),
                   where: i.submission_id == ^source and i.item_key == ^args.item_key,
                   limit: 1
                 )
               ) do
          attrs = %{
            actor_id: user.id,
            submission_id: source,
            item_key: args.item_key,
            item_type: args.item_type,
            command_id: command,
            removed: args.removed
          }

          case Repo.get_by(WidgetItemDecision, command_id: command) do
            nil when removed != args.removed ->
              %WidgetItemDecision{}
              |> Ecto.Changeset.change(attrs)
              |> Ecto.Changeset.unique_constraint(:command_id)
              |> Repo.insert()

            nil ->
              {:error, :invalid_item_transition}

            previous ->
              if Map.take(previous, Map.keys(attrs)) == attrs do
                {:ok, previous}
              else
                {:error, :command_id_conflict}
              end
          end
        else
          _ -> {:error, :permission_denied}
        end
      end)
    else
      _ -> {:error, :invalid_widget_item}
    end
  end

  defp may_moderate?(%{type: :registered} = user, community) do
    CMS.Gate.PassportAccess.check(user, GroupherServer.Passport.GateAction.review_decide(), %{
      community: community
    }) ==
      {:ok, true}
  end

  defp may_moderate?(_, _), do: false

  defp community_admins(id, community_id) do
    from(admin in CommunityAdmin,
      where: admin.user_id == ^id and admin.community_id == ^community_id,
      select: 1
    )
  end

  defp visible(rows, %{type: :registered, id: id}, community_id) do
    admins = community_admins(id, community_id)
    where(rows, [a], a.visibility == :inherit or exists(admins))
  end

  defp visible(rows, _, _), do: where(rows, [a], a.visibility == :inherit)
end
