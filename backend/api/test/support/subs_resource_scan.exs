defmodule GroupherServer.Test.Subs.ResourceScan do
  @moduledoc """
  仅供范围夹具验证完整游标和逐目标交接。没有业务发布或通知。
  """

  use GroupherServer.EventHub, key: :isolated_resource_scan, isolated: true, test_only: true

  alias GroupherServer.{EventHub, Repo}

  event(:isolated_resource_page,
    required: [:scan, :cursor, :keys],
    identity: [:scan, :cursor],
    compare: [:keys],
    validator: :valid_page?,
    require_suboperation: true
  )

  event(:isolated_resource_item,
    required: [:scan, :key],
    identity: [:scan, :key],
    compare: [],
    validator: :valid_item?,
    require_suboperation: true
  )

  listen([:isolated_resource_page, :isolated_resource_item])

  @doc "同一范围内的扫描和子项均使用真实 EventHub 领取权。"
  def registry! do
    EventHub.assemble_isolated!(
      [__MODULE__],
      [isolated_resource_scan: :runner],
      [],
      %{instance: "meh-08", build: "resource-test"}
    )
  end

  @doc "冻结有界样本，键为条件、代次、类型、目标与必要范围。"
  def start(keys, operation, time) do
    payload = %{scan: operation, cursor: "first", keys: Jason.encode!(Enum.sort(keys))}
    Repo.transact_result(fn -> persist(:isolated_resource_page, payload, "first", time, nil) end)
  end

  @doc false
  def valid_page?(%{keys: keys, cursor: cursor, scan: scan}) do
    with true <- Ecto.UUID.cast(scan) == {:ok, scan},
         {:ok, decoded} <- Jason.decode(keys),
         true <- is_list(decoded) and length(decoded) in 1..12,
         true <- Enum.all?(decoded, &valid_key?/1),
         true <- Enum.sort(Enum.uniq(decoded)) == decoded and Jason.encode!(decoded) == keys do
      cursor == "first" or Enum.any?(decoded, &(Jason.encode!(&1) == cursor))
    else
      _ -> false
    end
  end

  @doc false
  def valid_item?(%{scan: scan, key: key}) do
    Ecto.UUID.cast(scan) == {:ok, scan} and is_binary(key) and
      case Jason.decode(key) do
        {:ok, value} -> valid_key?(value) and Jason.encode!(value) == key
        _ -> false
      end
  end

  defp valid_key?([condition, period, type, target, scope]) do
    is_integer(condition) and condition > 0 and is_integer(period) and period > 0 and
      type in ["post", "doc"] and Ecto.UUID.cast(target) == {:ok, target} and
      (is_nil(scope) or (is_integer(scope) and scope > 0))
  end

  defp valid_key?(_), do: false

  @doc false
  @impl true
  def handle(%{type: :isolated_resource_item}, _), do: {:ok, :completed}

  def handle(%{type: :isolated_resource_page, payload: payload} = page, _) do
    keys = Jason.decode!(payload.keys)
    remaining = Enum.drop_while(keys, &(Jason.encode!(&1) != payload.cursor))
    remaining = if payload.cursor == "first", do: keys, else: Enum.drop(remaining, 1)
    {batch, rest} = Enum.split(remaining, 2)

    with {:ok, _} <- publish_items(page, batch),
         {:ok, _} <- continue(page, batch, rest) do
      {:ok, :completed}
    else
      {:error, reason} -> {:error, {:failed, reason}}
    end
  end

  defp publish_items(page, batch) do
    Enum.reduce_while(batch, {:ok, :published}, fn key, result ->
      ref = Jason.encode!(key)
      payload = %{scan: page.payload.scan, key: ref}

      case persist(:isolated_resource_item, payload, ref, page.meta.occurred_at, page.id) do
        {:ok, _} -> {:cont, result}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp continue(_, _, []), do: {:ok, :finished}

  defp continue(page, batch, _) do
    cursor = Jason.encode!(List.last(batch))
    payload = %{page.payload | cursor: cursor}
    persist(:isolated_resource_page, payload, cursor, page.meta.occurred_at, page.id)
  end

  defp persist(type, payload, ref, time, parent) do
    meta = %EventHub.Meta{
      operation_ref: payload.scan,
      occurred_at: time,
      causation_id: parent,
      suboperation_ref: ref
    }

    EventHub.persist(registry!(), type, 1, payload, meta)
  end
end
