defmodule GroupherServerWeb.Resolvers.CMS.Docs do
  @moduledoc """
  Adapts Docs tree, draft, version, and publish fields to CMS Docs use cases.

      GraphQL Docs field -> this resolver -> CMS.DocTree/Articles facade
  """

  alias GroupherServer.CMS
  alias GroupherServerWeb.GraphQL.PublicAdmission

  alias CMS.Model.Community

  @doc "创建社区文档集合。"
  def create_docs_collection(
        _root,
        %{
          community: community,
          slug: slug,
          title: title,
          cur_user: actor,
          command_id: command_id
        },
        _info
      ) do
    CMS.create_docs_collection(community, %{slug: slug, title: title}, actor, command_id)
    |> collection_result()
  end

  @doc "设置默认文档集合。目标身份由命令在管理权限校验后复核。"
  def set_default_docs_collection(
        _root,
        %{community: community, collection_id: id, cur_user: actor, command_id: command_id},
        _info
      ) do
    CMS.set_default_docs_collection(community, id, actor, command_id)
    |> collection_result()
  end

  defp collection_result({:error, %Ecto.Changeset{}}), do: {:error, CMS.invalid_body_error()}

  defp collection_result({:error, :invalid_docs_collection}) do
    {:error, CMS.invalid_body_error()}
  end

  defp collection_result(result), do: result

  @doc "Approves the specified queue revision, mapping stale revisions and disallowed approvals to Docs errors."
  def approve_docs_queue(
        _root,
        %{
          community: community,
          queue_revision: revision,
          command_id: command_id,
          cur_user: actor
        },
        _info
      ) do
    case CMS.approve_docs_queue(community, revision, actor, command_id) do
      {:error, {:queue_version_conflict, _, _}} -> {:error, CMS.docs_state_conflict()}
      {:error, :docs_approval_not_allowed} -> {:error, CMS.docs_approval_not_allowed()}
      {:error, :docs_self_approval_forbidden} -> {:error, CMS.docs_self_approval_forbidden()}
      result -> result
    end
  end

  @doc "Reads a Doc editor source without creating a default copy."
  def docs_editor(_root, %{community: community, article_id: id}, %{context: %{cur_user: actor}}) do
    CMS.doc_editor(community, id, actor)
  end

  @doc "Explicitly initializes a default copy from the selected public Snapshot."
  def begin_docs_edit(
        _root,
        %{
          community: community,
          article_id: id,
          public_snapshot_id: snapshot,
          cur_user: actor,
          command_id: command_id
        },
        _info
      ) do
    case CMS.begin_doc_edit(community, id, snapshot, actor, command_id) do
      {:error, :public_conflict} -> {:error, CMS.docs_state_conflict()}
      result -> result
    end
  end

  @doc "Reads the post-publication conflict for a document in the actor's community workspace."
  def docs_post_publish_conflict(_root, %{community: community, article_id: article_id}, %{
        context: %{cur_user: actor}
      }) do
    CMS.doc_post_publish_conflict(community, article_id, actor)
  end

  @doc "Applies one choice per field; unresolved fields are returned as data, stale revisions as errors."
  def resolve_docs_post_publish(
        _root,
        %{
          community: community,
          article_id: article_id,
          working_copy_id: working_copy_id,
          default_revision: default_revision,
          public_snapshot_id: snapshot_id,
          choices: choices,
          command_id: command_id,
          cur_user: actor
        },
        _info
      ) do
    selected = Map.new(choices, &{&1.field, &1.side})

    if map_size(selected) != length(choices) do
      {:error, CMS.docs_invalid_merge_choice()}
    else
      case CMS.resolve_doc_post_publish_conflict(
             community,
             article_id,
             working_copy_id,
             default_revision,
             snapshot_id,
             selected,
             actor,
             command_id
           ) do
        {:error, {:merge_conflict, fields}} -> {:ok, %{conflict_fields: fields}}
        {:error, {:default_revision_conflict, _, _}} -> {:error, CMS.docs_state_conflict()}
        {:error, :public_conflict} -> {:error, CMS.docs_state_conflict()}
        {:error, :doc_conflict_or_owner_not_found} -> {:error, CMS.docs_state_conflict()}
        {:error, :invalid_doc_default_owner} -> {:error, CMS.docs_state_conflict()}
        {:error, :invalid_conflict_choice} -> {:error, CMS.docs_invalid_merge_choice()}
        result -> result
      end
    end
  end

  @doc "Saves edits to a queued document, reporting a state conflict if the queue or copy revision is stale."
  def save_docs_queue_copy(
        _root,
        %{
          community: community,
          article_id: article_id,
          queue_revision: queue_revision,
          working_copy_revision: work_revision,
          command_id: command_id,
          cur_user: actor
        } = args,
        _info
      ) do
    attrs =
      Map.drop(args, [
        :community,
        :article_id,
        :queue_revision,
        :working_copy_revision,
        :command_id,
        :cur_user
      ])

    case CMS.save_docs_queue_copy(
           community,
           queue_revision,
           article_id,
           work_revision,
           attrs,
           actor,
           command_id
         ) do
      {:error, {:queue_version_conflict, _, _}} ->
        {:error, CMS.docs_queue_version_conflict()}

      {:error, {:queue_work_revision_conflict, _, _}} ->
        {:error, CMS.docs_queue_copy_revision_conflict()}

      result ->
        result
    end
  end

  @doc "Merges a queued copy using distinct field choices; unresolved conflicts are returned in the payload."
  def merge_docs_queue_copy(
        _root,
        %{
          community: community,
          queue_revision: queue_revision,
          article_id: article_id,
          default_revision: default_revision,
          working_copy_revision: work_revision,
          choices: choices,
          command_id: command_id,
          cur_user: actor
        },
        _info
      ) do
    selected = Map.new(choices, &{&1.field, &1.side})

    if map_size(selected) != length(choices) do
      {:error, CMS.docs_invalid_merge_choice()}
    else
      case CMS.merge_docs_queue_copy(
             community,
             queue_revision,
             article_id,
             default_revision,
             work_revision,
             selected,
             actor,
             command_id
           ) do
        {:error, {:merge_conflict, conflict}} ->
          {:ok, %{conflict: conflict}}

        {:error, {:queue_version_conflict, _, _}} ->
          {:error, CMS.docs_state_conflict()}

        {:error, {:default_revision_conflict, _, _}} ->
          {:error, CMS.docs_state_conflict()}

        {:error, {:queue_work_revision_conflict, _, _}} ->
          {:error, CMS.docs_state_conflict()}

        {:error, :invalid_conflict_choice} ->
          {:error, CMS.docs_invalid_merge_choice()}

        result ->
          result
      end
    end
  end

  @doc "读取社区的公开文档集合及默认入口。"
  def docs_collections(_root, %{community: %Community{} = community}, info) do
    publication_read_result(CMS.docs_collections(community, PublicAdmission.viewer(info)))
  end

  @doc "读取选定集合的公开文档树。"
  def doc_public_tree(_root, %{community: %Community{} = community}, info) do
    with {:ok, tree} <- CMS.public_doc_tree(community, PublicAdmission.viewer(info)) do
      GroupherServerWeb.GraphQL.PublicResult.tree(tree, info.context)
    end
  end

  @doc "只定位已公开且有权读取的页面，不从其他集合回退。"
  def doc_public_node(_root, %{community: %Community{} = community, node_id: node_id}, info) do
    CMS.public_doc_node(community, node_id, PublicAdmission.viewer(info))
  end

  @doc "读取选定集合的文档封面。"
  def doc_cover(_root, %{community: %Community{} = community} = args, %{context: context} = info) do
    with {:ok, cover} <-
           CMS.doc_cover(community, doc_cover_view(args), PublicAdmission.viewer(info)) do
      GroupherServerWeb.GraphQL.PublicResult.cover(cover, context)
    end
  end

  @doc "Reads the community's document publication queue on behalf of the signed-in actor."
  def docs_publish_queue(_root, %{community: community}, %{context: %{cur_user: actor}}) do
    CMS.docs_publish_queue(community, actor)
  end

  @doc "Reads the editable document tree for the community and signed-in actor."
  def docs_queue_member(_root, %{community: community, article_id: article_id}, %{
        context: %{cur_user: actor}
      }) do
    CMS.docs_queue_member(community, article_id, actor)
  end

  def docs_workspace_tree(_root, %{community: community}, %{context: %{cur_user: actor}}) do
    CMS.docs_workspace_tree(community, actor)
  end

  @doc "Previews removal of the selected articles from a specific queue revision."
  def docs_dequeue_preview(
        _root,
        %{community: community, queue_revision: revision, article_ids: ids},
        %{context: %{cur_user: actor}}
      ) do
    CMS.preview_docs_dequeue(community, revision, ids, actor)
  end

  @doc "Previews deletion of a workspace node against the supplied tree and queue revisions."
  def docs_workspace_delete_preview(
        _root,
        %{
          community: community,
          tree_revision: tree_revision,
          queue_revision: queue_revision,
          node_id: node_id
        },
        %{context: %{cur_user: actor}}
      ) do
    CMS.preview_docs_workspace_deletion(
      community,
      tree_revision,
      queue_revision,
      node_id,
      actor
    )
    |> workspace_result()
  end

  @doc "Purges workspace trash by trash action ID at the supplied queue revision."
  def purge_docs_workspace_trash(
        _root,
        %{
          community: community,
          queue_revision: queue_revision,
          trash_action_id: action_id,
          command_id: command_id,
          cur_user: actor
        },
        _info
      ) do
    CMS.purge_docs_workspace_trash(
      community,
      queue_revision,
      action_id,
      actor,
      command_id
    )
    |> workspace_result()
  end

  @doc "Restores a trashed node, optionally specifying a target parent and position."
  def restore_docs_workspace_node(
        _root,
        %{
          community: community,
          tree_revision: tree_revision,
          queue_revision: queue_revision,
          trash_action_id: action_id,
          record_revision: record_revision,
          command_id: command_id,
          cur_user: actor
        } = args,
        _info
      ) do
    with {:ok, target_parent, target_index} <- restore_target_fields(args) do
      CMS.restore_docs_workspace_node(
        community,
        tree_revision,
        queue_revision,
        action_id,
        record_revision,
        target_parent,
        target_index,
        actor,
        command_id
      )
      |> workspace_result()
    end
  end

  @doc false
  def restore_target_fields(args) when is_map(args) do
    parent_provided? = Map.has_key?(args, :target_parent_node_id)
    index_provided? = Map.has_key?(args, :target_index)

    cond do
      not parent_provided? and index_provided? ->
        {:error, :invalid_tree_input}

      not parent_provided? ->
        {:ok, :restore_original, nil}

      true ->
        {:ok, Map.fetch!(args, :target_parent_node_id), Map.get(args, :target_index)}
    end
  end

  @doc "Deletes a workspace node at the supplied tree and queue revisions, forwarding discard confirmation when present."
  def delete_docs_workspace_node(
        _root,
        %{
          community: community,
          tree_revision: tree_revision,
          queue_revision: queue_revision,
          node_id: node_id,
          command_id: command_id,
          cur_user: actor
        } = args,
        _info
      ) do
    confirmation =
      case Map.get(args, :confirmation) do
        nil -> nil
        value -> %{"format_version" => value.format_version, "hash" => value.hash}
      end

    CMS.delete_docs_workspace_node(
      community,
      tree_revision,
      queue_revision,
      node_id,
      confirmation,
      actor,
      command_id
    )
    |> workspace_result()
  end

  defp workspace_result({:error, {:queue_version_conflict, _, _}}) do
    {:error, CMS.docs_state_conflict()}
  end

  defp workspace_result({:error, {:discard_confirmation_required, _}}) do
    {:error, CMS.docs_discard_confirmation_required()}
  end

  defp workspace_result({:error, :stale_discard_confirmation}) do
    {:error, CMS.docs_discard_confirmation_stale()}
  end

  defp workspace_result({:error, :restore_node_conflict}) do
    {:error, CMS.docs_restore_node_conflict()}
  end

  defp workspace_result({:error, :docs_delete_diverged_tree}) do
    {:error, CMS.docs_delete_diverged_tree()}
  end

  defp workspace_result({:error, :docs_trash_in_use}) do
    {:error, CMS.docs_trash_in_use()}
  end

  defp workspace_result({:error, reason})
       when reason in [:docs_mirror_already_exists, :docs_binding_in_use, :binding_scope_mismatch] do
    {:error, CMS.docs_state_conflict()}
  end

  defp workspace_result({:error, reason})
       when reason in [
              :invalid_docs_mirror,
              :invalid_docs_unbind,
              :invalid_doc_identity,
              :invalid_tree_input,
              :invalid_docs_collection
            ] do
    {:error, CMS.invalid_body_error()}
  end

  defp workspace_result(result), do: result

  @doc "Removes selected articles from the specified queue revision with optional discard confirmation."
  def dequeue_docs(
        _root,
        %{
          community: community,
          queue_revision: revision,
          article_ids: ids,
          command_id: command_id,
          cur_user: actor
        } = args,
        _info
      ) do
    confirmation =
      case Map.get(args, :confirmation) do
        nil -> nil
        value -> %{"format_version" => value.format_version, "hash" => value.hash}
      end

    CMS.dequeue_docs(
      community,
      revision,
      ids,
      confirmation,
      actor,
      command_id
    )
  end

  @doc "Moves a workspace node to the requested parent and position at the supplied tree revision."
  def move_docs_workspace_node(
        _root,
        %{
          community: community,
          tree_revision: revision,
          node_id: node_id,
          position: position,
          command_id: command_id,
          cur_user: actor
        } = args,
        _info
      ) do
    CMS.move_docs_workspace_node(
      community,
      revision,
      node_id,
      Map.get(args, :parent_node_id),
      position,
      actor,
      command_id
    )
  end

  @doc "Applies a patch to one workspace node at the supplied tree revision."
  def update_docs_workspace_node(
        _root,
        %{
          community: community,
          tree_revision: revision,
          node_id: node_id,
          patch: patch,
          command_id: command_id,
          cur_user: actor
        },
        _info
      ) do
    CMS.update_docs_workspace_node(
      community,
      revision,
      node_id,
      patch,
      actor,
      command_id
    )
  end

  @doc "Duplicates a workspace node at the supplied tree revision for the actor."
  def duplicate_docs_workspace_node(
        _root,
        %{
          community: community,
          tree_revision: revision,
          node_id: node_id,
          cur_user: actor,
          command_id: command_id
        },
        _info
      ) do
    CMS.duplicate_docs_workspace_node(community, revision, node_id, actor, command_id)
  end

  @doc "Creates a workspace node with the requested parent at the supplied tree revision."
  def create_docs_workspace_node(
        _root,
        %{
          community: community,
          tree_revision: revision,
          input: input,
          command_id: command_id,
          cur_user: actor
        } = args,
        _info
      ) do
    attrs = Map.put(input, :parent_node_id, Map.get(args, :parent_node_id))

    CMS.create_docs_workspace_node(
      community,
      revision,
      attrs,
      actor,
      command_id
    )
  end

  @doc "Adds the supplied entries to the document publication queue at the expected revision."
  def enqueue_docs(
        _root,
        %{
          community: community,
          queue_revision: revision,
          entries: entries,
          command_id: command_id,
          cur_user: actor
        },
        _info
      ) do
    CMS.enqueue_docs(community, revision, entries, actor, command_id)
  end

  @navigation_conflicts [
    :docs_navigation_already_queued,
    :docs_navigation_parent_missing,
    :docs_navigation_order_conflict,
    :docs_navigation_target_missing
  ]

  @doc "只将明确选中的导航节点加入当前集合的发布队列。"
  def enqueue_docs_navigation(_root, args, _info) do
    CMS.enqueue_docs_navigation(
      args.community,
      args.tree_revision,
      args.queue_revision,
      args.node_ids,
      args.cur_user,
      args.command_id
    )
    |> navigation_result()
  end

  defp navigation_result({:error, reason}) when reason in @navigation_conflicts do
    {:error, [message: message, extensions: extensions]} =
      GroupherServerWeb.ErrorResponse.format_error(CMS.docs_state_conflict())

    {:error,
     %{message: message, extensions: Map.put(extensions, :reasonCode, Atom.to_string(reason))}}
  end

  defp navigation_result(result), do: workspace_result(result)

  @doc "返回当前用户可见的镜像范围。"
  def docs_impact(_root, %{community: community} = args, %{context: %{cur_user: actor}}) do
    case args[:article_ids] do
      nil -> CMS.docs_impact(community, actor)
      ids -> CMS.docs_article_impact(community, ids, actor)
    end
    |> workspace_result()
  end

  @doc "明确解除已撤下的社区绑定。实例 ID 必须与原回收成员一致。"
  def unbind_docs_page(_root, args, _info) do
    case Integer.parse(args.binding_instance_id) do
      {id, ""} when id > 0 ->
        attrs =
          args
          |> Map.take([:article_id, :source_community, :source_collection_id])
          |> Map.put(:binding_instance_id, id)

        CMS.unbind_docs_page(args.community, attrs, args.cur_user, args.command_id)
        |> workspace_result()

      _ ->
        {:error, CMS.invalid_body_error()}
    end
  end

  @doc "将已发布的文档加入目标集合。"
  def mirror_docs_page(_root, args, _info) do
    attrs =
      Map.take(args, [:article_id, :source_community, :source_collection_id, :parent_node_id])

    CMS.mirror_docs_page(
      args.community,
      args.tree_revision,
      attrs,
      args.cur_user,
      args.command_id
    )
    |> workspace_result()
  end

  @doc "Releases the specified queue revision, distinguishing missing approval from a stale queue."
  def release_docs_queue(
        _root,
        %{
          community: community,
          queue_revision: revision,
          command_id: command_id,
          cur_user: actor
        } = args,
        _info
      ) do
    case CMS.release_docs_queue(community, revision, actor, command_id, args[:impact_token]) do
      {:error, :docs_impact_confirmation_required} ->
        {:error, CMS.docs_impact_confirmation_required()}

      {:error, :public_conflict} ->
        {:error, CMS.docs_state_conflict()}

      {:error, :docs_approval_required} ->
        {:error, CMS.docs_approval_required()}

      {:error, {:queue_version_conflict, _, _}} ->
        {:error, CMS.docs_state_conflict()}

      result ->
        result
    end
  end

  @doc "Adds the specified document group as a card on the community's document cover."
  def add_doc_cover_card(
        _root,
        %{community: community, group_node_id: group_node_id, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.add_doc_cover_card(community, group_node_id, user, command_id)
  end

  @doc "Removes the specified group's card from the document cover."
  def remove_doc_cover_card(
        _root,
        %{community: community, group_node_id: group_node_id, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.remove_doc_cover_card(community, group_node_id, user, command_id)
  end

  @doc "Sets the order of document cover cards from the supplied ID list."
  def reorder_doc_cover_cards(
        _root,
        %{community: community, ids: ids, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.reorder_doc_cover_cards(community, ids, user, command_id)
  end

  @doc "Updates the appearance of one document cover card by ID."
  def update_doc_cover_card_appearance(
        _root,
        %{community: community, id: id, appearance: appearance, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.update_doc_cover_card_appearance(community, id, appearance, user, command_id)
  end

  @doc "Pins a document node to the community's document cover."
  def pin_doc_to_cover(
        _root,
        %{community: community, node_id: node_id, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.pin_doc_to_cover(community, node_id, user, command_id)
  end

  @doc "Removes a document node from the cover's pinned list."
  def unpin_doc_from_cover(
        _root,
        %{community: community, node_id: node_id, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.unpin_doc_from_cover(community, node_id, user, command_id)
  end

  @doc "Sets the order of pinned cover documents from the supplied node IDs."
  def reorder_doc_cover_pinned_docs(
        _root,
        %{community: community, node_ids: node_ids, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.reorder_pinned_cover_docs(community, node_ids, user, command_id)
  end

  @doc "Changes the cover appearance of one pinned document node."
  def update_pinned_doc_appearance(
        _root,
        %{community: community, node_id: node_id, appearance: appearance, command_id: command_id},
        %{context: %{cur_user: user}}
      ) do
    CMS.update_pinned_doc_appearance(community, node_id, appearance, user, command_id)
  end

  defp doc_cover_view(args) do
    Map.get(args, :view) || :public
  end

  @doc "Reads only configuration visible to a policy administrator."
  def docs_queue_policy(_, %{community: site}, %{context: %{cur_user: actor}}) do
    publication_read_result(CMS.docs_queue_policy(site, actor))
  end

  @doc "Restores one historical Snapshot under independent edit admission."
  def restore_docs_snapshot(
        _,
        %{
          community: site,
          article_id: article,
          snapshot_id: snapshot,
          cur_user: actor,
          command_id: command
        } = args,
        _
      ) do
    publication_result(
      CMS.restore_doc_snapshot(
        site,
        article,
        snapshot,
        args[:working_copy_id],
        args[:revision],
        actor,
        command
      )
    )
  end

  @doc "Adapts authorized publication read requests without exposing internal errors."
  def docs_queue_preview(_, %{community: site} = args, %{context: %{cur_user: actor}}) do
    publication_read_result(CMS.preview_docs_queue(site, actor, Map.to_list(args)))
  end

  @doc "Reads an explicit approval comparison baseline."
  def docs_approval_diff(_, %{community: site} = args, %{context: %{cur_user: actor}}) do
    publication_read_result(CMS.docs_approval_diff(site, actor, Map.to_list(args)))
  end

  @doc "Reads authorized Release summaries."
  def docs_release_history(_, %{community: site} = args, %{context: %{cur_user: actor}}) do
    publication_read_result(CMS.list_docs_release_history(site, actor, Map.to_list(args)))
  end

  @doc "Reads one authorized historical site projection."
  def docs_release_detail(_, %{community: site, release_id: id} = args, %{
        context: %{cur_user: actor}
      }) do
    publication_read_result(CMS.docs_release_detail(site, actor, id, args[:article_id]))
  end

  @doc "Reads authorized Snapshot summaries and content."
  def docs_snapshot_history(_, %{community: site, article_id: id} = args, %{
        context: %{cur_user: actor}
      }) do
    publication_read_result(CMS.list_doc_snapshot_history(site, actor, id, Map.to_list(args)))
  end

  @doc "Reads status notices for the authenticated actor."
  def docs_publication_notices(_, %{community: site}, %{context: %{cur_user: actor}}) do
    publication_read_result(CMS.list_doc_publication_notices(site, actor))
  end

  @doc "Updates only approval configuration under its current policy revision."
  def configure_docs_queue(
        _,
        %{
          community: site,
          approval_policy_revision: revision,
          approval_required: required,
          allow_self_approval: self_approval,
          cur_user: actor,
          command_id: command
        },
        _
      ) do
    publication_result(
      CMS.configure_docs_queue(site, revision, required, self_approval, actor, command)
    )
  end

  defp publication_read_result({:error, :docs_preview_changed}) do
    {:error, CMS.docs_state_conflict()}
  end

  defp publication_read_result({:error, {:queue_version_conflict, _, _}}) do
    {:error, CMS.docs_state_conflict()}
  end

  defp publication_read_result({:error, reason}) when is_atom(reason) do
    {:error, CMS.docs_publication_read_unavailable()}
  end

  defp publication_read_result(result), do: result

  defp publication_result({:error, :docs_preview_changed}) do
    {:error, CMS.docs_state_conflict()}
  end

  defp publication_result({:error, {:queue_version_conflict, _, _}}) do
    {:error, CMS.docs_state_conflict()}
  end

  defp publication_result({:error, reason}) when is_atom(reason) do
    {:error, CMS.command_result_unavailable()}
  end

  defp publication_result(result), do: result
end
