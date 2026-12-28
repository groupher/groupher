defmodule GroupherServer.Messaging.EmailWorker do
  @moduledoc """
  单条即时投递，调用前两次复核原依据。未知受理按原身份对账。
  到期扫描 -> 领取 -> 冻结 -> 隔离受理 -> 回执。
  """
  import Ecto.Query
  alias GroupherServer.{Messaging, Repo}
  alias Messaging.{DeliveryProvider, DeliveryRoute, DeliveryStore}

  @doc "只在明确授权的本机隔离供应商上处理一个到期项目。"
  def run_once(recipient, reply)
      when reply in [:accept, :disconnect, :unknown, :permanent_rejection, :credentials_expired] do
    with {:ok, %{ledger: ledger, account: account}} <- DeliveryRoute.isolated_provider(),
         true <- is_pid(ledger) and node(ledger) == node() and Process.alive?(ledger),
         {:ok, [id]} <- DeliveryStore.scan_due(recipient, System.system_time(:second), 1),
         {:ok, claim} <- DeliveryStore.claim([id], key(), System.system_time(:second), true) do
      identity = {:email, account, key(), claim.revisions[id]}
      request = key()
      current = fn -> evidence(recipient, id, claim.revisions[id]) end

      case DeliveryStore.freeze_verified(recipient, claim, identity, request, current) do
        {:ok, %{attempt: nil}} -> {:ok, :skipped}
        {:ok, %{attempt: attempt}} -> submit(ledger, recipient, attempt, current, reply)
        error -> error
      end
    else
      {:ok, []} -> {:ok, :idle}
      {:error, _} = error -> error
      _ -> {:error, :provider_unavailable}
    end
  end

  defp key, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  defp submit(ledger, recipient, attempt, current, reply) do
    check = fn ->
      proof = current.()
      [id] = attempt.items

      %{
        owner: attempt.owner,
        request_ref: attempt.request_ref,
        message: attempt.message,
        channel_enabled: proof.channel_enabled,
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

  defp evidence(recipient, id, revision) do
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
          select: {r.type, r.instance_ref, r.source_revision}
        )
      )

    reasons =
      Enum.reduce(rows, %{mention: :invalid, interaction: :invalid, subscription: :invalid}, fn
        {"mention", _, _}, acc -> %{acc | mention: :eligible}
        {type, _, _}, acc when type in ["reply", "comment"] -> %{acc | interaction: :eligible}
        {"subscription", _, _}, acc -> %{acc | subscription: :deferred}
        _, acc -> acc
      end)

    continuity =
      Enum.find_value(rows, 1, fn
        {"mention", _, version} ->
          version

        {type, _, version} when type in ["reply", "comment"] and reasons.mention != :eligible ->
          version

        _ ->
          nil
      end)

    %{
      now: System.system_time(:second),
      channel_enabled: true,
      routes: %{id => {recipient, route.address_revision, :private}},
      proofs: %{id => %{revision: revision, continuity: continuity, reasons: reasons}}
    }
  end
end
