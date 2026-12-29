defmodule GroupherServer.CMS.Assets.WidgetUploads do
  @moduledoc """
  Expires completed Widget uploads that have outlived the draft retry window.
  A submission shares locks on both upload and asset until its content references
  commit. Cleanup takes conflicting locks and records the provider effect in
  the same transaction as expiry. Each asset commits independently.

      ExpireWidgetUploads -> Assets.GC -> Assets.Persist + Assets.Effects -> Assets Hub
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Assets.{Effects, GC, Persist}
  alias CMS.Model.{AssetUpload, AssetUsageCompleteness, Community}

  @retention_seconds 7 * 24 * 60 * 60
  @batch_size 100

  @doc "Processes one bounded sweep of completed uploads, ordered oldest first."
  def expire(%DateTime{} = now) do
    query = candidates(DateTime.add(now, -@retention_seconds, :second))

    ids =
      query
      |> order_by([upload: u], asc: u.completed_at, asc: u.id)
      |> limit(@batch_size)
      |> select([upload: u], u.id)
      |> Repo.all()

    Enum.reduce_while(ids, {:ok, 0}, fn id, {:ok, count} ->
      case Repo.transact_result(fn -> expire_one(query, id) end) do
        {:ok, expired} -> {:cont, {:ok, count + expired}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp candidates(cutoff) do
    # submission_command_id survives installation removal. Only Widget intents set it.
    from(asset in exclude(GC.eligible_assets(cutoff), :select),
      join: u in AssetUpload,
      as: :upload,
      on: u.asset_id == asset.id and u.community_id == asset.community_id,
      where:
        not is_nil(u.submission_command_id) and u.state == :completed and
          u.completed_at <= ^cutoff,
      where: asset.requires_reader_access,
      where:
        exists(
          from(c in AssetUsageCompleteness,
            where: c.community_id == parent_as(:asset).community_id and c.status == :completed
          )
        )
    )
  end

  defp expire_one(query, id) do
    upload =
      query
      |> where([upload: u], u.id == ^id)
      |> select([upload: u], u)
      |> lock("FOR UPDATE SKIP LOCKED")
      |> Repo.one()

    case upload do
      nil ->
        {:ok, 0}

      %AssetUpload{} ->
        with {:ok, asset} <- Persist.delete(%Community{id: upload.community_id}, upload.asset_id),
             {:ok, _event} <- Effects.enqueue_provider_delete(asset, upload.submission_command_id),
             {:ok, _upload} <- Repo.update(Ecto.Changeset.change(upload, state: :expired)) do
          {:ok, 1}
        end
    end
  end
end
