defmodule GroupherServer.CMS.Import.Targets do
  @moduledoc """
  在社区授权和 Job 锁内保存目标选择，历史版本保留用于审计。

      目标选择 -> 核对已完成位置 -> 存储剩余目标和计划版本
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.Model.Job.Target
  alias CMS.Model.{DocsCollection, DocsPublishQueue}

  def validate(%{plan_revision: revision, targets: targets, decisions: decisions} = input)
      when map_size(input) == 3 and is_integer(revision) and revision >= 0 and
             is_list(targets) and length(targets) in 1..300 and is_list(decisions) and
             length(decisions) <= 300 do
    with {:ok, rows} <- normalize(targets),
         true <- unique?(rows, :target_key),
         true <- unique?(rows, :collection_id),
         true <- unique?(rows, :request_key),
         true <- unique?(rows, :slug),
         true <- Enum.all?(decisions, &decision?/1) do
      {:ok,
       %{
         plan_revision: revision,
         targets: Enum.sort_by(rows, & &1.target_key),
         decisions: decisions
       }}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def validate(_), do: {:error, :import_input_invalid}

  def decision?(%{target_key: key, content_key: content, action: action} = row) do
    map_size(row) == 3 and valid_target_key?(key) and valid_source_key?(content) and
      (action in ~w(keepLocal useSource skip independentCopy share) or
         action in CMS.Import.Planning.Input.mapping_actions())
  end

  def decision?(
        %{target_key: key, source_collection_key: source, node_key: node, action: action} = row
      ) do
    map_size(row) == 4 and valid_target_key?(key) and valid_source_key?(source) and
      valid_source_key?(node) and
      action in ~w(keepLocal useSource)
  end

  def decision?(_), do: false

  def external_decision(%{content_key: content} = row) do
    %{"targetKey" => row.target_key, "contentKey" => content, "action" => row.action}
  end

  def external_decision(row) do
    %{
      "targetKey" => row.target_key,
      "sourceCollectionKey" => row.source_collection_key,
      "nodeKey" => row.node_key,
      "action" => row.action
    }
  end

  defp normalize(targets) do
    Enum.reduce_while(targets, {:ok, []}, fn input, {:ok, rows} ->
      with %{source_collection_keys: keys} <- input,
           true <-
             is_list(keys) and length(keys) in 1..300 and Enum.all?(keys, &valid_source_key?/1),
           true <- length(keys) == length(Enum.uniq(keys)),
           {:ok, row} <- normalize_target(Map.delete(input, :source_collection_keys)) do
        {:cont, {:ok, [Map.put(row, :source_collection_keys, keys) | rows]}}
      else
        _ -> {:halt, {:error, :import_input_invalid}}
      end
    end)
  end

  defp normalize_target(%{target_key: key, existing_collection_id: id} = input)
       when map_size(input) == 2 and is_binary(id) and byte_size(id) == 36 do
    with true <- valid_target_key?(key),
         {:ok, id} <- Ecto.UUID.cast(id) do
      {:ok, %{target_key: key, collection_id: id}}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  defp normalize_target(%{target_key: key, new_collection_spec: spec} = input)
       when map_size(input) == 2 and is_map(spec) and map_size(spec) == 3 do
    with %{name: name, slug: slug, request_key: request_key} <- spec,
         true <- valid_target_key?(key),
         true <- is_binary(name) and String.valid?(name) and not String.contains?(name, <<0>>),
         true <- is_binary(slug) and String.valid?(slug),
         true <- is_binary(request_key) and byte_size(request_key) == 36,
         {:ok, request_key} <- Ecto.UUID.cast(request_key),
         %{valid?: true} <-
           DocsCollection.changeset(%DocsCollection{community_id: 1}, %{title: name, slug: slug}) do
      {:ok, %{target_key: key, name: name, slug: slug, request_key: request_key}}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  defp normalize_target(_), do: {:error, :import_input_invalid}

  defp valid_target_key?(key), do: valid_key?(key, 128)
  defp valid_source_key?(key), do: valid_key?(key, 255)

  defp valid_key?(key, max_bytes) do
    is_binary(key) and byte_size(key) in 1..max_bytes and String.valid?(key) and
      not String.contains?(key, <<0>>) and String.trim(key) != ""
  end

  defp unique?(rows, key) do
    values = Enum.flat_map(rows, fn row -> List.wrap(row[key]) end)
    length(values) == length(Enum.uniq(values))
  end

  def remaining(job, rows) do
    completed = completed(job)
    by_key = Map.new(completed, &{&1.target_key, &1})
    ids = MapSet.new(completed, & &1.collection_id)
    completed_keys = (job.result["completedUnits"] || []) |> Enum.flat_map(& &1["targetKeys"])
    pending = Enum.reject(rows, &Map.has_key?(by_key, &1.target_key))

    valid =
      Enum.all?(rows, fn row ->
        case by_key[row.target_key] do
          nil ->
            not MapSet.member?(ids, row[:collection_id])

          target ->
            row[:collection_id] == target.collection_id and
              row.source_collection_keys == target.source_collection_keys
        end
      end)

    if valid and length(completed_keys) == map_size(by_key) and pending != [] do
      {:ok, pending}
    else
      {:error, :import_intent_conflict}
    end
  end

  def completed(job) do
    units = job.result["completedUnits"] || []
    receipts = job.result["unitReceipts"] || %{}

    ids =
      for unit <- units, key <- unit["targetKeys"], into: %{} do
        {key, receipts[unit["unitId"]]["collections"][key]["collectionId"]}
      end

    if map_size(ids) == 0 do
      []
    else
      keys = Map.keys(ids)

      Repo.all(
        from(t in Target,
          where:
            t.job_id == ^job.id and t.community_id == ^job.community_id and
              t.target_key in ^keys and t.plan_revision <= ^job.plan_revision,
          order_by: [t.target_key, desc: t.plan_revision],
          distinct: t.target_key
        )
      )
      |> Enum.filter(fn target ->
        target.collection_id == Map.fetch!(ids, target.target_key) and
          is_binary(target.collection_id) and is_nil(target.new_collection_spec)
      end)
    end
  end

  def save(job, community, actor, rows) do
    ids = Enum.flat_map(rows, &List.wrap(&1[:collection_id]))
    slugs = Enum.flat_map(rows, &List.wrap(&1[:slug]))

    with {:ok, :pass} <- check_creation(community, actor, slugs),
         {:ok, :pass} <- check_bindings(community, ids, slugs) do
      revision = job.plan_revision + 1
      now = DateTime.utc_now(:second)

      revisions =
        Repo.all(
          from(q in DocsPublishQueue,
            where: q.community_id == ^community.id and q.collection_id in ^ids,
            select: {q.collection_id, q.tree_lock_version}
          )
        )
        |> Map.new()

      targets =
        Enum.map(rows, fn row ->
          %{
            job_id: job.id,
            community_id: community.id,
            plan_revision: revision,
            target_key: row.target_key,
            source_collection_keys: row.source_collection_keys,
            collection_id: row[:collection_id],
            target_revision:
              if(row[:collection_id], do: to_string(Map.get(revisions, row.collection_id, 0))),
            new_collection_spec: spec(row),
            inserted_at: now,
            updated_at: now
          }
        end)

      {count, _} = Repo.insert_all(Target, targets)
      if count == length(rows), do: {:ok, revision}, else: {:error, :import_intent_conflict}
    end
  end

  defp check_creation(_, _, []), do: {:ok, :pass}

  defp check_creation(community, actor, _) do
    case CMS.Gate.check_community_workflow_in_transaction(actor, :docs_queue_configure, community) do
      {:ok, _} -> {:ok, :pass}
      {:error, _} -> {:error, :import_forbidden}
    end
  end

  defp check_bindings(community, ids, slugs) do
    selected =
      Repo.all(
        from(c in DocsCollection,
          where: c.community_id == ^community.id and (c.id in ^ids or c.slug in ^slugs),
          order_by: c.id,
          lock: "FOR UPDATE",
          select: {c.id, c.slug, c.archived_at}
        )
      )

    active = for {id, _, nil} <- selected, id in ids, do: id

    cond do
      length(active) != length(ids) ->
        {:error, :import_job_not_found}

      Enum.any?(selected, fn {_, slug, _} -> slug in slugs end) ->
        {:error, :import_intent_conflict}

      true ->
        {:ok, :pass}
    end
  end

  def external(row) do
    target = %{
      "targetKey" => row.target_key,
      "sourceCollectionKeys" => row.source_collection_keys
    }

    case row do
      %{collection_id: id} ->
        Map.put(target, "existingCollectionId", id)

      %{name: name, slug: slug, request_key: request_key} ->
        Map.put(target, "newCollectionSpec", %{
          "name" => name,
          "slug" => slug,
          "requestKey" => request_key
        })
    end
  end

  defp spec(%{collection_id: _}), do: nil
  defp spec(row), do: Map.take(row, [:name, :slug, :request_key])

  def project(job) do
    Repo.all(
      from(t in Target,
        where: t.job_id == ^job.id and t.plan_revision == ^job.plan_revision,
        order_by: t.target_key
      )
    )
    |> Enum.map(fn target ->
      %{
        target_key: target.target_key,
        source_collection_keys: target.source_collection_keys,
        existing_collection_id: target.collection_id,
        new_collection_spec: project_spec(target.new_collection_spec)
      }
    end)
  end

  defp project_spec(nil), do: nil

  defp project_spec(spec) do
    %{name: spec["name"], slug: spec["slug"], request_key: spec["request_key"]}
  end
end
