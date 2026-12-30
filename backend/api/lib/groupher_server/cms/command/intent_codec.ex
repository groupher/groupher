defmodule GroupherServer.CMS.Command.IntentCodec do
  @moduledoc """
  Encodes domain command params into the only persisted command identity.

  Every supported operation has an explicit storage policy. Values that may
  contain authored content are persisted only as bounded SHA-256 descriptors;
  only deliberately selected scalar identifiers and enum-like values remain
  readable for conflict diagnostics.

      domain command params
        -> operation policy
        -> canonical safe identity
        -> Command Receipt Store
  """

  alias GroupherServer.CMS

  alias CMS.Command

  @type policy :: :digest | :digest_each | :empty | {:fields, %{String.t() => policy() | :raw}}

  @policies %{
    docs_create_collection: {:fields, %{"attrs" => :digest_each}},
    docs_set_default_collection: {:fields, %{"collection_id" => :raw}},
    mcp_product_link:
      {:fields,
       %{
         "community_id" => :raw,
         "product_type" => :raw,
         "target_ref" => :raw,
         "preview" => :digest
       }},
    community_admin_remove: {:fields, %{"member_id" => :raw, "revision" => :raw}},
    community_admin_permissions_update:
      {:fields, %{"member_id" => :raw, "revision" => :raw, "permissions" => :digest_each}},
    community_admin_request_cancel: {:fields, %{"request_id" => :raw, "revision" => :raw}},
    community_admin_request_create:
      {:fields,
       %{
         "subject_user_id" => :raw,
         "request_type" => :raw,
         "permissions" => :digest_each
       }},
    community_admin_request_decide:
      {:fields,
       %{
         "request_id" => :raw,
         "revision" => :raw,
         "decision" => :raw,
         "approved" => :digest
       }},
    docs_restore_snapshot:
      {:fields,
       %{
         "collection_id" => :raw,
         "article_id" => :raw,
         "snapshot_id" => :raw,
         "working_copy_id" => :raw,
         "revision" => :raw
       }},
    docs_configure_queue:
      {:fields,
       %{"collection_id" => :raw, "revision" => :raw, "required" => :raw, "self_approval" => :raw}},
    article_create: {:fields, %{"thread" => :raw, "attrs" => :digest_each}},
    article_create_article:
      {:fields, %{"thread" => :raw, "attrs" => :digest_each, "history_context" => :digest_each}},
    article_create_and_publish_article:
      {:fields, %{"thread" => :raw, "attrs" => :digest_each, "history_context" => :digest_each}},
    article_save_working_copy:
      {:fields,
       %{
         "working_copy_id" => :raw,
         "attrs" => :digest_each,
         "revision" => :raw,
         "community_id" => :raw,
         "history_context" => :digest_each
       }},
    article_publish_article:
      {:fields,
       %{
         "source" => :digest_each,
         "expected_public_snapshot_id" => :raw,
         "history_context" => :digest_each
       }},
    article_fork_snapshot:
      {:fields,
       %{
         "snapshot_id" => :raw,
         "scope_type" => :raw,
         "scope_id" => :raw,
         "history_context" => :digest_each
       }},
    article_delete_working_copy: {:fields, %{"working_copy_id" => :raw}},
    article_co_author_request_create:
      {:fields,
       %{
         "subject_user_id" => :raw,
         "request_type" => :raw,
         "permissions" => :digest_each
       }},
    article_co_author_request_decide:
      {:fields,
       %{
         "request_id" => :raw,
         "revision" => :raw,
         "decision" => :raw,
         "approved" => :digest
       }},
    article_co_author_request_cancel: {:fields, %{"request_id" => :raw, "revision" => :raw}},
    article_co_author_permissions_update:
      {:fields,
       %{
         "member_id" => :raw,
         "revision" => :raw,
         "permissions" => :digest_each
       }},
    article_co_author_member_remove: {:fields, %{"member_id" => :raw, "revision" => :raw}},
    article_co_author_member_leave: {:fields, %{"revision" => :raw}},
    article_update: :digest_each,
    article_mirror:
      {:fields,
       %{
         "source_community_id" => :raw,
         "destination_community_id" => :raw,
         "tag_ids" => :digest
       }},
    article_move:
      {:fields,
       %{
         "source_community_id" => :raw,
         "destination_community_id" => :raw,
         "tag_ids" => :digest
       }},
    article_unmirror: {:fields, %{"community_id" => :raw}},
    article_pin: {:fields, %{"community_id" => :raw}},
    article_unpin: {:fields, %{"community_id" => :raw}},
    article_replace_asset: :digest_each,
    article_trash: :digest_each,
    article_restore: {:fields, %{"item_id" => :raw, "opts" => :digest_each}},
    article_permanently_delete: {:fields, %{"item_id" => :raw, "opts" => :digest_each}},
    ticket_add_case_member: :digest_each,
    ticket_add_case_worker: :digest_each,
    ticket_add_update: :digest_each,
    ticket_create_case: :digest_each,
    ticket_create_from_post: :digest_each,
    ticket_create_worker: :digest_each,
    ticket_ensure_draft: :digest_each,
    ticket_link_source: :digest_each,
    ticket_move: :digest_each,
    ticket_move_to_draft: :digest_each,
    ticket_publish: :digest_each,
    ticket_remove_case_member: :digest_each,
    ticket_save_draft: :digest_each,
    ticket_set_assignees: :digest_each,
    ticket_set_dependency: :digest_each,
    ticket_set_facets: :digest_each,
    ticket_set_tags: :digest_each,
    ticket_transition: :digest_each,
    ticket_unlink_source: :digest_each,
    ticket_update: :digest_each,
    asset_delete: {:fields, %{"community_id" => :raw}},
    asset_register: {:fields, %{"attrs" => :digest_each}},
    asset_archive: {:fields, %{"community_id" => :raw}},
    asset_restore: {:fields, %{"community_id" => :raw}},
    tag_create: {:fields, %{"thread" => :raw, "attrs" => :digest_each}},
    tag_update: :digest_each,
    tag_delete: :empty,
    tag_group_create: {:fields, %{"thread" => :raw, "attrs" => :digest_each}},
    tag_group_update:
      {:fields, %{"community_id" => :raw, "thread" => :raw, "attrs" => :digest_each}},
    tag_group_delete: {:fields, %{"community_id" => :raw, "thread" => :raw}},
    category_create: {:fields, %{"attrs" => :digest_each}},
    category_update: {:fields, %{"community_id" => :raw, "attrs" => :digest_each}},
    category_delete: {:fields, %{"community_id" => :raw}},
    category_set: {:fields, %{"category_id" => :raw}},
    category_unset: {:fields, %{"category_id" => :raw}},
    community_article_hide: {:fields, %{"community_id" => :raw}},
    community_article_restore:
      {:fields, %{"community_id" => :raw, "trash_id" => :raw, "revision" => :raw}},
    messaging_direct_preferences_update: {:fields, %{"enabled" => :raw, "generation" => :raw}},
    subs_topic_update:
      {:fields,
       %{
         "action" => :raw,
         "subscription_id" => :raw,
         "condition_id" => :raw,
         "revision" => :raw,
         "query" => :digest
       }},
    subs_post_update:
      {:fields,
       %{
         "action" => :raw,
         "subscription_id" => :raw,
         "revision" => :raw,
         "scope_ref" => :raw,
         "option" => :raw
       }},
    subs_community_update:
      {:fields, %{"action" => :raw, "subscription_id" => :raw, "revision" => :raw}},
    community_private_membership:
      {:fields, %{"action" => :raw, "user_id" => :raw, "member_id" => :raw, "boundary" => :raw}},
    community_subscribe: {:fields, %{"community_id" => :raw}},
    community_unsubscribe: {:fields, %{"community_id" => :raw}},
    community_application_submit: :digest,
    community_application_cancel: {:fields, %{"expected_version" => :raw}},
    community_application_review: {:fields, %{"expected_version" => :raw}},
    community_application_approve:
      {:fields, %{"expected_version" => :raw, "metadata" => :digest}},
    community_application_reject: {:fields, %{"expected_version" => :raw, "reason" => :digest}},
    community_application_retry_creation: {:fields, %{"expected_version" => :raw}},
    community_application_retry_setup: {:fields, %{"expected_version" => :raw}},
    press_config_update: :digest,
    wallpaper_publish: :digest,
    wallpaper_restore_snapshot: :digest,
    collect_add: {:fields, %{"folder_id" => :raw}},
    collect_remove: {:fields, %{"folder_id" => :raw}},
    reaction_collect_add: {:fields, %{"operation" => :raw}},
    reaction_collect_remove: {:fields, %{"operation" => :raw}},
    comment_create: :digest,
    comment_reply: :digest,
    comment_update: :digest,
    comment_delete: :empty,
    comment_restore: :empty,
    comment_accept_solution: :empty,
    comment_revoke_solution: :empty,
    comment_pin: :empty,
    comment_unpin: :empty,
    cms_review_decision:
      {:fields,
       %{
         "scope_key" => :raw,
         "action" => :raw
       }},
    cms_review_recheck: {:fields, %{"scope_key" => :raw}},
    review_bot_update_config:
      {:fields,
       %{
         "scope" => :raw,
         "subject_type" => :raw,
         "expected_version" => :raw,
         "attrs" => :digest_each
       }},
    alert_wall_resolve_item: {:fields, %{"resolution" => :digest, "expected_version" => :raw}},
    alert_wall_submit_report:
      {:fields,
       %{
         "report_type" => :raw,
         "details" => :digest,
         "community_id" => :raw,
         "reported_in_community_id" => :raw,
         "observed_version" => :raw
       }},
    alert_wall_withdraw_report: :empty,
    community_create: :digest_each,
    community_update: :digest_each,
    community_request_destroy: :digest_each,
    doc_cover_add_card: {:fields, %{"collection_id" => :raw, "group_node_id" => :raw}},
    doc_cover_remove_card: {:fields, %{"collection_id" => :raw, "group_node_id" => :raw}},
    doc_cover_reorder_cards: {:fields, %{"collection_id" => :raw, "ids" => :digest}},
    doc_cover_reorder_pinned_docs: {:fields, %{"collection_id" => :raw, "ids" => :digest}},
    doc_cover_pin_doc: {:fields, %{"collection_id" => :raw, "node_id" => :raw}},
    doc_cover_unpin_doc: {:fields, %{"collection_id" => :raw, "node_id" => :raw}},
    emotion_add: {:fields, %{"operation" => :raw, "emotion" => :raw}},
    emotion_remove: {:fields, %{"operation" => :raw, "emotion" => :raw}},
    upvote_add: {:fields, %{"operation" => :raw}},
    upvote_remove: {:fields, %{"operation" => :raw}},
    doc_publish_changes: :digest_each,
    doc_release_queue:
      {:fields, %{"collection_id" => :raw, "revision" => :raw, "impact_token" => :digest}},
    doc_unbind_page: {:fields, %{"collection_id" => :raw, "attrs" => :digest_each}},
    doc_mirror_page:
      {:fields, %{"collection_id" => :raw, "revision" => :raw, "attrs" => :digest_each}},
    docs_approve_queue: {:fields, %{"collection_id" => :raw, "revision" => :raw}},
    doc_enqueue_navigation:
      {:fields,
       %{
         "collection_id" => :raw,
         "tree_revision" => :raw,
         "queue_revision" => :raw,
         "node_ids" => :digest
       }},
    doc_enqueue_queue:
      {:fields, %{"collection_id" => :raw, "revision" => :raw, "entries" => :digest}},
    docs_merge_queue:
      {:fields,
       %{
         "collection_id" => :raw,
         "queue_revision" => :raw,
         "article_id" => :raw,
         "default_revision" => :raw,
         "work_revision" => :raw,
         "choices" => :digest
       }},
    docs_save_queue:
      {:fields,
       %{
         "collection_id" => :raw,
         "queue_revision" => :raw,
         "article_id" => :raw,
         "work_revision" => :raw,
         "attrs" => :digest_each
       }},
    docs_begin_edit:
      {:fields, %{"collection_id" => :raw, "article_id" => :raw, "public_snapshot_id" => :raw}},
    docs_resolve_post_publish:
      {:fields,
       %{
         "collection_id" => :raw,
         "article_id" => :raw,
         "working_copy_id" => :raw,
         "default_revision" => :raw,
         "public_snapshot_id" => :raw,
         "choices" => :digest
       }},
    docs_duplicate_workspace_node:
      {:fields, %{"collection_id" => :raw, "revision" => :raw, "node_id" => :raw}},
    docs_create_workspace_node:
      {:fields, %{"collection_id" => :raw, "revision" => :raw, "attrs" => :digest_each}},
    docs_update_workspace_node:
      {:fields,
       %{"collection_id" => :raw, "revision" => :raw, "node_id" => :raw, "patch" => :digest_each}},
    docs_move_workspace_node:
      {:fields,
       %{
         "collection_id" => :raw,
         "revision" => :raw,
         "node_id" => :raw,
         "parent" => :raw,
         "position" => :raw
       }},
    docs_dequeue:
      {:fields,
       %{"collection_id" => :raw, "revision" => :raw, "ids" => :digest, "confirmation" => :digest}},
    docs_delete_workspace_node:
      {:fields,
       %{
         "collection_id" => :raw,
         "tree_revision" => :raw,
         "queue_revision" => :raw,
         "node_id" => :raw,
         "confirmation" => :digest
       }},
    docs_restore_workspace_node:
      {:fields,
       %{
         "collection_id" => :raw,
         "tree_revision" => :raw,
         "queue_revision" => :raw,
         "action_id" => :raw,
         "record_revision" => :raw,
         "target_parent" => :raw,
         "target_index" => :raw
       }},
    docs_purge_workspace_trash:
      {:fields, %{"collection_id" => :raw, "queue_revision" => :raw, "action_id" => :raw}},
    doc_move_to_draft: {:fields, %{"id" => :raw, "opts" => :digest_each}},
    doc_move_subtree_to_draft: {:fields, %{"id" => :raw, "opts" => :digest_each}},
    doc_update_draft: {:fields, %{"id" => :raw, "opts" => :digest_each}},
    doc_tree_create_tab: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_create_group: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_create_page: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_create_link: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_create_pin: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_update_node: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_delete_node: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_duplicate_node: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_move_node: {:fields, %{"target_id" => :raw, "args" => :digest_each}},
    doc_tree_restore_trash_item: {:fields, %{"id" => :raw, "args" => :digest_each}},
    doc_tree_permanently_delete_trash_item:
      {:fields, %{"action_ref" => :raw, "opts" => :digest_each}},
    dashboard_update_section: {:fields, %{"section" => :raw, "value" => :digest}},
    dashboard_save_custom_theme_preset:
      {:fields,
       %{
         "theme_preset" => :raw,
         "theme_preset_base" => :raw,
         "theme_overwrite" => :digest
       }},
    dashboard_select_theme_preset: {:fields, %{"theme_preset" => :raw}},
    tags_reindex_across_groups: {:fields, %{"thread" => :raw, "tags" => :digest}}
  }

  @doc "Encodes params using the closed policy for one operation tag."
  @spec encode_tag(String.t(), term()) :: {:ok, map()} | {:error, :invalid_intent_params}
  def encode_tag(tag, params) when is_binary(tag) do
    case Command.operation_from_tag(tag) do
      {:ok, operation} -> encode(operation, params)
      _ -> {:error, :invalid_intent_params}
    end
  end

  @doc "Encodes params using the closed policy for one operation."
  @spec encode(atom(), term()) :: {:ok, map()} | {:error, :invalid_intent_params}
  def encode(operation, params) when is_atom(operation) do
    case Map.fetch(@policies, operation) do
      {:ok, policy} -> apply_policy(policy, params)
      :error -> {:error, :invalid_intent_params}
    end
  end

  @doc "Returns the stable sha256 digest used by command confirmations."
  @spec digest_value(term()) :: {:ok, String.t()} | {:error, :invalid_intent_params}
  def digest_value(value) do
    with {:ok, canonical} <- canonical(value),
         {:ok, %{"sha256" => digest}} <- digest(canonical) do
      {:ok, digest}
    else
      _ -> {:error, :invalid_intent_params}
    end
  end

  defp apply_policy(:empty, params) when params in [nil, %{}, []], do: {:ok, %{}}
  defp apply_policy(:empty, _params), do: {:error, :invalid_intent_params}

  defp apply_policy(:digest, value) do
    with {:ok, canonical} <- canonical(value),
         {:ok, descriptor} <- digest(canonical) do
      {:ok, %{"$value" => descriptor}}
    end
  end

  defp apply_policy(:digest_each, value) do
    with {:ok, map} <- canonical_map_input(value) do
      reduce_fields(map, Map.new(map, fn {key, _value} -> {key, :digest} end))
    end
  end

  defp apply_policy({:fields, fields}, value) do
    with {:ok, map} <- canonical_map_input(value),
         true <- MapSet.equal?(MapSet.new(Map.keys(map)), MapSet.new(Map.keys(fields))) do
      reduce_fields(map, fields)
    else
      _ -> {:error, :invalid_intent_params}
    end
  end

  defp reduce_fields(map, fields) do
    Enum.reduce_while(fields, {:ok, %{}}, fn {key, policy}, {:ok, acc} ->
      case encode_field(policy, Map.fetch!(map, key)) do
        {:ok, encoded} -> {:cont, {:ok, Map.put(acc, key, encoded)}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp encode_field(:raw, value), do: canonical(value)
  defp encode_field(:digest, value), do: canonical(value) |> then(&digest_result/1)
  defp encode_field(:digest_each, value), do: apply_policy(:digest_each, value)
  defp encode_field({:fields, _fields} = policy, value), do: apply_policy(policy, value)

  defp digest_result({:ok, canonical}), do: digest(canonical)
  defp digest_result({:error, reason}), do: {:error, reason}

  defp digest(value) do
    with {:ok, encoded} <- Jason.encode(value),
         {:ok, stable_encoded} <- Jason.encode(stable_digest_term(value)) do
      {:ok,
       %{
         "__redacted__" => true,
         "sha256" => :crypto.hash(:sha256, stable_encoded) |> Base.encode16(case: :lower),
         "bytes" => byte_size(encoded)
       }}
    else
      {:error, _reason} ->
        {:error, :invalid_intent_params}
    end
  end

  defp stable_digest_term(value) when is_map(value) do
    [
      "$map",
      value
      |> Enum.sort_by(fn {key, _value} -> key end)
      |> Enum.map(fn {key, nested} -> [key, stable_digest_term(nested)] end)
    ]
  end

  defp stable_digest_term(value) when is_list(value) do
    ["$list", Enum.map(value, &stable_digest_term/1)]
  end

  defp stable_digest_term(value), do: ["$value", value]

  defp canonical_map_input(value) do
    with {:ok, canonical} <- canonical(value),
         true <- is_map(canonical) do
      {:ok, canonical}
    else
      _ -> {:error, :invalid_intent_params}
    end
  end

  defp canonical(value) when is_map(value) and not is_struct(value) do
    value
    |> Map.drop([:actor, :actor_id, :cur_user, :current_user])
    |> Enum.reduce_while({:ok, %{}}, fn {key, nested}, {:ok, acc} ->
      with {:ok, key} <- canonical_key(key),
           false <- Map.has_key?(acc, key),
           {:ok, nested} <- canonical(nested) do
        {:cont, {:ok, Map.put(acc, key, nested)}}
      else
        _ -> {:halt, {:error, :invalid_intent_params}}
      end
    end)
  end

  defp canonical(value) when is_list(value) do
    if Keyword.keyword?(value) do
      keys = Keyword.keys(value)

      if length(keys) == length(Enum.uniq(keys)) do
        value
        |> Keyword.drop([:actor, :actor_id, :cur_user, :current_user])
        |> Map.new()
        |> canonical()
      else
        {:error, :invalid_intent_params}
      end
    else
      Enum.reduce_while(value, {:ok, []}, fn nested, {:ok, acc} ->
        case canonical(nested) do
          {:ok, item} -> {:cont, {:ok, [item | acc]}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
      |> case do
        {:ok, items} -> {:ok, Enum.reverse(items)}
        error -> error
      end
    end
  end

  defp canonical(nil), do: {:ok, nil}
  defp canonical(%DateTime{} = value), do: {:ok, DateTime.to_iso8601(value)}
  defp canonical(%NaiveDateTime{} = value), do: {:ok, NaiveDateTime.to_iso8601(value)}
  defp canonical(%Date{} = value), do: {:ok, Date.to_iso8601(value)}

  defp canonical(value) when is_binary(value) or is_number(value) or is_boolean(value) do
    {:ok, value}
  end

  defp canonical(value) when is_atom(value), do: {:ok, Atom.to_string(value)}
  defp canonical(_value), do: {:error, :invalid_intent_params}

  defp canonical_key(key) when is_binary(key), do: {:ok, key}
  defp canonical_key(key) when is_atom(key), do: {:ok, Atom.to_string(key)}
  defp canonical_key(_key), do: {:error, :invalid_intent_params}
end
