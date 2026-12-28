defmodule GroupherServer.Messaging.EmailWorker do
  @moduledoc """
  单条即时投递，调用前两次复核原依据。未知受理按原身份对账。
  到期扫描 -> 领取 -> 冻结 -> 隔离受理 -> 回执。
  """
  import Ecto.Query
  alias GroupherServer.{Messaging, Repo}
  alias Messaging.{DeliveryProvider, DeliveryRoute, DeliveryStore, EmailQueue}

  @doc "补扫暂时缺证的项目。恢复时只按原授权再次排期，未知尝试始终留给对账。"
  def recover_page(recipient, after_id, limit) do
    with {:ok, config} <- provider(),
         {:ok, rows} <- DeliveryStore.scan_deferred(recipient, after_id, limit) do
      {:ok, Enum.map(rows, &recover_item(recipient, &1, config))}
    end
  end

  defp recover_item(recipient, row, config) do
    result =
      Repo.transact_result(fn ->
        case DeliveryRoute.current_in_transaction(recipient) do
          {:ok, route} ->
            proof = evidence(recipient, row.id, row.revision, config, route)

            if Enum.any?(proof.proofs[row.id].reasons, fn {_, status} -> status == :eligible end) do
              EmailQueue.refresh_in_transaction(row.notice_id, recipient)
            else
              {:ok, :unchanged}
            end

          {:error, :route_denied} ->
            {:ok, :unchanged}
        end
      end)

    {row.id, result}
  end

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
    with {:ok, config} <- provider(),
         {:ok, [id]} <- DeliveryStore.scan_due(recipient, System.system_time(:second), 1) do
      dispatch(config, recipient, id, reply)
    else
      {:ok, []} -> {:ok, :idle}
      error -> error
    end
  end

  @doc "重启后按持久游标领取到期项目，单项失败不阻止其他收件人。"
  def dispatch_page(after_id, limit) do
    with {:ok, config} <- provider(),
         {:ok, rows} <-
           DeliveryStore.scan_notice_page(after_id, System.system_time(:second), limit) do
      {:ok,
       Enum.map(rows, fn {id, recipient} -> {id, dispatch(config, recipient, id, :accept)} end)}
    end
  end

  defp dispatch(%{account: account} = config, recipient, id, reply) do
    with {:ok, %{revisions: _} = claim} <-
           DeliveryStore.claim_notice(recipient, id, key(), System.system_time(:second)) do
      identity = {:email, account, key(), claim.revisions[id]}
      request = key()

      current = fn ->
        {:ok, route} = DeliveryRoute.current_in_transaction(recipient)
        evidence(recipient, id, claim.revisions[id], config, route)
      end

      case DeliveryStore.freeze_verified(recipient, claim, identity, request, current) do
        {:ok, %{attempt: nil}} ->
          {:ok, :skipped}

        {:ok, %{attempt: attempt}} ->
          submit(config, recipient, attempt, current, reply, claim.claimed_at)

        error ->
          error
      end
    else
      {:ok, :skipped} -> {:ok, :skipped}
      {:error, _} = error -> error
      _ -> {:error, :provider_unavailable}
    end
  end

  defp key, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  defp submit(%{ledger: ledger} = config, recipient, attempt, current, reply, claimed_at) do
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
        first_call_valid: DeliveryStore.lease_valid?(claimed_at, proof.now)
      }
    end

    with {:ok, response} <-
           DeliveryProvider.submit_verified(ledger, recipient, attempt.identity, check, reply) do
      DeliveryProvider.response(ledger, attempt.identity, response)
    end
  end

  defp evidence(recipient, id, revision, config, route) do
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
        case type do
          "subscription" ->
            granted?(recipient, {:subscription, ref, scope}, route)

          type when type in ["mention", "reply", "comment"] ->
            direct_grant?(config, recipient, {type, ref, occurrence, source, scope}, route)

          _ ->
            false
        end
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

  # 原编辑实例由 CMS 判别文章或评论。隔离夹具无来源模块，单独核对原键。
  defp direct_grant?(
         %{fixture_access: _},
         recipient,
         {type, ref, occurrence, source, scope},
         route
       ) do
    key = if occurrence == "comment", do: {:comment, source, scope}, else: {:mention, ref, scope}
    (occurrence == "comment" or type == "mention") and granted?(recipient, key, route)
  end

  defp direct_grant?(_, _, _, _), do: true

  defp granted?(recipient, key, route) do
    EmailQueue.channel_in_transaction(recipient, key) ==
      {:ok, {route.channel_generation, route.channel_generation}}
  end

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
