defmodule GroupherServer.Repo.Migrations.ScopeDocCollections do
  use Ecto.Migration

  @prefix "cms"
  @scope [:community_id, :collection_id]
  @tables ~w(
    doc_tree_nodes doc_tree_events doc_tree_snapshots doc_publish_releases
    docs_publish_queues docs_publish_approvals docs_queue_tree_changes
    docs_post_publish_conflicts doc_cover_cards doc_cover_items doc_cover_pinned_docs
    trashed_doc_tree_nodes docs_publication_notifications
  )a

  @history_guards [
    {:docs_publish_approvals, :docs_approval_seal_guard},
    {:doc_publish_releases, :doc_publish_releases_seal_guard},
    {:doc_tree_snapshots, :docs_cutover_tree_immutable}
  ]

  @tree_indexes [
    {:doc_tree_nodes_community_id_stage_node_id_index, [:node_id], nil},
    {:doc_tree_nodes_community_id_stage_doc_id_index, [:doc_id],
     "type = 'page' AND doc_id IS NOT NULL"},
    {:docs_cutover_tree_root_index, [:index], "type = 'tab' AND parent_node_id IS NULL"},
    {:docs_cutover_tree_root_title, [:title], "type = 'tab' AND parent_node_id IS NULL"},
    {:docs_cutover_tree_navigation_index, [:parent_node_id, :index],
     "type IN ('group','page','link')"},
    {:docs_cutover_tree_navigation_title, [:parent_node_id, :title],
     "type IN ('group','page','link')"},
    {:docs_cutover_tree_pin_index, [:parent_node_id, :index], "type = 'pin'"}
  ]

  def up do
    execute("LOCK TABLE cms.docs_collection_settings IN SHARE MODE")

    for name <- @tables do
      alter table(name, prefix: @prefix) do
        add(:collection_id, :uuid)
      end
    end

    backfill_collections()
    scope_tree()
    scope_history()
    scope_queue()
    scope_covers()
    scope_trash()
    scope_conflicts_and_notifications()
  end

  def down do
    raise "Multiple Docs collections cannot be collapsed into a single community queue"
  end

  defp backfill_collections do
    # 封存记录只补归属。DDL 持有排他锁，事务回滚时会一并恢复触发器。
    for {name, guard} <- @history_guards do
      execute("ALTER TABLE cms.#{name} DISABLE TRIGGER #{guard}")
    end

    for name <- @tables do
      execute("""
      UPDATE cms.#{name} AS target
      SET collection_id = settings.default_collection_id
      FROM cms.docs_collection_settings AS settings
      WHERE settings.community_id = target.community_id
      """)
    end

    # 先执行延迟封存检查，避免后续 DDL 遇到待处理的触发器事件。
    execute("SET CONSTRAINTS ALL IMMEDIATE")

    for {name, guard} <- @history_guards do
      execute("ALTER TABLE cms.#{name} ENABLE TRIGGER #{guard}")
    end

    for name <- @tables do
      alter table(name, prefix: @prefix) do
        modify(:collection_id, :uuid, null: false)
      end

      execute("""
      ALTER TABLE cms.#{name}
      ADD CONSTRAINT #{name}_collection_id_fkey
      FOREIGN KEY (collection_id, community_id)
      REFERENCES cms.docs_collections(id, community_id) ON DELETE RESTRICT
      """)
    end
  end

  defp scope_tree do
    drop(constraint(:doc_tree_nodes, :docs_cutover_node_parent_fkey, prefix: @prefix))

    for {name, fields, predicate} <- @tree_indexes do
      drop(index(:doc_tree_nodes, [:community_id, :stage | fields], name: name, prefix: @prefix))

      create(
        unique_index(:doc_tree_nodes, @scope ++ [:stage | fields],
          name: name,
          where: predicate,
          prefix: @prefix
        )
      )
    end

    create(unique_index(:doc_tree_nodes, [:id | @scope], prefix: @prefix))

    create(
      index(:doc_tree_nodes, [:doc_id | @scope],
        prefix: @prefix,
        where: "stage = 'public' AND type = 'page'"
      )
    )

    execute("""
    ALTER TABLE cms.doc_tree_nodes
    ADD CONSTRAINT docs_cutover_node_parent_fkey
    FOREIGN KEY (community_id, collection_id, stage, parent_node_id)
    REFERENCES cms.doc_tree_nodes(community_id, collection_id, stage, node_id)
    DEFERRABLE INITIALLY DEFERRED
    """)
  end

  defp scope_history do
    for name <- [
          :doc_tree_events,
          :doc_tree_snapshots,
          :doc_publish_releases,
          :docs_publish_approvals,
          :docs_publish_queues
        ] do
      create(unique_index(name, [:id | @scope], prefix: @prefix))
    end

    create(
      unique_index(:docs_publish_approvals, [:id, :queue_id | @scope],
        name: :docs_publish_approvals_queue_scope_index,
        prefix: @prefix
      )
    )

    create(
      unique_index(:doc_tree_events, @scope ++ [:tree_lock_version, :ordinal],
        name: :doc_tree_events_scope_version_ordinal_index,
        prefix: @prefix
      )
    )

    create(unique_index(:doc_publish_releases, @scope ++ [:queue_revision], prefix: @prefix))

    replace_owner(
      :doc_tree_events,
      :docs_cutover_tree_event_revert_owner_fkey,
      :reverts_event_id,
      :doc_tree_events
    )

    replace_owner(
      :docs_queue_tree_changes,
      :docs_cutover_tree_change_event_owner_fkey,
      :source_event_id,
      :doc_tree_events
    )

    replace_owner(
      :doc_publish_releases,
      :docs_cutover_release_tree_owner_fkey,
      :tree_snapshot_id,
      :doc_tree_snapshots
    )

    replace_owner(
      :doc_publish_releases,
      :docs_cutover_release_base_owner_fkey,
      :base_release_id,
      :doc_publish_releases
    )

    replace_owner(
      :doc_publish_releases,
      :docs_cutover_release_approval_owner_fkey,
      :approval_id,
      :docs_publish_approvals
    )

    replace_owner(
      :docs_publish_approvals,
      :docs_cutover_approval_base_owner_fkey,
      :base_release_id,
      :doc_publish_releases
    )

    replace_owner(
      :docs_publish_queues,
      :docs_cutover_queue_public_release_owner_fkey,
      :public_release_id,
      :doc_publish_releases
    )

    drop(index(:doc_tree_events, [:community_id, :tree_lock_version, :ordinal], prefix: @prefix))
    drop(index(:doc_tree_events, [:id, :community_id], prefix: @prefix))
    drop(index(:doc_tree_snapshots, [:id, :community_id], prefix: @prefix))
    drop(index(:doc_publish_releases, [:id, :community_id], prefix: @prefix))
    drop(index(:docs_publish_approvals, [:id, :community_id], prefix: @prefix))
  end

  defp scope_queue do
    replace_owner(
      :docs_publish_approvals,
      :docs_publish_approval_queue_owner_fkey,
      :queue_id,
      :docs_publish_queues
    )

    replace_owner(
      :docs_queue_tree_changes,
      :docs_queue_tree_change_queue_owner_fkey,
      :queue_id,
      :docs_publish_queues,
      "CASCADE"
    )

    drop(constraint(:docs_publish_queues, :docs_queue_approval_owner_fkey, prefix: @prefix))

    execute("""
    ALTER TABLE cms.docs_publish_queues
    ADD CONSTRAINT docs_queue_approval_owner_fkey
    FOREIGN KEY (latest_approval_id, id, community_id, collection_id)
    REFERENCES cms.docs_publish_approvals(id, queue_id, community_id, collection_id)
    ON DELETE RESTRICT
    """)

    # 队列初始化按全局唯一的集合 ID 处理并发插入。
    create(unique_index(:docs_publish_queues, [:collection_id], prefix: @prefix))
    drop(index(:docs_publish_queues, [:community_id], prefix: @prefix))
    drop(index(:docs_publish_queues, [:id, :community_id], prefix: @prefix))
    drop(index(:docs_publish_approvals, [:id, :queue_id, :community_id], prefix: @prefix))
  end

  defp scope_covers do
    create(unique_index(:doc_cover_cards, [:id | @scope], prefix: @prefix))

    for {name, field, index_name} <- [
          {:doc_cover_cards, :group_node_id, :doc_cover_cards_community_group_node_index},
          {:doc_cover_pinned_docs, :node_id, :doc_cover_pinned_docs_community_node_index}
        ] do
      drop(index(name, [:community_id, field], name: index_name, prefix: @prefix))
      create(unique_index(name, @scope ++ [field], name: index_name, prefix: @prefix))
    end

    replace_owner(
      :doc_cover_cards,
      :doc_cover_cards_group_node_id_fkey,
      :group_node_id,
      :doc_tree_nodes,
      "CASCADE"
    )

    replace_owner(
      :doc_cover_items,
      :doc_cover_items_node_id_fkey,
      :node_id,
      :doc_tree_nodes,
      "CASCADE"
    )

    replace_owner(
      :doc_cover_items,
      :doc_cover_items_cover_card_id_fkey,
      :cover_card_id,
      :doc_cover_cards,
      "CASCADE"
    )

    replace_owner(
      :doc_cover_pinned_docs,
      :doc_cover_pinned_items_node_id_fkey,
      :node_id,
      :doc_tree_nodes,
      "CASCADE"
    )
  end

  defp scope_trash do
    # 通用 TrashAction 也供普通文章使用。每个目录操作只允许一个集合。
    create table(:docs_trash_scopes, primary_key: false, prefix: @prefix) do
      add(:trash_action_id, :bigint, primary_key: true)
      add(:community_id, :bigint, null: false)
      add(:collection_id, :uuid, null: false)
    end

    create(unique_index(:docs_trash_scopes, [:trash_action_id | @scope], prefix: @prefix))

    execute("""
    ALTER TABLE cms.docs_trash_scopes
    ADD CONSTRAINT docs_trash_scopes_action_fkey
      FOREIGN KEY (trash_action_id, community_id)
      REFERENCES cms.trash_actions(id, community_id) ON DELETE CASCADE,
    ADD CONSTRAINT docs_trash_scopes_collection_fkey
      FOREIGN KEY (collection_id, community_id)
      REFERENCES cms.docs_collections(id, community_id) ON DELETE RESTRICT
    """)

    execute("""
    INSERT INTO cms.docs_trash_scopes (trash_action_id, community_id, collection_id)
    SELECT DISTINCT trash_action_id, community_id, collection_id
    FROM cms.trashed_doc_tree_nodes
    """)

    execute("""
    CREATE FUNCTION cms.register_docs_trash_scope() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      INSERT INTO cms.docs_trash_scopes (trash_action_id, community_id, collection_id)
      VALUES (NEW.trash_action_id, NEW.community_id, NEW.collection_id)
      ON CONFLICT (trash_action_id) DO NOTHING;
      RETURN NEW;
    END;
    $$
    """)

    execute("""
    CREATE TRIGGER register_docs_trash_scope BEFORE INSERT ON cms.trashed_doc_tree_nodes
    FOR EACH ROW EXECUTE FUNCTION cms.register_docs_trash_scope()
    """)

    drop(
      constraint(:trashed_doc_tree_nodes, :docs_cutover_trashed_node_action_owner_fkey,
        prefix: @prefix
      )
    )

    execute("""
    ALTER TABLE cms.trashed_doc_tree_nodes
    ADD CONSTRAINT docs_cutover_trashed_node_action_owner_fkey
    FOREIGN KEY (trash_action_id, community_id, collection_id)
    REFERENCES cms.docs_trash_scopes(trash_action_id, community_id, collection_id)
    ON DELETE RESTRICT
    """)
  end

  defp scope_conflicts_and_notifications do
    execute("""
    ALTER TABLE cms.docs_post_publish_conflicts
    DROP CONSTRAINT docs_post_publish_conflicts_pkey,
    ADD PRIMARY KEY (community_id, collection_id, article_id)
    """)

    drop(
      index(:docs_publication_notifications, [:community_id, :user_id, :inserted_at],
        prefix: @prefix
      )
    )

    create(
      index(:docs_publication_notifications, @scope ++ [:user_id, :inserted_at],
        name: :docs_publication_notifications_scope_recipient_index,
        prefix: @prefix
      )
    )
  end

  defp replace_owner(name, constraint_name, field, target, on_delete \\ "RESTRICT") do
    drop(constraint(name, constraint_name, prefix: @prefix))

    execute("""
    ALTER TABLE cms.#{name}
    ADD CONSTRAINT #{constraint_name}
    FOREIGN KEY (#{field}, community_id, collection_id)
    REFERENCES cms.#{target}(id, community_id, collection_id)
    ON DELETE #{on_delete}
    """)
  end
end
