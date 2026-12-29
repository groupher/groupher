defmodule GroupherServer.EventHub.Retention do
  @moduledoc """
  仅由已装配的领域 owner 处理有界来源集合。
  保存未结工作、恢复依据及仍依赖历史事实的目标。

      权限与期限 -> 来源锁 -> 工作及覆盖复核 -> 原子清理
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Authority, Model}

  @doc false
  def admit(%{persistence: %{retention: :retain}}, _, _), do: {:ok, :current}

  # 受控生产清单尚无托管留存 owner。拒绝写入，不动态分派到任意配置模块。
  if Application.compile_env(:groupher_server, :env) == :test do
    def admit(%{persistence: %{retention: :managed}} = contract, key, meta) do
      case Authority.owner() do
        {:ok, owner} ->
          GroupherServer.Test.EventHub.FixtureDispatch.admit(owner, contract, key, meta)

        {:error, _} ->
          if retired?(Atom.to_string(contract.type), key) do
            {:error, :expired_fact}
          else
            {:error, :retention_authority_unavailable}
          end
      end
    end
  else
    def admit(%{persistence: %{retention: :managed}} = contract, key, _meta) do
      if retired?(Atom.to_string(contract.type), key) do
        {:error, :expired_fact}
      else
        {:error, :retention_authority_unavailable}
      end
    end
  end

  def admit(_, _, _), do: {:error, :unknown_retention}

  @doc false
  def retired?(type, key) do
    digest = :crypto.hash(:sha256, key)

    Repo.exists?(
      from(r in Model.Retirement, where: r.event_type == ^type and r.key_digest == ^digest)
    )
  end

  @doc "只清理明确选定且满足全部条件的来源。"
  def clean(actor, ids) when is_list(ids) and length(ids) in 1..20 do
    with {:ok, owner} <- Authority.owner(),
         true <- Enum.all?(ids, &valid_id?/1) and Enum.uniq(ids) == ids,
         {:ok, _} <- Authority.authorize(owner, :clean, actor, %{}, nil) do
      Repo.transact_result(fn ->
        for id <- Enum.sort(ids), reduce: {:ok, []} do
          {:ok, results} ->
            case clean_one(owner, actor, id) do
              {:ok, outcome} -> {:ok, [{id, outcome} | results]}
              error -> error
            end

          error ->
            error
        end
      end)
    else
      false -> {:error, :invalid_ids}
      error -> error
    end
  end

  def clean(_, _), do: {:error, :invalid_ids}

  defp valid_id?(id) when is_binary(id) and byte_size(id) == 36 do
    Ecto.UUID.cast(id) == {:ok, id}
  end

  defp valid_id?(_), do: false

  defp clean_one(owner, actor, id) do
    case Repo.one(from(e in Model.Event, where: e.id == ^id, lock: "FOR UPDATE SKIP LOCKED")) do
      nil ->
        {:ok, :unknown}

      source ->
        with {:ok, _} <- Authority.authorize(owner, :clean, actor, %{}, source),
             {:ok, :managed} <- managed(source),
             {:ok, :expired} <- owner.retention(source),
             {:ok, work} when is_list(work) <- dependencies(owner, source) do
          remove(source, work)
        else
          {:ok, :retain} -> {:ok, :retained}
          {:error, _} = error -> error
          _ -> {:error, :unauthorized}
        end
    end
  end

  defp managed(%{expected_routes: %{"retention" => "managed"}}), do: {:ok, :managed}
  defp managed(_), do: {:ok, :retain}

  defp dependencies(owner, %{dispatch_status: :dispatched} = source) do
    work =
      Repo.all(
        from(w in Model.WorkItem,
          where: w.event_id == ^source.id,
          order_by: w.id,
          limit: 257,
          lock: "FOR UPDATE"
        )
      )

    ids = Enum.map(work, & &1.id)

    audit =
      from(r in Model.Recovery,
        where:
          (r.work_type == :event and r.work_id == ^source.id) or
            (r.work_type == :work_item and r.work_id in ^ids)
      )

    children = from(e in Model.Event, where: e.causation_id == ^source.id)

    if length(work) <= 256 and
         Enum.all?(work, &(&1.status == :completed and is_nil(&1.lease_until))) and
         not Repo.exists?(audit) and not Repo.exists?(children) and covered?(owner, source, work) do
      {:ok, work}
    else
      {:ok, :retain}
    end
  end

  defp dependencies(_, _), do: {:ok, :retain}

  defp covered?(
         _,
         %{handoff: %{"unused" => true}, expected_routes: %{"unused_reason" => reason}},
         []
       )
       when is_binary(reason) and byte_size(reason) > 0 do
    true
  end

  defp covered?(
         owner,
         %{handoff: %{"listeners" => listeners}, expected_routes: %{"listeners" => routes}} =
           source,
         work
       )
       when is_map(listeners) and is_map(routes) and map_size(listeners) in 1..32 do
    keys =
      for {listener, %{"items" => items}} <- listeners,
          is_list(items),
          item <- items,
          do: {listener, item}

    actual = Enum.map(work, &{&1.listener_key, &1.item_key})

    targets =
      for {listener, %{"target" => target, "requested" => generation}} <- listeners,
          do: {listener, target, generation}

    valid =
      Enum.all?(listeners, fn
        {key, %{"items" => items}} ->
          match?(%{"work" => "work_item"}, routes[key]) and is_list(items) and
            length(items) in 1..64

        {listener, %{"target" => key, "requested" => generation}} ->
          match?(%{"work" => "progress"}, routes[listener]) and is_binary(key) and
            is_integer(generation) and generation > 0

        _ ->
          false
      end)

    valid and map_size(routes) == map_size(listeners) and Enum.sort(keys) == Enum.sort(actual) and
      covered_targets?(owner, source, targets)
  end

  defp covered?(_, _, _), do: false

  defp covered_targets?(_, _, []), do: true

  defp covered_targets?(owner, source, targets) do
    identities =
      for {listener, target, _} <- targets, do: %{listener_key: listener, target_key: target}

    query =
      from(p in Model.Progress,
        join: v in values(identities, %{listener_key: :string, target_key: :string}),
        on: p.listener_key == v.listener_key and p.target_key == v.target_key,
        order_by: p.id,
        lock: "FOR UPDATE"
      )

    rows = Repo.all(query)
    indexed = Map.new(rows, &{{&1.listener_key, &1.target_key}, &1})
    ids = Enum.map(rows, & &1.id)
    audit = from(r in Model.Recovery, where: r.work_type == :progress and r.work_id in ^ids)

    not Repo.exists?(audit) and
      Enum.all?(targets, fn {listener, target, generation} ->
        case indexed[{listener, target}] do
          %{status: :pending, lease_until: nil, last_error_code: nil, requested: requested} = row
          when requested >= generation ->
            case owner.dependency(source, row, generation) do
              {:ok, :independent} -> true
              {:ok, :covered} -> row.applied >= generation
              _ -> false
            end

          _ ->
            false
        end
      end)
  end

  defp remove(source, work) do
    ids = Enum.map(work, & &1.id)
    {count, _} = Repo.delete_all(from(w in Model.WorkItem, where: w.id in ^ids))

    if count == length(ids) do
      receipt = %Model.Retirement{
        event_id: source.id,
        event_type: source.type,
        key_digest: :crypto.hash(:sha256, source.business_key)
      }

      with {:ok, _} <- Repo.insert(receipt) do
        Repo.delete(source)
      end
      |> case do
        {:ok, _} -> {:ok, :removed}
        error -> error
      end
    else
      {:error, :incomplete_cleanup}
    end
  end
end
