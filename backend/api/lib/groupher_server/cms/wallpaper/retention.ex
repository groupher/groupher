defmodule GroupherServer.CMS.Wallpaper.Retention do
  @moduledoc """
  Retains active/recent Wallpaper Snapshots and removes expired lifecycle data.

  Business position:

      CMS.Wallpaper facade / Wallpaper.Workflow
        -> Wallpaper.Retention
        -> Repo / CMS.Assets deletion
  """

  import Ecto.Query, only: [from: 2]

  alias GroupherServer.{CMS, Repo}

  alias CMS.Model.{
    Community,
    CommunityAsset,
    CommunityWallpaper,
    WallpaperPublishReceipt,
    WallpaperSnapshot,
    WallpaperSnapshotImage
  }

  alias CMS.Wallpaper.Query

  @publish_receipt_retention_seconds 30 * 24 * 60 * 60
  @snapshot_delete_grace_seconds 2 * 60 * 60
  @orphan_asset_grace_seconds 30 * 60

  @doc """
  Returns the configured publish-receipt retention window in seconds.

  ## Examples

      is_integer(Retention.publish_receipt_retention_seconds())
      #=> true
  """
  @spec publish_receipt_retention_seconds() :: pos_integer()
  def publish_receipt_retention_seconds, do: @publish_receipt_retention_seconds

  @doc """
  Deletes expired receipts, snapshots, and unreferenced generated assets.

  Database lifecycle rows are cleaned locally; provider cleanup remains an
  idempotent Assets workflow. The returned summary is safe for worker telemetry.
  """
  @spec reconcile_lifecycle() :: {:ok, map()} | {:error, term()}
  def reconcile_lifecycle do
    now = DateTime.utc_now(:second)

    Repo.transact_result(fn -> reconcile_lifecycle_in_transaction(now) end)
  end

  defp reconcile_lifecycle_in_transaction(now) do
    receipt_count =
      from(receipt in WallpaperPublishReceipt, where: receipt.expires_at <= ^now)
      |> Repo.delete_all()
      |> elem(0)

    active_refs =
      from(state in CommunityWallpaper,
        select: [state.active_light_snapshot_ref, state.active_dark_snapshot_ref]
      )
      |> Repo.all()
      |> List.flatten()
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    snapshots =
      from(snapshot in WallpaperSnapshot,
        where: not is_nil(snapshot.delete_after) and snapshot.delete_after <= ^now,
        lock: "FOR UPDATE SKIP LOCKED"
      )
      |> Repo.all()
      |> Enum.reject(&MapSet.member?(active_refs, &1.public_ref))

    delete_expired_snapshots(snapshots)

    cutoff = DateTime.add(now, -@orphan_asset_grace_seconds, :second)

    orphan_assets =
      from(asset in CommunityAsset,
        left_join: image in WallpaperSnapshotImage,
        on: image.asset_public_ref == asset.public_ref,
        where:
          asset.status == :active and is_nil(asset.deleted_at) and
            like(asset.storage_key, ^"%/wallpaper-generated/%") and asset.inserted_at <= ^cutoff and
            is_nil(image.id),
        select: {asset.community_id, asset.public_ref}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    communities = load_communities(Map.keys(orphan_assets))

    Enum.each(orphan_assets, fn {community_id, refs} ->
      CMS.Assets.delete_generated_assets(fetch_community!(communities, community_id), refs)
    end)

    {:ok,
     %{
       orphan_assets: orphan_assets |> Map.values() |> List.flatten() |> length(),
       receipts: receipt_count,
       snapshots: length(snapshots)
     }}
  end

  defp delete_expired_snapshots([]), do: {:ok, :pass}

  defp delete_expired_snapshots(snapshots) do
    communities = snapshots |> Enum.map(& &1.community_id) |> load_communities()
    snapshot_refs = Enum.map(snapshots, & &1.public_ref)

    refs_by_snapshot =
      from(image in WallpaperSnapshotImage,
        where: image.wallpaper_snapshot_ref in ^snapshot_refs,
        order_by: [asc: image.profile],
        select: {image.wallpaper_snapshot_ref, image.asset_public_ref}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Enum.each(snapshots, fn snapshot ->
      community = fetch_community!(communities, snapshot.community_id)
      refs = Map.get(refs_by_snapshot, snapshot.public_ref, [])
      CMS.Assets.delete_generated_assets(community, refs)
      Repo.delete!(snapshot)
    end)

    {:ok, :pass}
  end

  defp load_communities([]), do: %{}

  defp load_communities(ids) do
    from(community in Community, where: community.id in ^ids)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp fetch_community!(communities, id) do
    case Map.fetch(communities, id) do
      {:ok, community} -> community
      :error -> raise Ecto.NoResultsError, queryable: from(c in Community, where: c.id == ^id)
    end
  end

  @doc "Marks all but the five active/recent supported snapshots for deferred deletion."
  @spec retain_latest_snapshots(integer(), map(), DateTime.t()) ::
          {non_neg_integer(), nil}
  def retain_latest_snapshots(community_id, state, now) do
    active_refs =
      [state.active_light_snapshot_ref, state.active_dark_snapshot_ref]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    history_refs =
      from(snapshot in WallpaperSnapshot,
        where: snapshot.community_id == ^community_id and is_nil(snapshot.delete_after),
        order_by: [desc: snapshot.history_used_at, desc: snapshot.inserted_at]
      )
      |> Repo.all()
      |> Stream.reject(&(&1.public_ref in active_refs))
      |> Stream.filter(&Query.supported_snapshot?/1)
      |> Stream.map(& &1.public_ref)
      |> Enum.take(5 - length(active_refs))

    keep_refs = active_refs ++ history_refs

    from(snapshot in WallpaperSnapshot,
      where:
        snapshot.community_id == ^community_id and is_nil(snapshot.delete_after) and
          snapshot.public_ref not in ^keep_refs
    )
    |> Repo.update_all(
      set: [delete_after: DateTime.add(now, @snapshot_delete_grace_seconds, :second)]
    )
  end
end
