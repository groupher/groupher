defmodule GroupherServer.Repo.Migrations.ScopeDocReleaseReceipts do
  use Ecto.Migration
  import Ecto.Query, only: [from: 2]

  def up do
    repo().update_all(backfill_query(), [])
  end

  def backfill_query do
    # 同一发布有多份认领时全部保留原状，交由人工复核。
    claims =
      from(receipt in "command_receipts",
        prefix: "cms",
        where: receipt.command == "doc.release_queue",
        group_by: fragment("?->'data'->>'release_id'", receipt.confirmation),
        having: count(receipt.id) == 1,
        select: %{
          release_id: fragment("?->'data'->>'release_id'", receipt.confirmation)
        }
      )

    # 仅补齐旧版完整回执。发布及其目录快照必须共同证明集合归属。
    from(receipt in "command_receipts",
      prefix: "cms",
      join: release in "doc_publish_releases",
      prefix: "cms",
      on: fragment("?::text = ?->'data'->>'release_id'", release.id, receipt.confirmation),
      join: claim in subquery(claims),
      on: claim.release_id == fragment("?::text", release.id),
      join: snapshot in "doc_tree_snapshots",
      prefix: "cms",
      on:
        snapshot.id == release.tree_snapshot_id and
          snapshot.community_id == release.community_id and
          snapshot.collection_id == release.collection_id,
      join: collection in "docs_collections",
      prefix: "cms",
      on:
        collection.id == release.collection_id and collection.community_id == release.community_id,
      where:
        receipt.command == "doc.release_queue" and release.sealed == true and
          not is_nil(receipt.operation_ref) and receipt.initiator_type == "user" and
          receipt.initiator_key == fragment("?::text", release.published_by_id) and
          receipt.resource_type == "community" and
          receipt.resource_id == fragment("?::text", release.community_id),
      where:
        fragment(
          """
          ? = jsonb_build_object('schema_version', 1, 'operation', 'doc.release_queue',
            'data', jsonb_build_object('community_id', ?, 'release_id', ?, 'queue_revision', ?::numeric + 1))
          """,
          receipt.confirmation,
          release.community_id,
          release.id,
          release.queue_revision
        ),
      update: [
        set: [
          confirmation:
            fragment(
              "jsonb_set(?, '{data,collection_id}', to_jsonb(?))",
              receipt.confirmation,
              release.collection_id
            )
        ]
      ]
    )
  end

  def down do
    raise "Cannot remove verified collection identities from release receipts"
  end
end
