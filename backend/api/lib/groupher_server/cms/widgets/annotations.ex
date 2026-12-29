defmodule GroupherServer.CMS.Widgets.Annotations do
  @moduledoc """
  Stores ordered page annotations inside the owning speech command and freezes Article versions.

  投稿事务 -> Annotations -> 发言版本的选区、短评及图片引用
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleWorkingCopy, PageAnnotation, WidgetSubmission}

  def record(nil, _, _), do: {:ok, 0}

  def record(source, owner, id) when owner in [:working_copy_id, :comment_id] do
    with items when is_list(items) and length(items) <= 100 <- Map.get(source, :annotations, []),
         true <- Enum.all?(items, &valid?/1),
         true <- isolated_images?(items),
         true <- Enum.uniq_by(items, & &1["id"]) == items,
         {:ok, assets} <- image_assets(items, source) do
      now = DateTime.utc_now(:second)

      rows =
        items
        |> Enum.with_index()
        |> Enum.map(fn {item, position} ->
          %{
            owner => id,
            item_key: item["id"],
            image_asset_id: assets[item["imageUploadRef"]],
            thumbnail_asset_id: assets[item["thumbnailUploadRef"]],
            position: position,
            note: String.trim(item["note"]),
            visibility: if(item["visibility"] == "admins_only", do: :admins_only, else: :inherit),
            anchor: item["anchor"],
            inserted_at: now,
            updated_at: now
          }
        end)

      {count, _} = Repo.insert_all(PageAnnotation, rows)
      {:ok, count}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_page_annotations}
    end
  end

  defp valid?(%{"id" => id, "note" => note, "anchor" => anchor} = item)
       when is_binary(id) and byte_size(id) in 1..128 and is_binary(note) and
              byte_size(note) <= 4096 and is_map(anchor) do
    Enum.all?(~w(imageUploadRef thumbnailUploadRef), fn key ->
      is_nil(item[key]) or (is_binary(item[key]) and byte_size(item[key]) in 1..160)
    end) and
      (is_nil(item["thumbnailUploadRef"]) or not is_nil(item["imageUploadRef"])) and
      String.trim(note) != "" and
      Map.get(item, "visibility", "inherit") in ["inherit", "admins_only"] and
      valid_path?(anchor["pathname"]) and anchor["type"] in ["point", "region"] and
      byte_size(Jason.encode!(anchor)) <= 65536
  end

  defp valid?(_), do: false

  defp valid_path?(nil), do: true

  defp valid_path?(path) do
    GroupherServer.CMS.Widgets.Policy.submission_path(path, []) == {:ok, path}
  end

  # A public crop can contain pixels from another item. Until a trusted renderer
  # can attest to redaction, allow images in a mixed submission only on restricted items.
  defp isolated_images?(items) do
    not Enum.any?(items, &(&1["visibility"] == "admins_only")) or
      Enum.all?(items, &(&1["visibility"] == "admins_only" or is_nil(&1["imageUploadRef"])))
  end

  defp image_assets(items, source) do
    refs =
      items
      |> Enum.flat_map(&[&1["imageUploadRef"], &1["thumbnailUploadRef"]])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    GroupherServer.CMS.Widgets.UploadClaims.resolve(refs, source, true)
  end

  def update_comment_notes(_, _, _, []), do: {:ok, 0}

  def update_comment_notes(
        %{id: id, author_id: author},
        %{type: :registered, id: author},
        community,
        notes
      ) do
    update_notes(:comment_id, id, author, community, notes)
  end

  def update_comment_notes(_, _, _, _), do: {:error, :permission_denied}

  def update_working_copy_notes(_, _, _, _, []), do: {:ok, 0}

  def update_working_copy_notes(
        %{thread: :post, author_id: author},
        work,
        %{type: :registered, id: user},
        community,
        notes
      ) do
    if Repo.exists?(
         from(a in GroupherServer.CMS.Model.Author, where: a.id == ^author and a.user_id == ^user)
       ) do
      update_notes(:working_copy_id, work.id, user, community, notes)
    else
      {:error, :permission_denied}
    end
  end

  def update_working_copy_notes(_, _, _, _, _), do: {:error, :permission_denied}

  defp update_notes(owner, id, author, community, notes)
       when is_list(notes) and length(notes) <= 100 do
    edits =
      for %{id: key, note: note} <- notes,
          is_binary(key) and is_binary(note) and byte_size(note) <= 4096 and
            String.trim(note) != "",
          do: {key, String.trim(note)}

    if length(edits) == length(notes) and
         length(Enum.uniq_by(edits, &elem(&1, 0))) == length(notes) do
      admins =
        from(admin in GroupherServer.CMS.Model.CommunityAdmin,
          where: admin.community_id == ^community and admin.user_id == ^author,
          select: 1
        )

      sources = installation_sources(owner, id, community)

      permitted =
        from(a in PageAnnotation,
          as: :annotation,
          join: s in subquery(sources),
          as: :submission,
          on: true,
          where: field(a, ^owner) == ^id and (a.visibility == :inherit or exists(admins)),
          select: a.id
        )
        |> GroupherServer.CMS.Widgets.Moderation.with_decision(:annotation, :visible)

      Enum.reduce_while(edits, {:ok, 0}, fn {key, note}, {:ok, count} ->
        query =
          from(a in PageAnnotation,
            where: a.item_key == ^key and a.id in subquery(permitted)
          )

        case Repo.update_all(query, set: [note: note, updated_at: DateTime.utc_now(:second)]) do
          {1, _} -> {:cont, {:ok, count + 1}}
          _ -> {:halt, {:error, :permission_denied}}
        end
      end)
    else
      {:error, :invalid_page_annotations}
    end
  end

  defp update_notes(_, _, _, _, _), do: {:error, :invalid_page_annotations}

  defp installation_sources(owner, id, community) do
    sources =
      from(s in WidgetSubmission,
        join: w in assoc(s, :widget),
        where: w.community_id == ^community,
        select: %{id: s.id}
      )

    case owner do
      :comment_id ->
        where(sources, [s], s.comment_id == ^id)

      :working_copy_id ->
        from(s in sources,
          join: work in ArticleWorkingCopy,
          on: work.article_id == s.article_id,
          where: work.id == ^id
        )
    end
  end

  def copy(source, from_id, target, to_id)
      when {source, target} in [
             {:working_copy_id, :snapshot_id},
             {:snapshot_id, :working_copy_id}
           ] do
    rows =
      from(a in PageAnnotation,
        where: field(a, ^source) == ^from_id,
        select: %{
          image_asset_id: a.image_asset_id,
          thumbnail_asset_id: a.thumbnail_asset_id,
          item_key: a.item_key,
          position: a.position,
          note: a.note,
          anchor: a.anchor,
          visibility: a.visibility,
          inserted_at: a.inserted_at,
          updated_at: a.updated_at
        }
      )

    if target == :working_copy_id do
      Repo.delete_all(from(a in PageAnnotation, where: a.working_copy_id == ^to_id))
    end

    rows = select_merge(rows, [], %{^target => type(^to_id, Ecto.UUID)})
    {count, _} = Repo.insert_all(PageAnnotation, rows)
    {:ok, count}
  end
end
