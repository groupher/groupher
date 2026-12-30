defmodule GroupherServer.CMS.Assets.Persist do
  @moduledoc """
  Persistence primitives for user-owned CommunityAsset mutations.

  Gate/Command owns admission and the surrounding transaction. This module only
  locks and writes the canonical asset row. Provider cleanup is an explicit
  Outbox effect owned by the Command or maintenance workflow.

      Command / maintenance workflow
        -> Gate / workflow transaction
        -> Assets.Persist
        -> community_assets
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Assets.Completeness
  alias CMS.Assets.ErrorCat, as: AssetErrorCat
  alias CMS.Model.{ArticleAssetRef, CommentAssetRef, Community, CommunityAsset}
  alias Helper.ORM

  @asset_url_conflict_target {:unsafe_fragment,
                              "(community_id, url_hash) WHERE deleted_at IS NULL"}

  @doc "Upserts an active asset inside the caller's transaction, preserving storage identity ownership."
  @spec register(Community.t(), map(), User.t() | nil) ::
          {:ok, CommunityAsset.t()} | {:error, term()}
  def register(%Community{id: community_id}, attrs, user \\ nil) when is_map(attrs) do
    attrs =
      attrs
      |> Map.put(:community_id, community_id)
      |> put_uploader(user)
      |> put_default_status()
      |> put_default_asset_type()
      |> Map.put_new(:archived_at, nil)

    if Repo.in_transaction?() do
      upsert_active_asset(attrs)
    else
      {:error, :transaction_required}
    end
  end

  @doc "Soft-deletes an active asset only when it has no references and the usage fence is complete."
  @spec delete(Community.t(), term()) ::
          {:ok, CommunityAsset.t()} | {:error, term()}
  def delete(%Community{id: community_id}, asset_id) do
    with {:ok, asset} <- find_active_asset_for_update(community_id, asset_id),
         {:ok, _} <- Completeness.guard(community_id),
         false <- referenced?(asset),
         {:ok, asset} <-
           ORM.update(asset, %{status: :deleted, deleted_at: DateTime.utc_now(:second)}) do
      {:ok, asset}
    else
      true -> {:error, AssetErrorCat.custom("asset is still referenced")}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Marks an active community asset archived without removing its content references."
  def archive(%Community{id: community_id}, asset_id) do
    with {:ok, asset} <- find_active_asset_for_update(community_id, asset_id) do
      ORM.update(asset, %{status: :archived, archived_at: DateTime.utc_now(:second)})
    end
  end

  @doc "Restores an archived, non-deleted community asset to active status."
  def restore(%Community{id: community_id}, asset_id) do
    with {:ok, asset} <- find_asset_for_update(community_id, asset_id) do
      case asset do
        %CommunityAsset{status: :archived, deleted_at: nil} ->
          ORM.update(asset, %{status: :active, archived_at: nil})

        _ ->
          {:error, AssetErrorCat.asset_not_restorable()}
      end
    end
  end

  defp find_active_asset_for_update(community_id, asset_id) do
    community_id
    |> CommunityAsset.active_query(asset_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
    |> case do
      nil -> {:error, AssetErrorCat.not_exist("asset not found")}
      asset -> {:ok, asset}
    end
  end

  defp find_asset_for_update(community_id, asset_id) do
    CommunityAsset
    |> where([asset], asset.community_id == ^community_id and asset.id == ^asset_id)
    |> lock("FOR UPDATE")
    |> Repo.one()
    |> case do
      nil -> {:error, AssetErrorCat.not_exist("asset not found")}
      asset -> {:ok, asset}
    end
  end

  defp upsert_active_asset(attrs) do
    cond do
      get_attr(attrs, :storage) == "docs-private" or
          match?("/api/docs/assets/" <> _, get_attr(attrs, :url)) ->
        {:error, AssetErrorCat.storage_identity_conflict()}

      storage_identity?(attrs) ->
        register_storage_identity(attrs)

      true ->
        insert_active_asset(attrs)
    end
  end

  defp register_storage_identity(attrs) do
    case lock_storage_owner(attrs) do
      %CommunityAsset{} = owner -> update_storage_owner(owner, attrs)
      nil -> insert_or_load_storage_owner(attrs)
    end
  end

  defp lock_storage_owner(attrs) do
    storage = get_attr(attrs, :storage)
    storage_key = get_attr(attrs, :storage_key)

    Repo.one(
      from(asset in CommunityAsset,
        where: asset.storage == ^storage and asset.storage_key == ^storage_key,
        lock: "FOR UPDATE"
      )
    )
  end

  defp update_storage_owner(%CommunityAsset{community_id: community_id}, attrs)
       when community_id != attrs.community_id do
    {:error, AssetErrorCat.storage_identity_conflict()}
  end

  defp update_storage_owner(%CommunityAsset{status: :deleted}, _attrs) do
    {:error, AssetErrorCat.storage_identity_conflict()}
  end

  defp update_storage_owner(%CommunityAsset{public_ref: public_ref} = owner, attrs) do
    if has_attr?(attrs, :public_ref) and get_attr(attrs, :public_ref) != public_ref do
      {:error, AssetErrorCat.storage_identity_conflict()}
    else
      attrs = Map.drop(attrs, [:status, :deleted_at, :archived_at])
      ORM.update(owner, attrs)
    end
  end

  defp insert_or_load_storage_owner(attrs) do
    changeset = CommunityAsset.changeset(%CommunityAsset{}, attrs)

    opts = [
      on_conflict: :nothing,
      conflict_target:
        {:unsafe_fragment,
         "(storage, storage_key) WHERE storage IS NOT NULL AND storage_key IS NOT NULL"},
      returning: true
    ]

    opts = Keyword.put(opts, :mode, :savepoint)

    case Repo.insert(changeset, opts) do
      {:ok, %CommunityAsset{id: nil}} ->
        case lock_storage_owner(attrs) do
          %CommunityAsset{} = owner -> update_storage_owner(owner, attrs)
          nil -> {:error, AssetErrorCat.storage_identity_conflict()}
        end

      {:ok, %CommunityAsset{} = asset} ->
        {:ok, asset}

      {:error, changeset} ->
        if unique_constraint_error?(changeset, :community_assets_storage_key_index) do
          case lock_storage_owner(attrs) do
            %CommunityAsset{} = owner -> update_storage_owner(owner, attrs)
            nil -> {:error, AssetErrorCat.storage_identity_conflict()}
          end
        else
          {:error, changeset}
        end
    end
  end

  defp insert_active_asset(attrs) do
    changeset = CommunityAsset.changeset(%CommunityAsset{}, attrs)

    set_fields =
      changeset.changes
      |> Map.drop([:community_id, :url_hash])
      |> Map.put(:updated_at, DateTime.utc_now(:second))
      |> Enum.to_list()

    opts = [
      on_conflict: [set: set_fields],
      conflict_target: @asset_url_conflict_target,
      returning: true
    ]

    opts = if Repo.in_transaction?(), do: Keyword.put(opts, :mode, :savepoint), else: opts
    Repo.insert(changeset, opts)
  end

  defp storage_identity?(attrs) do
    is_binary(get_attr(attrs, :storage)) and is_binary(get_attr(attrs, :storage_key))
  end

  defp unique_constraint_error?(%Ecto.Changeset{errors: errors}, constraint_name) do
    constraint_name = to_string(constraint_name)

    Enum.any?(errors, fn {_field, {_message, opts}} ->
      opts[:constraint] == :unique and opts[:constraint_name] == constraint_name
    end)
  end

  defp referenced?(%CommunityAsset{id: asset_id}) do
    Repo.exists?(from(ref in ArticleAssetRef, where: ref.asset_id == ^asset_id)) or
      Repo.exists?(from(ref in CommentAssetRef, where: ref.asset_id == ^asset_id)) or
      Repo.exists?(
        from(a in CMS.Model.PageAnnotation,
          where: a.image_asset_id == ^asset_id or a.thumbnail_asset_id == ^asset_id
        )
      )
  end

  defp put_uploader(attrs, %User{id: user_id}), do: Map.put(attrs, :uploader_id, user_id)
  defp put_uploader(attrs, _), do: attrs

  defp put_default_status(attrs) do
    if(has_attr?(attrs, :status), do: attrs, else: Map.put(attrs, :status, :active))
  end

  defp put_default_asset_type(attrs) do
    if has_attr?(attrs, :asset_type) do
      attrs
    else
      Map.put(attrs, :asset_type, guessed_asset_type(get_attr(attrs, :mime_type)))
    end
  end

  defp guessed_asset_type("image/" <> _), do: :image
  defp guessed_asset_type("video/" <> _), do: :video
  defp guessed_asset_type("audio/" <> _), do: :audio
  defp guessed_asset_type(_), do: :file
  defp get_attr(attrs, key), do: Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))

  defp has_attr?(attrs, key) do
    Map.has_key?(attrs, key) or Map.has_key?(attrs, Atom.to_string(key))
  end
end
