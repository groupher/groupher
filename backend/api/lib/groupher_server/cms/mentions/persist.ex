defmodule GroupherServer.CMS.Mentions.Persist do
  @moduledoc """
  在已锁定来源的命令事务内保存当前关系差量和直接提及凭据。

      关系差量 -> Persist -> Relation / Receipt
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.Mentions.{Receipt, Relation}

  @identity ~w(source_binding_ref target_binding_ref reference_type target_article_id
               target_comment_id target_user_id normalized_url)a
  @changes ~w(snapshot_id comment_version comment_body_hash positions occurrences_count)a
  @facts ~w(source_type source_ref recipient_id scope_type scope_ref occurrence_type
            occurrence_ref selection_ref occurred_at)a

  def remove({:article, id}) when is_binary(id) and byte_size(id) == 36 do
    with {:ok, ^id} <- Ecto.UUID.cast(id) do
      query =
        from(row in Relation,
          where:
            row.source_article_id == ^id or row.target_article_id == ^id or
              row.source_parent_id == ^id or row.target_parent_id == ^id
        )

      remove_rows(query)
    else
      _ -> {:error, :invalid_mention_resource}
    end
  end

  def remove({:comment, id}) when is_integer(id) and id > 0 do
    remove_rows(
      from(row in Relation, where: row.source_comment_id == ^id or row.target_comment_id == ^id)
    )
  end

  def remove({:user, id}) when is_integer(id) and id > 0 do
    remove_rows(from(row in Relation, where: row.target_user_id == ^id))
  end

  def remove(_), do: {:error, :invalid_mention_resource}

  def remove_source(id) when is_binary(id) and byte_size(id) == 36 do
    remove_rows(from(row in Relation, where: row.source_article_id == ^id))
  end

  defp remove_rows(query) do
    ids = Repo.all(from(row in query, order_by: row.id, lock: "FOR UPDATE", select: row.id))
    revoke(ids, DateTime.utc_now(:second))
  end

  def retire_binding(instance_id) do
    now = DateTime.utc_now(:second)

    ids =
      from(row in Relation,
        where: row.source_binding_ref == ^instance_id or row.target_binding_ref == ^instance_id,
        select: row.id
      )
      |> Repo.all()

    {count, _} =
      from(receipt in Receipt,
        where: receipt.scope_type == :binding and receipt.scope_ref == ^instance_id,
        where: is_nil(receipt.withdrawn_at)
      )
      |> Repo.update_all(set: [withdrawn_at: now, updated_at: now])

    with {:ok, removed} <- revoke(ids, now) do
      {:ok, %{removed: removed, withdrawn: count}}
    end
  end

  def sync(selection, current, targets) do
    now = DateTime.utc_now(:second)
    {result, changed} = delta(selection, current, targets, now)

    with {:ok, _} <- revoke(result.removed, now),
         {:ok, _} <- store(changed) do
      {:ok, result}
    end
  end

  def batch_sync(changes) do
    now = DateTime.utc_now(:second)

    rows =
      Enum.map(changes, fn {selection, source, current, targets, mode} ->
        {result, changed} = delta(selection, current, targets, now)
        {{selection, source, current, result, mode}, changed}
      end)

    ids = Enum.flat_map(rows, fn {{_, _, _, result, _}, _} -> result.removed end)

    with {:ok, _} <- revoke(ids, now),
         {:ok, _} <- store(Enum.flat_map(rows, &elem(&1, 1))) do
      {:ok, Enum.map(rows, &elem(&1, 0))}
    end
  end

  defp delta(selection, current, targets, now) do
    prior = Map.new(current, &{identity(&1), &1})
    source = source_fields(selection)

    desired =
      targets
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.map(fn {target, positions} ->
        fields = Map.merge(source, target)

        fields =
          Map.merge(fields, %{
            positions: %{"items" => positions},
            occurrences_count: length(positions)
          })

        key = identity(fields)
        {key, reuse_instance(Map.get(prior, key), fields, selection.mentioned_at, now)}
      end)
      |> Map.new()

    removed = Map.drop(prior, Map.keys(desired)) |> Map.values()
    changed = for {key, row} <- desired, row != Map.get(prior, key), do: row
    ids = Enum.map(removed, & &1.id)

    {%{selection_key: selection.selection_key, current: Map.values(desired), removed: ids},
     changed}
  end

  # 只沿用旧范围已有的规范目标，保留旧实例与原绑定，不从另一镜像补建。
  def refresh_existing(prior, rows) do
    fields = @identity -- [:source_binding_ref]
    current = Map.new(rows, &{Map.take(&1, fields), &1})
    now = DateTime.utc_now(:second)

    {retained, removed} =
      Enum.reduce(prior, {[], []}, fn old, {keep, drop} ->
        case Map.get(current, Map.take(old, fields)) do
          nil ->
            {keep, [old.id | drop]}

          selected ->
            updated = struct!(old, Map.take(selected, @changes))
            {[%{updated | updated_at: now} | keep], drop}
        end
      end)

    with {:ok, _} <- revoke(removed, now),
         {:ok, _} <- store(retained) do
      {:ok, removed}
    end
  end

  defp identity(row), do: Enum.map(@identity, &Map.get(row, &1))

  defp source_fields(
         %{selection_key: {:comment, id, %{instance_id: binding}, version}} = selection
       ) do
    %{
      source_comment_id: id,
      source_parent_id: selection.source.parent.article_id,
      source_binding_ref: binding,
      comment_version: version,
      comment_body_hash: selection.revision.body_hash
    }
  end

  defp source_fields(%{selection_key: {_, id, _, snapshot}}) do
    %{source_article_id: id, snapshot_id: snapshot}
  end

  defp reuse_instance(nil, fields, first_seen, now) do
    struct!(
      Relation,
      Map.merge(fields, %{
        id: Ecto.UUID.generate(),
        first_seen_at: first_seen,
        inserted_at: now,
        updated_at: now
      })
    )
  end

  defp reuse_instance(old, fields, _first_seen, now) do
    updated = struct!(old, fields)
    if updated == old, do: old, else: %{updated | updated_at: now}
  end

  defp revoke([], _), do: {:ok, 0}

  defp revoke(ids, now) do
    from(receipt in Receipt, where: receipt.instance_id in ^ids and is_nil(receipt.revoked_at))
    |> Repo.update_all(set: [revoked_at: now, updated_at: now])

    {count, _} = Repo.delete_all(from(edge in Relation, where: edge.id in ^ids))
    {:ok, count}
  end

  defp store([]), do: {:ok, 0}

  defp store(rows) do
    values = Enum.map(rows, &Map.take(&1, Relation.__schema__(:fields)))

    {count, _} =
      Repo.insert_all(Relation, values,
        on_conflict: {:replace, [:updated_at | @changes]},
        conflict_target: [:id]
      )

    {:ok, count}
  end

  def attach(rows, existing, fact) do
    by_instance = Enum.group_by(existing, & &1.instance_id)

    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, pending} ->
      receipt = %{
        instance_id: row.id,
        source_type: fact.target_type,
        source_ref: to_string(fact.target_ref),
        recipient_id: row.target_user_id,
        scope_type: fact.scope_type,
        scope_ref: fact.scope_ref,
        occurrence_type: fact.occurrence_type,
        occurrence_ref: fact.occurrence_ref,
        selection_ref: to_string(fact.selection_ref),
        occurred_at: fact.occurred_at
      }

      case claim(Map.get(by_instance, row.id, []), receipt) do
        {:ok, :new} -> {:cont, {:ok, [receipt | pending]}}
        {:ok, :existing} -> {:cont, {:ok, pending}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, []} ->
        {:ok, []}

      {:ok, pending} ->
        now = DateTime.utc_now(:second)
        values = Enum.map(pending, &Map.merge(&1, %{inserted_at: now, updated_at: now}))
        {_, receipts} = Repo.insert_all(Receipt, values, returning: true)
        {:ok, receipts}

      {:error, _} = error ->
        error
    end
  end

  defp claim(existing, receipt) do
    same_scope =
      Enum.find(
        existing,
        &(&1.scope_type == receipt.scope_type and &1.scope_ref == receipt.scope_ref)
      )

    cond do
      Enum.any?(existing, &(&1.scope_type != receipt.scope_type)) ->
        {:error, :conflicting_mention_scope}

      Enum.any?(
        existing,
        &(&1.source_type != receipt.source_type or &1.source_ref != receipt.source_ref or
              &1.recipient_id != receipt.recipient_id)
      ) ->
        {:error, :conflicting_mention_identity}

      is_nil(same_scope) and
          Enum.any?(
            existing,
            &(&1.occurrence_type == receipt.occurrence_type and
                  &1.occurrence_ref == receipt.occurrence_ref)
          ) ->
        {:error, :conflicting_mention_occurrence}

      is_nil(same_scope) ->
        {:ok, :new}

      not is_nil(same_scope.revoked_at) or not is_nil(same_scope.withdrawn_at) ->
        {:error, :withdrawn_mention}

      Map.take(same_scope, @facts) == Map.take(receipt, @facts) ->
        {:ok, :existing}

      receipt.occurrence_type == :edit and same_scope.selection_ref != receipt.selection_ref and
          same_scope.occurrence_ref != receipt.occurrence_ref ->
        {:ok, :existing}

      true ->
        {:error, :conflicting_mention_occurrence}
    end
  end
end
