defmodule GroupherServer.CMS.Assets.Effects do
  @moduledoc """
  Owns durable provider-delete effect intents for the Assets context.

  Effects are inserted into the caller-owned transaction. This module does not
  load or mutate asset authority, open a transaction, or deliver to the
  provider inline.

      Commands / Workflow
        -> Assets.Persist
        -> Assets.Effects
        -> CMS.Outbox
        -> Asset cleanup worker
  """

  alias GroupherServer.CMS
  alias CMS.Model.{CommunityApplicationLogoUpload, CommunityAsset}
  alias CMS.Outbox.DedupeKey

  @doc "Records a provider-delete intent for a deleted community asset."
  @spec enqueue_provider_delete(CommunityAsset.t(), Ecto.UUID.t()) ::
          {:ok, CMS.Outbox.Event.t()} | {:error, term()}
  def enqueue_provider_delete(%CommunityAsset{} = asset, operation_ref)
      when is_binary(operation_ref) do
    register(delete_attrs(asset, operation_ref))
  end

  @doc "在已有事务中交接已删除的原对象和不可跳过的唤醒。"
  def handoff(%CommunityAsset{} = asset, operation_ref) do
    with {:ok, attrs} <- directed_attrs(asset, operation_ref),
         {:ok, event} <- register(attrs),
         {:ok, :registered} <- verify_handoff(asset, operation_ref) do
      {:ok, event}
    end
  end

  @doc "复核原对象的删除事实、目标和唤醒。"
  def verify_handoff(%CommunityAsset{} = asset, operation_ref) do
    with {:ok, attrs} <- directed_attrs(asset, operation_ref),
         {:ok, event} <- CMS.Outbox.Directed.verify(attrs),
         {:ok, %{community_id: id, deleted_at: deleted}} <-
           CMS.Assets.Deletion.provider_delete_target(event),
         true <- id == asset.community_id and deleted == asset.deleted_at do
      {:ok, :registered}
    else
      _ -> {:error, :handoff_unverified}
    end
  end

  defp register(attrs) do
    case CMS.Outbox.send(attrs) do
      {:ok, event} when is_map_key(attrs.data, "directed") ->
        CMS.Outbox.Directed.register(event, attrs)

      result ->
        result
    end
  end

  defp directed_attrs(asset, ref) do
    with {:ok, endpoint} <- CMS.Assets.Deletion.endpoint_digest() do
      attrs = delete_attrs(asset, ref)
      {:ok, %{attrs | data: Map.merge(attrs.data, %{"directed" => "v1", "endpoint" => endpoint})}}
    end
  end

  defp delete_attrs(asset, operation_ref) do
    %{
      event: "asset.provider_delete",
      worker: GroupherServer.Jobs.CMSOutboxAsset,
      resource_type: "community_asset",
      resource_id: asset.id,
      operation_ref: operation_ref,
      dedupe_key: DedupeKey.encode([asset.public_ref, asset.storage, asset.storage_key]),
      data: %{
        "asset_id" => asset.id,
        "public_ref" => asset.public_ref,
        "storage" => asset.storage,
        "storage_key" => asset.storage_key
      }
    }
  end

  @doc "Records a provider-delete intent for an expired application upload."
  @spec enqueue_application_upload_delete(CommunityApplicationLogoUpload.t(), String.t()) ::
          {:ok, CMS.Outbox.Event.t()} | {:error, term()}
  def enqueue_application_upload_delete(upload, operation_ref)
      when is_map(upload) and is_binary(operation_ref) do
    CMS.Outbox.send(%{
      event: "asset.application_upload_provider_delete",
      worker: GroupherServer.Jobs.CMSOutboxAsset,
      resource_type: "application_logo_upload",
      resource_id: upload.id,
      operation_ref: operation_ref,
      dedupe_key: DedupeKey.encode([upload.public_ref, upload.storage, upload.storage_key]),
      data: %{
        id: upload.id,
        public_ref: upload.public_ref,
        storage: upload.storage,
        storage_key: upload.storage_key
      }
    })
  end

  def enqueue_application_upload_delete(_upload, _operation_ref) do
    {:error, :asset_operation_ref_required}
  end

  @doc "Delivers a community-asset provider-delete intent after commit."
  @spec deliver_provider_delete(CommunityAsset.t()) :: {:ok, term()} | {:error, term()}
  def deliver_provider_delete(%CommunityAsset{} = asset) do
    CMS.Assets.Deletion.deliver(asset)
  end

  @doc "Delivers an application-upload provider-delete intent after commit."
  @spec deliver_application_upload_delete(map()) :: {:ok, term()} | {:error, term()}
  def deliver_application_upload_delete(data) when is_map(data) do
    CMS.Assets.Deletion.deliver_application_upload(data)
  end

  @doc "Projects immutable business fields for duplicate Outbox comparison."
  def payload_projection(event, data) do
    case event do
      "asset.application_upload_provider_delete" ->
        CMS.Outbox.Event.project_fields(data, ["id", "public_ref", "storage", "storage_key"])

      "asset.provider_delete" ->
        fields = ["asset_id", "public_ref", "storage", "storage_key"]

        CMS.Outbox.Event.project_fields(
          data,
          if(data["directed"] == "v1", do: ["directed", "endpoint" | fields], else: fields)
        )

      _ ->
        {:error, {:outbox_event_owner_missing, event}}
    end
  end
end
