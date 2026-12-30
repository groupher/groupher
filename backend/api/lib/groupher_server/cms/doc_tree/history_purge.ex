defmodule GroupherServer.CMS.DocTree.HistoryPurge do
  @moduledoc """
  Removes the Docs aggregate only as part of a Community destroy transaction.

      locked Community destroy -> collection locks -> Queue / Release / approvals
        -> navigation / Trash -> Article versions and bodies -> stable identities

  Individual Doc deletion never calls this workflow. Shared assets and other
  Communities' content are not deleted. Queue members are removed before their
  Queue-owned WorkingCopies and Article history are purged.
  """
  import Ecto.Query

  alias GroupherServer.{Accounts, AlertWall, CMS, Repo}
  alias Accounts.Model.CollectFolderEntry
  alias CMS.Articles.{BindingInstances, MutationLock}

  alias CMS.Model.{
    ArticleBinding,
    Community,
    CommunityLifecycle,
    DocCoverCard,
    DocCoverItem,
    DocCoverPinnedDoc,
    DocsCollection,
    DocsCollectionSetting
  }

  alias Helper.ORM.AdvisoryLock

  @doc "Purges community-owned Docs history after the locked destroy transition."
  def run(%CommunityLifecycle{state: :destroy, community_id: id}, operation_ref) do
    if Repo.in_transaction?() do
      with {:ok, :pass} <- lock_collections(id) do
        purge(id, operation_ref)
      end
    else
      {:error, :transaction_required}
    end
  end

  def run(_, _), do: {:error, :community_destroy_required}

  # Community destruction covers archived collections too.
  defp lock_collections(id) do
    with %Community{} <- Repo.one(from(c in Community, where: c.id == ^id, lock: "FOR UPDATE")) do
      Repo.all(
        from(c in DocsCollection,
          where: c.community_id == ^id,
          order_by: c.id,
          select: c.id
        )
      )
      |> Enum.each(fn collection_id ->
        {:ok, :acquired} = AdvisoryLock.acquire!("docs_site:#{id}:#{collection_id}")
      end)

      {:ok, :pass}
    else
      nil -> {:error, :community_destroy_required}
    end
  end

  defp purge(id, operation_ref) do
    purge_unreferenced_history(id, operation_ref)
  end

  defp purge_unreferenced_history(id, operation_ref) do
    rows =
      Repo.query!(
        "SELECT owner.article_id FROM cms.article_history_owners owner JOIN cms.articles article ON article.id=owner.article_id WHERE owner.community_id=$1 AND article.thread='doc' ORDER BY owner.article_id FOR UPDATE OF owner",
        [id]
      ).rows

    ids = Enum.map(rows, &hd/1)

    Repo.query!(
      "DELETE FROM cms.article_history_owners WHERE community_id=$1 AND article_id=ANY($2::uuid[])",
      [id, ids]
    )

    retained_ids =
      Repo.query!(
        """
        SELECT DISTINCT article_id FROM cms.article_bindings
        WHERE article_id=ANY($1::uuid[]) AND community_id<>$2
        UNION
        SELECT DISTINCT article_id FROM cms.article_history_owners
        WHERE article_id=ANY($1::uuid[])
        """,
        [ids, id]
      ).rows
      |> Enum.map(&hd/1)
      |> MapSet.new()

    deletable_ids = Enum.reject(ids, &MapSet.member?(retained_ids, &1))
    article_ids = Enum.map(deletable_ids, &Ecto.UUID.load!/1)

    case MutationLock.lock_article_rows(article_ids) do
      {:ok, :pass} -> nil
      {:error, reason} -> Repo.rollback(reason)
    end

    bindings =
      Repo.all(
        from(b in ArticleBinding,
          where: b.article_id in ^article_ids,
          order_by: b.id,
          lock: "FOR UPDATE"
        )
      )

    case BindingInstances.close_for_purge_in_transaction(bindings, operation_ref) do
      {:ok, _} -> nil
      {:error, reason} -> Repo.rollback(reason)
    end

    case CMS.SearchArtiments.SourceJoint.close_docs(article_ids, operation_ref) do
      {:ok, _} -> nil
      {:error, reason} -> Repo.rollback(reason)
    end

    case AlertWall.mark_articles_deleted_in_transaction(article_ids, operation_ref) do
      {:ok, :pass} -> {:ok, :pass}
      {:error, reason} -> Repo.rollback(reason)
    end

    Repo.query!(
      "UPDATE cms.docs_publish_queues SET latest_approval_id=NULL, public_release_id=NULL WHERE community_id=$1",
      [id]
    )

    Repo.query!(
      "DELETE FROM cms.docs_queue_articles WHERE queue_id IN (SELECT id FROM cms.docs_publish_queues WHERE community_id=$1)",
      [id]
    )

    delete_community("docs_queue_tree_changes", id)
    delete_community("docs_post_publish_conflicts", id)
    delete_community("docs_publication_notifications", id)
    delete_community("trashed_doc_tree_nodes", id)
    delete_community("trashed_doc_articles", id)

    Repo.query!(
      "DELETE FROM cms.trash_actions WHERE community_id=$1 AND root_type='doc_tree_node'",
      [id]
    )

    Repo.delete_all(from(item in DocCoverItem, where: item.community_id == ^id))
    Repo.delete_all(from(pin in DocCoverPinnedDoc, where: pin.community_id == ^id))
    Repo.delete_all(from(card in DocCoverCard, where: card.community_id == ^id))
    delete_community("doc_tree_nodes", id)
    purge_release_history(id)
    delete_community("docs_publish_queues", id)
    delete_community("doc_tree_snapshots", id)
    purge_tree_events(id)
    Repo.delete_all(from(setting in DocsCollectionSetting, where: setting.community_id == ^id))
    retire_collections(id)

    cover_work =
      Repo.query!(
        "SELECT cover_edit_working_copy_id FROM cms.article_working_copies WHERE article_id=ANY($1::uuid[]) AND cover_edit_working_copy_id IS NOT NULL",
        [deletable_ids]
      ).rows
      |> Enum.map(&hd/1)

    cover_snapshot =
      Repo.query!(
        "SELECT cover_edit_snapshot_id FROM cms.article_snapshots WHERE article_id=ANY($1::uuid[]) AND cover_edit_snapshot_id IS NOT NULL",
        [deletable_ids]
      ).rows
      |> Enum.map(&hd/1)

    Repo.query!("DELETE FROM cms.article_lifecycles WHERE article_id=ANY($1::uuid[])", [
      deletable_ids
    ])

    Repo.query!("DELETE FROM cms.article_publics WHERE article_id=ANY($1::uuid[])", [
      deletable_ids
    ])

    Repo.query!(
      "DELETE FROM cms.article_asset_refs WHERE working_copy_id IN (SELECT id FROM cms.article_working_copies WHERE article_id=ANY($1::uuid[])) OR snapshot_id IN (SELECT id FROM cms.article_snapshots WHERE article_id=ANY($1::uuid[]))",
      [deletable_ids]
    )

    Repo.query!("DELETE FROM cms.article_working_copies WHERE article_id=ANY($1::uuid[])", [
      deletable_ids
    ])

    case purge_article_events(deletable_ids) do
      {:ok, :pass} -> {:ok, :pass}
      {:error, reason} -> Repo.rollback(reason)
    end

    Repo.query!("DELETE FROM cms.article_snapshots WHERE article_id=ANY($1::uuid[])", [
      deletable_ids
    ])

    Repo.query!(
      "DELETE FROM cms.cover_edit_working_copies WHERE id=ANY($1::uuid[]) AND NOT EXISTS (SELECT 1 FROM cms.article_working_copies w WHERE w.cover_edit_working_copy_id=cover_edit_working_copies.id)",
      [cover_work]
    )

    Repo.query!(
      "DELETE FROM cms.cover_edit_snapshots WHERE id=ANY($1::uuid[]) AND NOT EXISTS (SELECT 1 FROM cms.article_snapshots s WHERE s.cover_edit_snapshot_id=cover_edit_snapshots.id)",
      [cover_snapshot]
    )

    Repo.delete_all(from(e in CollectFolderEntry, where: e.article_id in ^article_ids))

    Repo.query!("DELETE FROM cms.articles WHERE id=ANY($1::uuid[])", [deletable_ids])

    {:ok, :purged}
  end

  defp purge_article_events(article_ids) do
    result =
      Repo.query!(
        """
        DELETE FROM cms.article_events AS event
        WHERE event.article_id=ANY($1::uuid[])
          AND NOT EXISTS (
            SELECT 1
            FROM cms.article_events AS child
            WHERE child.article_id=event.article_id
              AND child.previous_event_id=event.id
          )
        """,
        [article_ids]
      )

    if result.num_rows > 0 do
      purge_article_events(article_ids)
    else
      case Repo.query!(
             "SELECT EXISTS(SELECT 1 FROM cms.article_events WHERE article_id=ANY($1::uuid[]))",
             [article_ids]
           ).rows do
        [[false]] -> {:ok, :pass}
        [[true]] -> {:error, :article_event_history_purge_incomplete}
      end
    end
  end

  defp purge_release_history(id) do
    approvals =
      Repo.query!(
        "DELETE FROM cms.docs_publish_approvals a WHERE community_id=$1 AND NOT EXISTS (SELECT 1 FROM cms.doc_publish_releases r WHERE r.approval_id=a.id)",
        [id]
      ).num_rows

    releases =
      Repo.query!(
        "DELETE FROM cms.doc_publish_releases r WHERE community_id=$1 AND NOT EXISTS (SELECT 1 FROM cms.doc_publish_releases child WHERE child.base_release_id=r.id) AND NOT EXISTS (SELECT 1 FROM cms.docs_publish_approvals a WHERE a.base_release_id=r.id)",
        [id]
      ).num_rows

    [[remaining]] =
      Repo.query!(
        "SELECT (SELECT count(*) FROM cms.docs_publish_approvals WHERE community_id=$1)+(SELECT count(*) FROM cms.doc_publish_releases WHERE community_id=$1)",
        [id]
      ).rows

    cond do
      remaining == 0 -> {:ok, :purged}
      approvals + releases > 0 -> purge_release_history(id)
      true -> Repo.rollback(:docs_history_dependency_cycle)
    end
  end

  defp purge_tree_events(id) do
    count =
      Repo.query!(
        "DELETE FROM cms.doc_tree_events e WHERE community_id=$1 AND NOT EXISTS (SELECT 1 FROM cms.doc_tree_events child WHERE child.reverts_event_id=e.id)",
        [id]
      ).num_rows

    [[remaining]] =
      Repo.query!("SELECT count(*) FROM cms.doc_tree_events WHERE community_id=$1", [id]).rows

    cond do
      remaining == 0 -> {:ok, :purged}
      count > 0 -> purge_tree_events(id)
      true -> Repo.rollback(:docs_tree_history_dependency_cycle)
    end
  end

  # 导入任务和来源映射有独立留存期。仅保留仍被引用的集合归属，关闭全部入口。
  defp retire_collections(id) do
    jobs =
      from(t in CMS.Import.Model.Job.Target,
        where: t.community_id == ^id and not is_nil(t.collection_id),
        select: t.collection_id
      )

    sources =
      from(m in CMS.Import.Model.ImportSourceMapping,
        where: m.community_id == ^id,
        select: m.collection_id
      )

    owned = from(c in DocsCollection, where: c.community_id == ^id)

    Repo.delete_all(
      from(c in owned, where: c.id not in subquery(jobs) and c.id not in subquery(sources))
    )

    now = DateTime.utc_now(:second)

    Repo.update_all(from(c in owned, where: is_nil(c.archived_at)),
      set: [archived_at: now, updated_at: now]
    )
  end

  defp delete_community(table, id) do
    Repo.query!("DELETE FROM cms.#{table} WHERE community_id=$1", [id])
    {:ok, :deleted}
  end
end
