defmodule GroupherServer.CMS.Widgets.UploadClaims do
  @moduledoc """
  Resolves completed uploads for one author and publication command inside the speech transaction.

  投稿命令 -> 核对暂存资产归属 -> 发言版本与资产引用
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleAssetRef, AssetUpload, Comment, CommentAssetRef}

  def resolve([], _, _), do: {:ok, %{}}

  def resolve(refs, %{widget_id: widget_id, upload_scope: scope}, images_only) do
    assets =
      Repo.all(
        from(u in AssetUpload,
          join: a in assoc(u, :asset),
          where:
            u.upload_ref in ^refs and u.state == :completed and u.widget_id == ^widget_id and
              u.community_id == ^scope.community_id and u.uploader_id == ^scope.author_id and
              u.submission_command_id == ^scope.command_id,
          where:
            a.community_id == u.community_id and a.requires_reader_access and a.status == :active and
              (not (^images_only) or a.asset_type == :image),
          order_by: a.id,
          lock: "FOR SHARE",
          select: {u.upload_ref, a.id}
        )
      )
      |> Map.new()

    if map_size(assets) == length(refs), do: {:ok, assets}, else: {:error, :invalid_upload_claim}
  end

  def resolve(_, _, _), do: {:error, :invalid_upload_claim}

  def attach(nil, _work), do: {:ok, 0}

  def attach(source, owner) do
    items = Map.get(source, :attachments, [])

    with true <- is_list(items) and length(items) <= 100,
         true <- Enum.all?(items, &valid_attachment?/1),
         refs = Enum.map(items, & &1["uploadRef"]),
         true <- Enum.uniq(refs) == refs,
         {:ok, assets} <- resolve(refs, source, false) do
      now = DateTime.utc_now(:second)

      rows =
        items
        |> Enum.with_index()
        |> Enum.map(fn {item, position} ->
          common = %{
            asset_id: Map.fetch!(assets, item["uploadRef"]),
            position: position,
            inserted_at: now,
            updated_at: now
          }

          attachment_row(owner, source, common, Map.get(item, "visibility", "inherit"))
        end)

      schema = if match?(%Comment{}, owner), do: CommentAssetRef, else: ArticleAssetRef
      {count, _} = Repo.insert_all(schema, rows)
      {:ok, count}
    else
      false -> {:error, :invalid_upload_claim}
      error -> error
    end
  end

  defp attachment_row(%Comment{id: id}, _, common, visibility) do
    Map.merge(common, %{comment_id: id, visibility: String.to_existing_atom(visibility)})
  end

  defp attachment_row(work, source, common, visibility) do
    Map.merge(common, %{
      working_copy_id: work.id,
      community_id: source.upload_scope.community_id,
      usage: :attachment,
      meta: %{"visibility" => visibility}
    })
  end

  defp valid_attachment?(%{"uploadRef" => ref} = item) when is_binary(ref) do
      byte_size(ref) in 1..160 and
        Map.get(item, "visibility", "inherit") in ["inherit", "admins_only"]
  end

  defp valid_attachment?(_), do: false
end
