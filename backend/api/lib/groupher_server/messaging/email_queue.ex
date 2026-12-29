defmodule GroupherServer.Messaging.EmailQueue do
  @moduledoc """
  原发生邮件授权与持久排期。首次拒绝也记录，重放不追认。
  原发生 -> 邮件代次 -> Notice 理由 -> 唯一邮件投递。
  """
  import Ecto.Query
  alias GroupherServer.{Repo, Messaging}
  alias Messaging.{DeliveryRoute, DeliveryStore}

  @doc "与原发生同事务，按收件人及稳定来源键冻结首次选择。"
  def freeze_in_transaction(recipient, source_key) do
    if Repo.in_transaction?() do
      generation = generation(recipient)

      row = %{
        recipient_id: recipient,
        source_key: key(source_key),
        generation: generation,
        inserted_at: DateTime.utc_now(:second)
      }

      Repo.insert_all("email_source_grants", [row], prefix: "messaging", on_conflict: :nothing)
      {:ok, :recorded}
    else
      {:error, :transaction_required}
    end
  end

  @doc "仅首次授权且当前代次连续时返回邮件证据。"
  def channel_in_transaction(recipient, source_key) do
    if Repo.in_transaction?() do
      current = generation(recipient)

      original =
        Repo.one(
          from(g in "email_source_grants",
            prefix: "messaging",
            where: g.recipient_id == ^recipient and g.source_key == ^key(source_key),
            select: g.generation
          )
        )

      {:ok, if(current && current == original, do: {current, current})}
    else
      {:error, :transaction_required}
    end
  end

  @doc "同一收件人的多个原发生共用本次渠道复核，缺证仍拒绝。"
  def channels_in_transaction(pairs) when is_list(pairs) and length(pairs) <= 500 do
    with true <- Repo.in_transaction?(),
         true <- Enum.all?(pairs, &match?({id, _} when is_integer(id) and id > 0, &1)) do
      read_channels(Enum.uniq(pairs))
    else
      false ->
        if Repo.in_transaction?() do
          {:error, :invalid_sources}
        else
          {:error, :transaction_required}
        end
    end
  end

  def channels_in_transaction(_), do: {:error, :invalid_sources}
  defp read_channels([]), do: {:ok, %{}}

  defp read_channels(pairs) do
    recipients = pairs |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()

    keys =
      Enum.map(pairs, fn {recipient, source} ->
        %{recipient_id: recipient, source_key: key(source)}
      end)

    {:ok, current} = DeliveryRoute.generations_in_transaction(recipients)

    origins =
      Repo.all(
        from(g in "email_source_grants",
          prefix: "messaging",
          join: source in values(keys, %{recipient_id: :integer, source_key: :binary}),
          on: g.recipient_id == source.recipient_id and g.source_key == source.source_key,
          select: {{g.recipient_id, g.source_key}, g.generation}
        )
      )
      |> Map.new()

    {:ok,
     Map.new(pairs, fn {recipient, source} = pair ->
       value = current[recipient]
       original = origins[{recipient, key(source)}]
       {pair, if(value && value == original, do: {value, value})}
     end)}
  end

  defp key(source), do: :crypto.hash(:sha256, :erlang.term_to_binary(source, [:deterministic]))

  defp generation(recipient) do
    case DeliveryRoute.current_in_transaction(recipient) do
      {:ok, route} -> route.channel_generation
      {:error, :route_denied} -> nil
    end
  end

  @doc "在通知写入事务内按原 Notice 排期。已冻结、已受理及重复理由均保留原归属。"
  def refresh_in_transaction(notice_id, recipient) do
    if Repo.in_transaction?() do
      case DeliveryRoute.current_in_transaction(recipient) do
        {:ok, route} -> refresh(notice_id, recipient, route)
        {:error, :route_denied} -> {:ok, :unchanged}
      end
    else
      {:error, :transaction_required}
    end
  end

  defp refresh(notice_id, recipient, route) do
    notice =
      Repo.one(
        from(n in "notice_facts",
          prefix: "messaging",
          where: n.id == ^notice_id and n.recipient_id == ^recipient,
          select: %{withdrawn_at: n.withdrawn_at},
          lock: "FOR NO KEY UPDATE"
        )
      )

    existing =
      Repo.one(
        from(d in "notice_deliveries",
          prefix: "messaging",
          where:
            d.notice_id == ^notice_id and d.channel == "email" and d.delivery_scope == "notice",
          select: {d.state, d.generation}
        )
      )

    eligible =
      match?(%{withdrawn_at: nil}, notice) and
        Repo.exists?(
          from(r in "notice_reasons",
            prefix: "messaging",
            where: r.notice_id == ^notice_id and r.email_generation == ^route.channel_generation,
            where:
              r.authorization_state == "allowed" and r.role_state == "proven" and
                is_nil(r.revoked_at)
          )
        )

    case {existing, eligible} do
      _ when is_nil(notice) -> {:error, :notice_mismatch}
      {nil, true} -> plan(notice_id, recipient, route, 1, true)
      {{"pending", revision}, false} -> plan(notice_id, recipient, route, revision + 1, false)
      {{"cancelled", revision}, true} -> plan(notice_id, recipient, route, revision + 1, true)
      _ -> {:ok, :unchanged}
    end
  end

  defp plan(notice_id, recipient, route, revision, enabled) do
    due = if enabled, do: %{immediate: System.system_time(:second)}, else: %{}
    target = {recipient, route.address_revision, :private}

    with {:ok, _} <- DeliveryStore.plan_in_transaction(notice_id, revision, target, due) do
      {:ok, :queued}
    end
  end
end
