defmodule GroupherServer.PublicCache.Directed do
  @moduledoc """
  在调用方事务中冻结社区缓存失效范围，并核对原失效行及唤醒。

      事实 -> 失效行及 Job -> 交接复核 -> 独立补扫
  """

  import Ecto.Query

  alias GroupherServer.{CMS, FrontDesk, Jobs, PublicCache, Repo}
  alias PublicCache.{Cloudflare, DeliveryConfig, Model.Invalidation, Persist, Scope}

  @limit 25

  @doc false
  def handoff(type, aggregate, causation_id) do
    with {:ok, attrs} <- intent(type, aggregate, causation_id),
         {:ok, row} <- register(attrs),
         {:ok, _} <- Jobs.require_public_cache_purge(row.id) do
      {:ok, row}
    end
  end

  @doc false
  def verify_handoff(type, aggregate, causation_id) do
    with {:ok, attrs} <- intent(type, aggregate, causation_id),
         {:ok, row} <- existing(attrs),
         true <- Jobs.public_cache_purge_registered?(row.id) do
      {:ok, :registered}
    else
      _ -> {:error, :handoff_unverified}
    end
  end

  @doc """
  在管理事务内仅核对原失效行、冻结范围和失败代次，返回脱敏状态。

  ## Examples

      recovery_state(invalidation_id, principal)
  """
  def recovery_state(id, principal) do
    with {:ok, _} <- CMS.authorize_directed_management(:public_cache, :inspect, principal),
         {:ok, ^id} <- Ecto.UUID.cast(id),
         %Invalidation{
           type: :community_presentation_changed,
           aggregate_type: "community",
           contract_version: 1,
           payload: %{"community" => slug, "zone" => _, "tags" => _}
         } = row <- Repo.one(from(i in Invalidation, where: i.id == ^id, lock: "FOR UPDATE")),
         {:ok, _} <- CMS.authorize_directed_management(:public_cache, :inspect, principal),
         true <- row.aggregate_id == to_string(row.community_id),
         {:ok, ^slug} <- current_community(row.community_id) do
      {:ok, %{id: id, generation: row.attempts, status: disposition(row)}}
    else
      {:error, :unauthorized} = error -> error
      _ -> {:error, :invalid_intent}
    end
  end

  defp current_community(id) do
    with {:ok, site} <- FrontDesk.resolve_community(id) do
      {:ok, site.slug}
    end
  end

  defp disposition(%{status: :dead, last_error_code: "external_unknown"}), do: :frozen

  defp disposition(%{status: :dead, locked_by: nil, last_error_code: code} = row)
       when code in ["zone_changed", "cloudflare_not_configured", "cloudflare_rate_limited"] do
    aggregate = %{id: row.community_id, community: row.payload["community"]}

    with {:ok, attrs} <- intent(row.type, aggregate, row.causation_id),
         true <- attrs.payload == row.payload,
         false <- Jobs.public_cache_purge_registered?(row.id),
         true <- DateTime.compare(row.available_at, DateTime.utc_now(:second)) != :gt do
      :recoverable
    else
      _ -> :blocked
    end
  end

  defp disposition(%{status: :dead}), do: :blocked
  defp disposition(%{status: status}), do: status

  defp intent(:community_presentation_changed = type, %{id: id, community: slug}, causation_id)
       when is_integer(id) and id > 0 and is_binary(slug) and byte_size(slug) in 1..128 and
              is_binary(causation_id) and byte_size(causation_id) == 36 do
    with true <- Repo.in_transaction?(),
         {:ok, ^causation_id} <- Ecto.UUID.cast(causation_id),
         {:ok, tags} <- Scope.tags(type, %{community: slug}),
         {:ok, zone} <- Cloudflare.zone() do
      now = DateTime.utc_now(:second)

      {:ok,
       %{
         id: Ecto.UUID.generate(),
         type: type,
         contract_version: 1,
         status: :pending,
         attempts: 0,
         aggregate_type: "community",
         aggregate_id: to_string(id),
         community_id: id,
         causation_id: causation_id,
         payload: %{"community" => slug, "zone" => zone, "tags" => tags},
         available_at: now,
         inserted_at: now,
         updated_at: now
       }}
    else
      _ -> {:error, :invalid_intent}
    end
  end

  defp intent(_, _, _), do: {:error, :invalid_intent}

  defp register(attrs) do
    case Repo.insert_all(Invalidation, [attrs], on_conflict: :nothing, returning: true) do
      {1, [row]} -> {:ok, row}
      {0, []} -> existing(attrs)
    end
  end

  defp existing(attrs) do
    query =
      from(i in Invalidation,
        where:
          i.causation_id == ^attrs.causation_id and i.type == ^attrs.type and
            i.aggregate_type == ^attrs.aggregate_type and i.aggregate_id == ^attrs.aggregate_id,
        lock: "FOR UPDATE"
      )

    case Repo.one(query) do
      %{payload: payload, community_id: id, status: :pending, contract_version: 1} = row
      when payload == attrs.payload and id == attrs.community_id ->
        {:ok, row}

      _ ->
        {:error, :intent_conflict}
    end
  end

  @doc false
  def sweep(cursor) when is_nil(cursor) or is_binary(cursor) do
    if is_nil(cursor) or (byte_size(cursor) == 36 and Ecto.UUID.cast(cursor) == {:ok, cursor}) do
      Repo.transact_result(fn ->
        rows = Repo.all(due(cursor))
        next = if length(rows) == @limit, do: List.last(rows).id, else: nil

        Enum.reduce_while(rows, {:ok, %{scheduled: 0, frozen: 0, next: next}}, fn row,
                                                                                  {:ok, counts} ->
          case restore(row) do
            {:ok, :active} -> {:cont, {:ok, counts}}
            {:ok, key} -> {:cont, {:ok, Map.update!(counts, key, &(&1 + 1))}}
            error -> {:halt, error}
          end
        end)
      end)
    else
      {:error, :invalid_cursor}
    end
  end

  def sweep(_), do: {:error, :invalid_cursor}

  defp due(cursor) do
    lease = DeliveryConfig.delivery_lease_seconds()

    query =
      from(i in Invalidation,
        where: not is_nil(i.payload["zone"]),
        where:
          (i.status == :pending and i.available_at <= fragment("statement_timestamp()")) or
            (i.status == :delivering and
               i.locked_at <= fragment("statement_timestamp() - ? * interval '1 second'", ^lease)),
        order_by: i.id,
        lock: "FOR UPDATE SKIP LOCKED",
        limit: @limit
      )

    if cursor, do: from(i in query, where: i.id > ^cursor), else: query
  end

  defp restore(%{status: :delivering} = row) do
    with {:ok, _} <- Persist.freeze(row) do
      {:ok, :frozen}
    end
  end

  defp restore(row) do
    if Jobs.public_cache_purge_registered?(row.id) do
      {:ok, :active}
    else
      with {:ok, _} <- Jobs.require_public_cache_purge(row.id) do
        {:ok, :scheduled}
      end
    end
  end
end
