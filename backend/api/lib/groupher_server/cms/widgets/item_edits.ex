defmodule GroupherServer.CMS.Widgets.ItemEdits do
  @moduledoc """
  逐项校验发言归属、读权和上传批次，在正文保存事务中修改当前回复或主帖编辑副本。

  社区发言编辑器 -> ItemEdits -> WorkingCopy 或 Comment 条目
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}

  alias CMS.Model.{
    Article,
    ArticleAssetRef,
    ArticleWorkingCopy,
    Comment,
    CommentAssetRef,
    PageAnnotation,
    WidgetSubmission
  }

  alias CMS.Widgets.{Moderation, UploadClaims}

  def list(user, community, target) do
    Repo.transact(fn ->
      with {:ok, owner} <- admitted_owner(user, community, target, :read),
           {:ok, context} <- context(owner, user, community.id) do
        {:ok, Enum.flat_map([:annotation, :attachment], &Repo.all(items(context, &1)))}
      else
        {:error, :no_widget_submission} -> {:ok, []}
        error -> error
      end
    end)
  end

  def editor_region(%{
        "type" => "region",
        "inner" => %{"x" => _, "y" => _, "width" => _, "height" => _} = rect
      }) do
    rect
  end

  def editor_region(%{
        "type" => "region",
        "region" => %{"outerViewport" => outer, "innerViewport" => inner}
      }) do
    if valid_rect?(outer) and valid_rect?(inner) do
      %{
        "x" => (inner["left"] - outer["left"]) / outer["width"],
        "y" => (inner["top"] - outer["top"]) / outer["height"],
        "width" => inner["width"] / outer["width"],
        "height" => inner["height"] / outer["height"]
      }
    end
  end

  def editor_region(_), do: nil

  def upload(user, community, target, type, id, command_id, file) do
    Repo.transact(fn ->
      with {:ok, command} <- uuid(command_id),
           {:ok, owner} <- admitted_owner(user, community, target, :upload),
           {:ok, context} <- context(owner, user, community.id),
           {:ok, _} <- visible_item(context, type, id) do
        CMS.Assets.Upload.create_bound_intent(context.widget_id, community, user, command, file)
      end
    end)
  end

  def apply_changes(_, _, _, _, []), do: {:ok, 0}

  def apply_changes(owner, user, community_id, command, edits)
      when is_list(edits) and length(edits) <= 100 do
    with true <- Repo.in_transaction?(),
         true <-
           Enum.all?(
             edits,
             &match?(
               %{id: id, item_type: type}
               when is_binary(id) and type in [:annotation, :attachment],
               &1
             )
           ),
         true <- Enum.uniq_by(edits, &{&1.item_type, &1.id}) == edits,
         {:ok, context} <- context(owner, user, community_id) do
      Enum.reduce_while(edits, {:ok, 0}, fn edit, {:ok, count} ->
        with {:ok, item} <- visible_item(context, edit.item_type, edit.id),
             {:ok, _} <- change(context, item, edit, command) do
          {:cont, {:ok, count + 1}}
        else
          error -> {:halt, error}
        end
      end)
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_widget_item}
    end
  end

  def apply_changes(_, _, _, _, _), do: {:error, :invalid_widget_item}

  defp check_copy_access(user, community, %Article{thread: :doc} = article, :upload) do
    CMS.Gate.check_in_transaction(user, :edit_article, article, community)
  end

  defp check_copy_access(user, community, article, _operation) do
    CMS.Gate.check_working_copy_read_in_transaction(user, article, community)
  end

  defp admitted_owner(
         user,
         community,
         %{working_copy_id: work_id, article: path} = target,
         operation
       )
       when not is_map_key(target, :comment_inner_id) do
    with {:ok, id} <- uuid(work_id),
         {:ok, article} <- CMS.FrontDesk.article(path, user, view: :identity),
         {:ok, _} <- check_copy_access(user, community, article, operation),
         %ArticleWorkingCopy{article_id: article_id} = work <- Repo.get(ArticleWorkingCopy, id),
         true <- article_id == article.id,
         {:ok, :pass} <- CMS.Articles.WorkingCopy.Access.generic_save(article, work) do
      {:ok, work}
    else
      _ -> {:error, :permission_denied}
    end
  end

  defp admitted_owner(
         user,
         _community,
         %{comment_inner_id: reply, article: path} = target,
         _operation
       )
       when not is_map_key(target, :working_copy_id) do
    with {:ok, comment} <- CMS.FrontDesk.comment(%{article: path, inner_id: reply}, user),
         {:ok, canonical} <-
           CMS.Gate.with_check(user, :edit, comment, fn current, _parent -> {:ok, current} end) do
      {:ok, canonical}
    else
      _ -> {:error, :permission_denied}
    end
  end

  defp admitted_owner(_, _, _, _), do: {:error, :permission_denied}

  defp context(owner, %{id: author, type: :registered}, community) do
    sources =
      from(s in WidgetSubmission,
        join: w in assoc(s, :widget),
        where: w.community_id == ^community,
        select: %{id: s.id, widget_id: w.id}
      )

    scoped =
      case owner do
        %Comment{author_id: ^author, id: id} ->
          where(sources, [s], s.comment_id == ^id)

        %ArticleWorkingCopy{article_id: post} ->
          from(s in sources,
            join: a in Article,
            on: a.id == s.article_id,
            join: writer in assoc(a, :author),
            where: a.thread == :post and writer.user_id == ^author and s.article_id == ^post
          )

        _ ->
          where(sources, false)
      end

    case Repo.one(scoped) do
      nil ->
        {:error, :no_widget_submission}

      source ->
        {:ok,
         %{
           submission: source.id,
           widget_id: source.widget_id,
           owner: owner,
           author: author,
           community: community
         }}
    end
  end

  defp context(_, _, _), do: {:error, :permission_denied}

  defp items(c, :annotation) do
    owner = owner_field(c.owner)
    admins = admins(c)

    from(a in PageAnnotation,
      as: :annotation,
      join: s in WidgetSubmission,
      as: :submission,
      on: s.id == ^c.submission,
      where: field(a, ^owner) == ^c.owner.id,
      where: a.visibility == :inherit or exists(admins),
      order_by: a.position,
      select: %{
        id: a.item_key,
        row_id: a.id,
        item_type: type(^"annotation", :string),
        label: a.note,
        anchor: a.anchor,
        visibility: type(a.visibility, :string)
      }
    )
    |> Moderation.with_decision(:annotation, :visible)
  end

  defp items(c, :attachment) do
    admins = admins(c)

    refs =
      case c.owner do
        %ArticleWorkingCopy{id: work} ->
          from(r in ArticleAssetRef,
            where:
              r.working_copy_id == ^work and r.community_id == ^c.community and
                r.usage == :attachment and
                fragment("?->>'visibility' IN ('inherit','admins_only')", r.meta),
            select: %{
              id: r.id,
              asset_id: r.asset_id,
              position: r.position,
              visibility: type(fragment("?->>'visibility'", r.meta), :string)
            }
          )

        %Comment{id: reply} ->
          from(r in CommentAssetRef,
            where: r.comment_id == ^reply,
            select: %{
              id: r.id,
              asset_id: r.asset_id,
              position: r.position,
              visibility: type(r.visibility, :string)
            }
          )
      end

    scoped = from(r in subquery(refs), select_merge: %{submission_id: type(^c.submission, :id)})

    from(r in subquery(scoped),
      as: :attachment,
      join: asset in CMS.Model.CommunityAsset,
      on:
        asset.id == r.asset_id and asset.community_id == ^c.community and
          asset.requires_reader_access,
      where: r.visibility == "inherit" or exists(admins),
      order_by: r.position,
      select: %{
        id: type(fragment("?::text", r.position), :string),
        row_id: r.id,
        item_type: type(^"attachment", :string),
        label: asset.filename,
        visibility: r.visibility
      }
    )
    |> Moderation.with_decision(:attachment, :visible)
  end

  defp visible_item(c, type, key) when type in [:attachment, :annotation] and is_binary(key) do
    scoped = items(c, type)

    case Repo.one(from(i in subquery(scoped), where: i.id == ^key)) do
      nil -> {:error, :permission_denied}
      item -> {:ok, item}
    end
  end

  defp visible_item(_, _, _), do: {:error, :invalid_widget_item}

  defp admins(c) do
    from(a in CMS.Model.CommunityAdmin,
      where: a.user_id == ^c.author and a.community_id == ^c.community,
      select: 1
    )
  end

  defp owner_field(%Comment{}), do: :comment_id
  defp owner_field(%ArticleWorkingCopy{}), do: :working_copy_id
  defp schema(_, :annotation), do: PageAnnotation
  defp schema(%Comment{}, :attachment), do: CommentAssetRef
  defp schema(%ArticleWorkingCopy{}, :attachment), do: ArticleAssetRef

  defp change(c, item, %{remove: true, item_type: type} = edit, _) when map_size(edit) == 3 do
    Repo.delete_all(from(r in schema(c.owner, type), where: r.id == ^item.row_id))
    {:ok, :removed}
  end

  defp change(c, item, %{item_type: :attachment, upload_ref: ref} = edit, command)
       when map_size(edit) == 3 do
    with {:ok, assets} <- uploads(c, [ref], command, false) do
      update(c.owner, :attachment, item.row_id, asset_id: assets[ref])
    end
  end

  defp change(c, item, %{item_type: :annotation} = edit, command) do
    params = Map.drop(edit, [:id, :item_type])

    with true <-
           map_size(params) > 0 and
             Map.keys(params) -- [:upload_ref, :thumbnail_upload_ref, :region] == [],
         {:ok, anchor} <- region_change(item.anchor, params),
         {:ok, images} <- image_change(c, item, params, command) do
      update(c.owner, :annotation, item.row_id, [anchor: anchor] ++ images)
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_widget_item}
    end
  end

  defp change(_, _, _, _), do: {:error, :invalid_widget_item}

  defp image_change(c, item, %{upload_ref: ref, thumbnail_upload_ref: thumb}, command) do
    owner = owner_field(c.owner)

    restricted =
      from(a in PageAnnotation,
        where: field(a, ^owner) == ^c.owner.id and a.visibility == :admins_only
      )

    with true <- item.visibility == "admins_only" or not Repo.exists?(restricted),
         {:ok, assets} <- uploads(c, Enum.uniq([ref, thumb]), command, true) do
      # A replacement discards the previous asset pair. Both protected deliveries show the new image.
      {:ok, [image_asset_id: assets[ref], thumbnail_asset_id: assets[thumb]]}
    else
      false -> {:error, :invalid_page_annotations}
      error -> error
    end
  end

  defp image_change(_, _, %{upload_ref: _}, _), do: {:error, :invalid_upload_claim}
  defp image_change(_, _, %{thumbnail_upload_ref: _}, _), do: {:error, :invalid_upload_claim}
  defp image_change(_, _, _, _), do: {:ok, []}

  defp uploads(c, refs, command, images) do
    scope = %{
      widget_id: c.widget_id,
      upload_scope: %{author_id: c.author, community_id: c.community, command_id: command}
    }

    UploadClaims.resolve(refs, scope, images)
  end

  defp update(owner, type, id, attrs) do
    Repo.update_all(from(r in schema(owner, type), where: r.id == ^id),
      set: Keyword.put(attrs, :updated_at, DateTime.utc_now(:second))
    )

    {:ok, :updated}
  end

  # The editable rectangle is expressed in the original capture crop. Preserve the
  # host anchor and update the crop overlay and host-relative geometry together.
  defp region_change(anchor, %{region: %{x: x, y: y, width: w, height: h} = box}) do
    with true <-
           Enum.all?([x, y, w, h], &is_number/1) and x >= 0 and y >= 0 and w > 0 and h > 0 and
             x + w <= 1.000001 and y + h <= 1.000001,
         %{
           "type" => "region",
           "region" => %{"containerViewport" => container, "outerViewport" => outer} = geometry
         } <- anchor,
         crop = capture_frame(anchor["inner"], geometry["innerViewport"], outer),
         true <- valid_rect?(crop) and valid_rect?(container) do
      viewport = %{
        "left" => crop["left"] + x * crop["width"],
        "top" => crop["top"] + y * crop["height"],
        "width" => w * crop["width"],
        "height" => h * crop["height"]
      }

      inner = %{
        "x" => (viewport["left"] - container["left"]) / container["width"],
        "y" => (viewport["top"] - container["top"]) / container["height"],
        "width" => viewport["width"] / container["width"],
        "height" => viewport["height"] / container["height"]
      }

      overlay = Map.new(box, fn {k, v} -> {Atom.to_string(k), v} end)

      {:ok,
       Map.merge(anchor, %{
         "inner" => overlay,
         "viewport" => viewport,
         "region" => Map.merge(geometry, %{"inner" => inner, "innerViewport" => viewport})
       })}
    else
      _ -> {:error, :invalid_annotation_region}
    end
  end

  defp region_change(_, %{region: _}), do: {:error, :invalid_annotation_region}
  defp region_change(anchor, _), do: {:ok, anchor}

  # 上传的截图可比手选的取景框更宽，贴近视口时也会被裁掉。
  # 同一个问题内框同时记录了截图内比例和视口像素，可还原实际截图坐标。
  defp capture_frame(%{"x" => x, "y" => y, "width" => w, "height" => h}, viewport, outer)
       when is_number(x) and is_number(y) and is_number(w) and w > 0 and is_number(h) and h > 0 do
    if valid_rect?(viewport) do
      width = viewport["width"] / w
      height = viewport["height"] / h

      %{
        "left" => viewport["left"] - x * width,
        "top" => viewport["top"] - y * height,
        "width" => width,
        "height" => height
      }
    else
      outer
    end
  end

  defp capture_frame(_, _, outer), do: outer

  defp valid_rect?(r) when is_map(r) do
    Enum.all?(~w(left top width height), &is_number(r[&1])) and r["width"] > 0 and r["height"] > 0
  end

  defp valid_rect?(_), do: false

  defp uuid(v) do
    case Ecto.UUID.cast(v) do
      {:ok, id} -> {:ok, id}
      _ -> {:error, :invalid_command_id}
    end
  end
end
