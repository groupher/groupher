defmodule GroupherServer.CMS.Mentions.Workflow do
  @moduledoc """
  已选正文的关系变更和首次公开关联由原命令事务持有。
  事实由来源提供，提及只认领连续实例及其原范围。

      原命令事务 -> Workflow -> Query / Persist
  """

  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.BindingInstances
  alias CMS.Model.ArticleBinding
  alias CMS.Mentions.{Effects, Persist, Projection, Query}

  def capture_article_in_transaction(public, snapshot, binding, operation_ref) do
    capture_article_in_transaction(public, snapshot, binding, operation_ref, :direct)
  end

  def capture_article_in_transaction(public, snapshot, binding, operation_ref, mode) do
    with {:ok, scope} <- Query.active_scope(binding),
         {:ok, selection} <- Projection.article(public, snapshot, scope, operation_ref) do
      capture_in_transaction(selection, mode)
    end
  end

  def capture_articles_in_transaction([], _, _) do
    if Repo.in_transaction?() do
      {:ok, :captured}
    else
      {:error, :mention_capture_requires_transaction}
    end
  end

  def capture_articles_in_transaction(entries, operation_ref, actor_id) do
    with true <- Repo.in_transaction?(),
         true <-
           Enum.all?(entries, fn
             {_, _, %ArticleBinding{thread: :doc}, type} -> type in [:publication, :edit]
             _ -> false
           end),
         bindings = Enum.map(entries, &elem(&1, 2)),
         true <- length(Enum.uniq_by(bindings, & &1.article_id)) == length(bindings),
         {:ok, instances} <- BindingInstances.resolve_active_scopes_in_transaction(bindings),
         {:ok, selections} <- project_docs(entries, instances, operation_ref),
         {:ok, sources, prior} <- Query.lock_docs(selections),
         {:ok, changes} <- prepare_docs(selections, sources, prior, actor_id),
         {:ok, results} <- Persist.batch_sync(changes) do
      Enum.reduce_while(results, {:ok, :captured}, fn {selection, source, current, result, mode},
                                                      acc ->
        case effects(selection, source, current, result, mode) do
          {:ok, _} -> {:cont, acc}
          error -> {:halt, error}
        end
      end)
    else
      false -> {:error, :invalid_mention_selection}
      {:error, reason} -> {:error, reason}
    end
  end

  defp project_docs(entries, instances, operation_ref) do
    by_binding = Map.new(instances, &{&1.physical_binding_id, &1.id})

    Enum.reduce_while(entries, {:ok, []}, fn {public, snapshot, binding, type}, {:ok, acc} ->
      scope = %{binding: binding, instance_id: by_binding[binding.id]}

      case Projection.article(public, snapshot, scope, operation_ref) do
        {:ok, selection} -> {:cont, {:ok, [{selection, type} | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp prepare_docs(selections, sources, prior, actor) do
    Enum.reduce_while(selections, {:ok, []}, fn {selection, type}, {:ok, acc} ->
      {_, id, scope, _} = selection.selection_key
      source = sources[id]

      current =
        Enum.filter(Map.get(prior, id, []), fn row ->
          is_nil(row.source_binding_ref) or row.source_binding_ref == scope.instance_id
        end)

      mode = {type, actor}

      with {:ok, _} <- verify_selection(selection, source),
           {:ok, targets} <- Query.targets(selection, source, mode) do
        {:cont, {:ok, [{selection, source, current, targets, mode} | acc]}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  def prepare_comment_in_transaction(comment, binding, operation_ref, fields) do
    with {:ok, scope} <- Query.active_scope(binding) do
      Projection.comment(comment, scope, operation_ref, fields)
    end
  end

  def capture_comment_in_transaction(comment, binding, operation_ref, mode \\ :direct) do
    with {:ok, scope} <- Query.active_scope(binding),
         {:ok, selection} <- Projection.comment(comment, scope, operation_ref) do
      capture_in_transaction(selection, mode)
    end
  end

  def capture_in_transaction(selection, mode \\ :direct)

  def capture_in_transaction(%{selection_key: key} = selection, mode) do
    with true <- Repo.in_transaction?(),
         {:ok, source} <- Query.lock_selection(key),
         {:ok, _} <- verify_selection(selection, source),
         {:ok, current} <- Query.current(key),
         {:ok, targets} <- Query.targets(selection, source, mode),
         {:ok, result} <- Persist.sync(selection, current, targets),
         {:ok, response} <- effects(selection, source, current, result, mode) do
      {:ok, response}
    else
      false -> {:error, :mention_capture_requires_transaction}
      {:error, _} = error -> error
    end
  end

  def capture_in_transaction(_, _), do: {:error, :invalid_mention_selection}

  defp effects(selection, source, current, result, mode) do
    with {:ok, _} <-
           CMS.Mentions.SubscriptionSource.capture(
             selection,
             source,
             current,
             result.current,
             mode
           ),
         {:ok, _} <- CMS.Mentions.SubscriptionSource.removed(selection, result.removed),
         {:ok, _} <- CMS.Articles.PostDirectEvents.revoked(selection, result.removed),
         {:ok, _} <- CMS.Articles.FirstMention.revoked(selection, result.removed),
         {:ok, notice} <- notification(selection, source, current, result, mode) do
      {:ok, Map.put(result, :notice, notice)}
    else
      {:error, _} = error -> error
    end
  end

  defp notification(selection, source, prior, result, {:publication, actor}) do
    CMS.Articles.EditMention.capture(selection, source, prior, result, actor, :publication)
  end

  defp notification(selection, source, prior, result, {:edit, editor}) do
    CMS.Articles.EditMention.capture(selection, source, prior, result, editor)
  end

  defp notification(selection, source, prior, result, mode) do
    Effects.capture(selection, source, prior, result.current, mode)
  end

  def refresh_comment_scope_in_transaction(
        %{selection_key: {:comment, id, request, version}, current: rows},
        %{instance_id: original} = scope
      )
      when original != request.instance_id do
    key = {:comment, id, scope, version}

    with true <- Repo.in_transaction?(),
         {:ok, source} <- Query.lock_selection(key),
         true <- Enum.all?(rows, &current_revision?(&1, key, source)),
         {:ok, prior} <- Query.current(key) do
      Persist.refresh_existing(prior, rows)
    else
      false -> {:error, :stale_mention_selection}
      {:error, _} = error -> error
    end
  end

  def refresh_comment_scope_in_transaction(_, _), do: {:error, :invalid_mention_selection}

  def retire_binding_in_transaction(instance_id)
      when is_integer(instance_id) and instance_id > 0 do
    if Repo.in_transaction?() do
      Persist.retire_binding(instance_id)
    else
      {:error, :mention_capture_requires_transaction}
    end
  end

  def retire_binding_in_transaction(_), do: {:error, :unconfirmed_mention_scope}

  def remove_source_in_transaction({:article, id}) do
    if Repo.in_transaction?() do
      Persist.remove_source(id)
    else
      {:error, :mention_capture_requires_transaction}
    end
  end

  def remove_in_transaction(resource) do
    if Repo.in_transaction?() do
      Persist.remove(resource)
    else
      {:error, :mention_capture_requires_transaction}
    end
  end

  def attach_occurrence_in_transaction(key, fact) do
    with true <- Repo.in_transaction?(),
         {:ok, source} <- Query.lock_selection(key),
         {:ok, _} <- verify_fact(key, fact),
         {:ok, current} <- Query.current(key),
         {:ok, rows} <- direct_mentions(current, key, source),
         {:ok, existing} <- Query.receipts(Enum.map(rows, & &1.id)) do
      Persist.attach(rows, existing, fact)
    else
      false -> {:error, :mention_capture_requires_transaction}
      {:error, _} = error -> error
    end
  end

  defp verify_selection(
         %{
           selection_key:
             {:comment, id,
              %{binding_id: binding, instance_id: instance, community_id: community}, version},
           binding_id: binding,
           binding_ref: instance,
           community_id: community,
           source: %{type: :comment, comment_id: id, parent: %{article_id: parent}},
           revision: %{version: version, body_hash: hash}
         },
         %{community_id: community, parent_id: parent, body_hash: hash}
       ) do
    {:ok, :current}
  end

  defp verify_selection(
         %{
           selection_key:
             {type, id, %{binding_id: binding, instance_id: instance, community_id: community},
              snapshot},
           binding_id: binding,
           binding_ref: instance,
           community_id: community,
           source: %{type: type, article_id: id},
           revision: %{snapshot_id: snapshot}
         },
         %{community_id: community}
       ) do
    {:ok, :current}
  end

  defp verify_selection(_, _), do: {:error, :stale_mention_selection}

  defp verify_fact(
         {type, id, %{instance_id: binding}, revision},
         %{
           target_type: type,
           target_ref: id,
           scope_type: scope,
           scope_ref: range,
           occurrence_type: occurrence_type,
           occurrence_ref: ref,
           selection_ref: revision,
           occurred_at: %DateTime{}
         }
       ) do
    cond do
      scope == :binding and range == binding ->
        verify_occurrence(type, id, occurrence_type, ref)

      type == :doc and scope == :shared and range == 0 ->
        verify_occurrence(type, id, occurrence_type, ref)

      true ->
        {:error, :unconfirmed_mention_scope}
    end
  end

  defp verify_fact(_, _), do: {:error, :unconfirmed_mention_fact}

  defp verify_occurrence(:comment, id, :comment, ref) when is_integer(id) do
    if ref == Integer.to_string(id) do
      {:ok, :confirmed}
    else
      {:error, :unconfirmed_mention_fact}
    end
  end

  defp verify_occurrence(type, _, occurrence_type, ref)
       when (occurrence_type == :edit or (occurrence_type == :publication and type != :comment)) and
              is_binary(ref) and
              byte_size(ref) == 36 do
    case Ecto.UUID.cast(ref) do
      {:ok, ^ref} -> {:ok, :confirmed}
      _ -> {:error, :unconfirmed_mention_fact}
    end
  end

  defp verify_occurrence(_, _, _, _), do: {:error, :unconfirmed_mention_fact}

  defp direct_mentions(_rows, {:ticket, _, _, _}, _source), do: {:ok, []}

  defp direct_mentions(rows, key, source) do
    if Enum.all?(rows, &current_revision?(&1, key, source)) do
      eligible =
        Enum.filter(rows, fn row ->
          row.reference_type == :inline_mention and not is_nil(row.target_user_id) and
            row.target_user_id != source.author_id
        end)

      {:ok, eligible}
    else
      {:error, :stale_mention_selection}
    end
  end

  defp current_revision?(row, {:comment, _, _, version}, source) do
    row.comment_version == version and row.comment_body_hash == source.body_hash
  end

  defp current_revision?(row, {_, _, _, snapshot}, _source), do: row.snapshot_id == snapshot
end
