defmodule GroupherServer.Messaging.EmailWorker do
  @moduledoc """
  单条即时投递，调用前两次复核原依据。未知受理按原身份对账。
  到期扫描 -> 领取 -> 冻结 -> 隔离受理 -> 回执。
  """
  import Ecto.Query
  alias GroupherServer.{Messaging, Repo}
  alias Messaging.{DeliveryProvider, DeliveryRoute, DeliveryStore, EmailQueue}

  @doc "按原账户和数据库游标排查未知尝试。缺失证据保留冻结，继续扫描其他项目。"
  def reconcile_page(after_id, limit)
      when is_integer(after_id) and after_id >= 0 and limit in 1..100 do
    with {:ok, %{ledger: ledger, account: account}} <- provider() do
      rows =
        Repo.all(
          from(a in "email_attempts",
            prefix: "messaging",
            where: a.account == ^account and a.state == "unknown" and a.id > ^after_id,
            order_by: a.id,
            limit: ^limit,
            select: {a.id, a.request_key, a.generation}
          )
        )

      results =
        Enum.map(rows, fn {id, key, generation} ->
          {id, DeliveryProvider.reconcile(ledger, {:email, account, key, generation})}
        end)

      {:ok, results}
    end
  end

  defp provider do
    with {:ok, %{ledger: ledger, account: account} = config} <- DeliveryRoute.isolated_provider(),
         true <- is_pid(ledger) and node(ledger) == node() and Process.alive?(ledger),
         true <- Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z/, account) do
      {:ok, config}
    else
      _ -> {:error, :provider_unavailable}
    end
  end

  @doc "只在明确授权的本机隔离供应商上处理一个到期项目。"
  def run_once(recipient, reply)
      when reply in [:accept, :disconnect, :unknown, :permanent_rejection, :credentials_expired] do
    with {:ok, %{account: account} = config} <- provider(),
         {:ok, [id]} <- DeliveryStore.scan_due(recipient, System.system_time(:second), 1),
         {:ok, claim} <- DeliveryStore.claim([id], key(), System.system_time(:second), true) do
      identity = {:email, account, key(), claim.revisions[id]}
      request = key()
      current = fn -> evidence(recipient, id, claim.revisions[id], config) end

      case DeliveryStore.freeze_verified(recipient, claim, identity, request, current) do
        {:ok, %{attempt: nil}} -> {:ok, :skipped}
        {:ok, %{attempt: attempt}} -> submit(config, recipient, attempt, current, reply)
        error -> error
      end
    else
      {:ok, []} -> {:ok, :idle}
      {:error, _} = error -> error
      _ -> {:error, :provider_unavailable}
    end
  end

  defp key, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  defp submit(%{ledger: ledger} = config, recipient, attempt, current, reply) do
    check = fn ->
      proof = current.()
      [id] = attempt.items

      %{
        owner: attempt.owner,
        request_ref: attempt.request_ref,
        message: attempt.message,
        channel_enabled: proof.channel_enabled and provider() == {:ok, config},
        routes: proof.routes,
        continuity: %{id => proof.proofs[id].continuity},
        continuous_eligibility:
          Enum.any?(proof.proofs[id].reasons, fn {_, status} -> status == :eligible end),
        first_call_valid: true
      }
    end

    with {:ok, response} <-
           DeliveryProvider.submit_verified(ledger, recipient, attempt.identity, check, reply) do
      DeliveryProvider.response(ledger, attempt.identity, response)
    end
  end

  defp evidence(recipient, id, revision, config) do
    {:ok, route} = DeliveryRoute.current_in_transaction(recipient)

    rows =
      Repo.all(
        from(d in "notice_deliveries",
          prefix: "messaging",
          join: n in "notice_facts",
          prefix: "messaging",
          on: n.id == d.notice_id,
          join: r in "notice_reasons",
          prefix: "messaging",
          on: r.notice_id == n.id,
          where: d.id == ^id and d.delivery_scope == "notice" and n.recipient_id == ^recipient,
          where:
            is_nil(n.withdrawn_at) and r.role_state == "proven" and
              r.authorization_state == "allowed",
          where: is_nil(r.revoked_at) and r.email_generation == ^route.channel_generation,
          order_by: r.id,
          select:
            {n.id, r.type, r.instance_ref, r.source_revision, n.occurrence_type, n.occurrence_ref,
             n.scope_ref}
        )
      )
      |> Enum.filter(fn {_, type, ref, _, occurrence, source, scope} ->
        key =
          cond do
            type == "subscription" ->
              {:subscription, ref, scope}

            occurrence == "comment" and type in ["mention", "reply", "comment"] ->
              {:comment, source, scope}

            type == "mention" ->
              {:mention, ref, scope}

            true ->
              nil
          end

        key != nil and
          EmailQueue.channel_in_transaction(recipient, key) ==
            {:ok, {route.channel_generation, route.channel_generation}}
      end)
      |> Enum.map(fn {notice, type, ref, version, _, _, _} ->
        {category(type), version, verify(config, recipient, notice, type, ref)}
      end)

    reasons =
      Enum.reduce(rows, %{mention: :invalid, interaction: :invalid, subscription: :invalid}, fn
        {category, _, :eligible}, acc ->
          Map.put(acc, category, :eligible)

        {category, _, :deferred}, acc ->
          Map.update!(acc, category, fn
            :eligible -> :eligible
            _ -> :deferred
          end)

        _, acc ->
          acc
      end)

    continuity =
      Enum.find_value([:mention, :interaction, :subscription], 1, fn category ->
        Enum.find_value(rows, fn
          {^category, version, :eligible} -> version
          _ -> nil
        end)
      end)

    %{
      now: System.system_time(:second),
      channel_enabled: true,
      routes: %{id => {recipient, route.address_revision, :private}},
      proofs: %{id => %{revision: revision, continuity: continuity, reasons: reasons}}
    }
  end

  defp category("mention"), do: :mention
  defp category("subscription"), do: :subscription
  defp category(type) when type in ["comment", "reply"], do: :interaction

  defp verify(%{fixture_access: access}, recipient, notice, type, ref)
       when is_function(access, 4) do
    access.(recipient, notice, type, ref)
  end

  defp verify(_, recipient, _, "subscription", ref) do
    case GroupherServer.Subs.email_delivery_in_transaction(ref, recipient) do
      {:ok, _} -> :eligible
      {:error, :email_not_authorized} -> :invalid
      {:error, _} -> :deferred
    end
  end

  defp verify(_, recipient, notice, type, ref) do
    case Messaging.DirectEmailAccess.verify_in_transaction(recipient, notice, type, ref) do
      {:ok, :eligible} -> :eligible
      {:error, _} -> :deferred
    end
  end
end
