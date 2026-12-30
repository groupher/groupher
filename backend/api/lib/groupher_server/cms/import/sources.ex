defmodule GroupherServer.CMS.Import.Sources do
  @moduledoc """
  仅向当前操作者展示已使用的来源。检查更新复用 Job，断开只停用连接。

      社区准入 -> 来源及目标核验 -> 版本比较 -> 新任务或断开回执
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Import.{Bindings, Datasets, Entry, Jobs, Transaction}
  alias CMS.Import.Model.{CollectionMapping, Connection, Job}
  alias CMS.Import.Model.Job.Target
  alias CMS.Model.{Community, DocsCollection}

  def list(%Community{id: id} = community, %Accounts.Model.User{id: actor_id} = actor)
      when is_integer(id) and id > 0 and is_integer(actor_id) and actor_id > 0 do
    Transaction.run(fn ->
      with {:ok, site} <- Jobs.admit(community, actor) do
        can_disconnect = can_disconnect?(site, actor)

        owned(site.id, actor.id)
        |> Repo.all()
        |> Enum.reduce([], fn connection, visible ->
          case project(connection, site, actor, can_disconnect) do
            {:ok, source} -> [source | visible]
            {:error, :import_forbidden} -> visible
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
        |> Enum.reverse()
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def list(_, _), do: {:error, :import_input_invalid}

  def start(community, actor, input), do: change(community, actor, input, :start)
  def disconnect(community, actor, input), do: change(community, actor, input, :disconnect)

  defp change(
         %Community{id: site_id} = community,
         %Accounts.Model.User{id: actor_id} = actor,
         %{source_id: id, command_id: command, version: version} = input,
         operation
       )
       when is_integer(site_id) and site_id > 0 and is_integer(actor_id) and actor_id > 0 and
              map_size(input) == 3 and is_binary(id) and byte_size(id) == 36 and
              is_binary(command) and byte_size(command) == 36 and is_binary(version) and
              byte_size(version) == 64 do
    with {:ok, ^id} <- Ecto.UUID.cast(id),
         {:ok, ^command} <- Ecto.UUID.cast(command),
         true <- Regex.match?(~r/\A[a-f0-9]{64}\z/, version) do
      Transaction.run(fn ->
        with {:ok, site} <- Jobs.admit(community, actor),
             %Connection{} = connection <-
               Repo.one(
                 from(c in owned(site.id, actor.id), where: c.hash_id == ^id, lock: "FOR UPDATE")
               ),
             {:ok, source} <- project(connection, site, actor, can_disconnect?(site, actor)),
             {:ok, result} <- apply_change(operation, site, actor, connection, source, input) do
          result
        else
          nil -> Repo.rollback(:import_job_not_found)
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  defp change(_, _, _, _), do: {:error, :import_input_invalid}

  defp owned(community_id, actor_id) do
    jobs =
      from(j in Job,
        where:
          j.community_id == ^community_id and j.actor_id == ^actor_id and not is_nil(j.command_id),
        select: j.connection_id
      )

    from(c in Connection,
      where:
        c.community_id == ^community_id and
          c.platform in [:github, :archive] and c.id in subquery(jobs),
      order_by: c.hash_id
    )
  end

  defp can_disconnect?(site, actor) do
    match?(
      {:ok, _},
      CMS.Gate.check_community_workflow_in_transaction(actor, :docs_queue_configure, site)
    )
  end

  defp project(connection, site, actor, can_disconnect) do
    rows =
      Repo.all(
        from(m in CollectionMapping,
          join: c in DocsCollection,
          on: c.id == m.collection_id and c.community_id == m.community_id,
          where:
            m.connection_id == ^connection.id and m.community_id == ^site.id and
              is_nil(c.archived_at),
          order_by: [m.collection_id, m.source_collection_key],
          select: {m.collection_id, c.slug, m.source_collection_key}
        )
      )

    ids = rows |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    with {:ok, bindings} <- Bindings.source_facts(connection_scope(connection), site, actor, ids) do
      syncs = last_syncs(connection)

      mappings =
        Enum.map(rows, fn {id, slug, key} ->
          {revision, time} = Map.get(syncs, {id, key}, {nil, nil})

          %{
            source_collection_key: key,
            collection_id: id,
            collection_slug: slug,
            source_revision: revision,
            synced_at: time
          }
        end)

      config = connection.config

      version =
        Datasets.digest(
          Jason.encode!([
            connection.hash_id,
            connection.status,
            connection.source_ref,
            config["branch"],
            config["content_root"],
            mappings,
            bindings
          ])
        )

      github = connection.platform == :github

      {:ok,
       %{
         source_id: connection.hash_id,
         platform: Atom.to_string(connection.platform),
         repo: if(github, do: connection.source_ref),
         branch: config["branch"],
         content_root: config["content_root"],
         source_key: if(not github, do: connection.source_ref),
         status: Atom.to_string(connection.status),
         version: version,
         mappings: mappings,
         actions: actions(connection, can_disconnect)
       }}
    end
  end

  defp last_syncs(connection) do
    Repo.all(
      from(j in Job,
        join: t in Target,
        on: t.job_id == j.id and t.community_id == j.community_id,
        where:
          j.connection_id == ^connection.id and j.community_id == ^connection.community_id and
            j.status == :completed and not is_nil(j.completed_at) and not is_nil(t.collection_id),
        order_by: [j.completed_at, j.id, t.plan_revision],
        where:
          fragment(
            "EXISTS (SELECT 1 FROM jsonb_each(?->'unitReceipts') AS r WHERE r.value->'collections'->?->>'collectionId' = ?::text AND (r.value->>'planRevision')::integer = ?)",
            j.result,
            t.target_key,
            t.collection_id,
            t.plan_revision
          ),
        select: {t.collection_id, t.source_collection_keys, j.source_revision, j.completed_at}
      )
    )
    |> Enum.reduce(%{}, fn {id, keys, revision, time}, acc ->
      Enum.reduce(keys, acc, &Map.put(&2, {id, &1}, {revision, time}))
    end)
  end

  defp connection_scope(connection) do
    %{community_id: connection.community_id, connection_id: connection.id}
  end

  defp actions(%Connection{status: :disabled}, _), do: []

  defp actions(connection, can_disconnect) do
    actions = if connection.platform == :github, do: ~w(check_updates adjust_mappings), else: []
    if can_disconnect, do: actions ++ ["disconnect"], else: actions
  end

  defp apply_change(
         :start,
         site,
         actor,
         %Connection{platform: :github, status: :active} = connection,
         source,
         input
       ) do
    existing =
      Repo.get_by(Job,
        community_id: site.id,
        actor_id: actor.id,
        connection_id: connection.id,
        command_id: input.command_id
      )

    with true <-
           source.version == input.version or
             (not is_nil(existing) and existing.source_info["management_version"] == input.version),
         {:ok, github} <-
           Entry.source(%{
             platform: "github",
             repo: source.repo,
             branch: source.branch,
             content_root: source.content_root
           }) do
      Jobs.start_from_connection(
        site,
        actor,
        connection,
        input.command_id,
        Map.put(github, :management_version, input.version)
      )
    else
      false -> {:error, :import_intent_conflict}
      {:error, _} = error -> error
    end
  end

  defp apply_change(:disconnect, site, actor, connection, source, input) do
    with {:ok, _} <-
           CMS.Gate.check_community_workflow_in_transaction(actor, :docs_queue_configure, site) do
      disconnect_locked(connection, source, actor, input, site)
    else
      {:error, _} -> {:error, :import_forbidden}
    end
  end

  defp apply_change(_, _, _, _, _, _), do: {:error, :import_forbidden}

  defp disconnect_locked(connection, source, actor, input, site) do
    receipt = %{
      "actorId" => actor.id,
      "commandId" => input.command_id,
      "version" => input.version
    }

    cond do
      connection.status == :disabled and connection.config["disconnection"] == receipt ->
        {:ok, source}

      connection.status != :active or source.version != input.version or
          Repo.exists?(
            from(j in Job,
              where:
                j.connection_id == ^connection.id and
                  j.actor_id == ^actor.id and j.command_id == ^input.command_id
            )
          ) ->
        {:error, :import_intent_conflict}

      active?(connection) ->
        {:error, :import_job_not_ready}

      true ->
        config = Map.put(connection.config, "disconnection", receipt)

        with {:ok, updated} <-
               Repo.update(Connection.changeset(connection, %{status: :disabled, config: config})) do
          project(updated, site, actor, true)
        end
    end
  end

  defp active?(connection) do
    now = DateTime.utc_now(:second)

    Repo.exists?(
      from(j in Job,
        where:
          j.connection_id == ^connection.id and
            j.community_id == ^connection.community_id and
            j.status in [:analyzing, :reviewing, :processing, :applying, :failed] and
            j.expires_at > ^now
      )
    )
  end
end
