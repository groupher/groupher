defmodule GroupherServer.Messaging.DeliveryRoute do
  @moduledoc """
  MSG5.a 隔离地址证明。只在测试中登记已核对的夹具地址，实际账号邮箱不是授权证明。
  调用方在账户和路线锁内核对原发生与渠道，地址不进入冻结文案或供应商账本。

      account -> verified route -> original reason -> frozen authority
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Repo}
  alias Accounts.Model.User

  @isolated Mix.env() == :test

  @doc "受控登记。原意图相同的重放只读，地址变更或迟到操作不能复活旧证明。"
  def register(recipient, expected_revision, address, enabled, operation_ref)
      when is_integer(recipient) and recipient > 0 and is_integer(expected_revision) and
             expected_revision >= 0 and is_binary(address) and is_boolean(enabled) do
    if @isolated do
      register_isolated(recipient, expected_revision, address, enabled, operation_ref)
    else
      {:error, :route_denied}
    end
  end

  def register(_, _, _, _, _), do: {:error, :route_denied}

  defp register_isolated(recipient, expected_revision, address, enabled, operation_ref) do
    case Ecto.UUID.dump(operation_ref) do
      {:ok, operation} ->
        Repo.transact_result(fn ->
          {email, previous} = lock(recipient)
          intent = digest({recipient, expected_revision, address, enabled})

          register_locked(
            recipient,
            email,
            previous,
            expected_revision,
            address,
            enabled,
            operation,
            intent
          )
        end)

      :error ->
        {:error, :route_denied}
    end
  end

  defp register_locked(_, email, _, _, address, _, _, _) when email != address or address == "" do
    {:error, :address_mismatch}
  end

  defp register_locked(_, _, %{operation_ref: operation} = row, expected, _, _, operation, intent) do
    if row.intent_fingerprint == intent and row.address_revision == expected + 1 and
         not is_nil(row.verified_at) do
      {:ok, version(row)}
    else
      {:error, :stale_route}
    end
  end

  defp register_locked(recipient, _, previous, expected, address, enabled, operation, intent) do
    revision = if previous, do: previous.address_revision, else: 0

    if revision == expected do
      timestamp = DateTime.utc_now(:second)

      row = %{
        recipient_id: recipient,
        address_fingerprint: digest(address),
        address_revision: expected + 1,
        channel_generation: generation(previous, enabled),
        enabled: enabled,
        verified_at: timestamp,
        operation_ref: operation,
        intent_fingerprint: intent,
        updated_at: timestamp
      }

      case Repo.insert_all("email_route_proofs", [row],
             prefix: "messaging",
             conflict_target: [:recipient_id],
             on_conflict: {:replace, Map.keys(row) -- [:recipient_id]}
           ) do
        {1, nil} -> {:ok, version(row)}
        _ -> {:error, :route_write_incomplete}
      end
    else
      {:error, :stale_route}
    end
  end

  defp version(row) do
    %{address_revision: row.address_revision, channel_generation: row.channel_generation}
  end

  defp generation(nil, _), do: 1
  defp generation(%{enabled: enabled, channel_generation: generation}, enabled), do: generation
  defp generation(row, _), do: row.channel_generation + 1

  @doc "在同一事务中先锁账号，再锁地址证明。缺失、撤销、换址或关闭均拒绝。"
  def current_in_transaction(recipient) do
    if @isolated and Repo.in_transaction?() do
      case lock(recipient) do
        {email, %{enabled: true, verified_at: %DateTime{}} = row}
        when is_binary(email) and email != "" ->
          if digest(email) == row.address_fingerprint do
            {:ok, version(row)}
          else
            {:error, :route_denied}
          end

        _ ->
          {:error, :route_denied}
      end
    else
      {:error, :route_denied}
    end
  end

  defp lock(recipient) do
    email =
      Repo.one(
        from(u in User, where: u.id == ^recipient, select: u.email, lock: "FOR NO KEY UPDATE")
      )

    proof =
      Repo.one(
        from(p in "email_route_proofs",
          prefix: "messaging",
          where: p.recipient_id == ^recipient,
          lock: "FOR UPDATE",
          select: %{
            address_fingerprint: p.address_fingerprint,
            address_revision: p.address_revision,
            channel_generation: p.channel_generation,
            verified_at: p.verified_at,
            enabled: p.enabled,
            operation_ref: p.operation_ref,
            intent_fingerprint: p.intent_fingerprint
          }
        )
      )

    {email, proof}
  end

  @doc "仅隔离夹具的原提及证据。缺失原始渠道、资格或连续版本时整包回滚。"
  def freeze_authority(id, recipient, route, schedule, attempt) do
    rows = authority_rows(id, recipient, route, schedule, attempt)
    expected = length(attempt.items)

    case Repo.insert_all("email_attempt_authority", rows, prefix: "messaging") do
      {^expected, nil} -> {:ok, expected}
      _ -> {:error, :authority_write_incomplete}
    end
  end

  @doc "复核冻结证明。普通夹具不能绕过已登记证明，受控调用不能补造缺失记录。"
  def verify_authority(id, recipient, route, schedule, attempt) do
    rows =
      Repo.all(
        from(a in "email_attempt_authority",
          prefix: "messaging",
          where: a.attempt_id == ^id,
          order_by: a.delivery_id,
          select: %{
            attempt_id: a.attempt_id,
            delivery_id: a.delivery_id,
            address_revision: a.address_revision,
            channel_generation: a.channel_generation,
            proof_fingerprint: a.proof_fingerprint
          }
        )
      )

    case {route, rows} do
      {nil, []} ->
        {:ok, :fixture}

      {nil, _} ->
        Repo.rollback(:reconcile_only)

      {_, []} ->
        Repo.rollback(:reconcile_only)

      {_, _} ->
        if rows == authority_rows(id, recipient, route, schedule, attempt) do
          {:ok, :verified}
        else
          Repo.rollback(:reconcile_only)
        end
    end
  end

  defp authority_rows(id, recipient, route, schedule, attempt) do
    ids = attempt.items

    reasons = eligible_reasons(id, ids, route.channel_generation)
    if Enum.map(reasons, &elem(&1, 0)) != ids, do: Repo.rollback(:reconcile_only)

    Enum.map(reasons, fn {delivery, instance, revision} ->
      item = schedule.items[delivery]

      unless item.route == {recipient, route.address_revision, :private} and
               attempt.continuity[delivery] == revision and is_nil(item.withdrawn_at) do
        Repo.rollback(:reconcile_only)
      end

      %{
        attempt_id: id,
        delivery_id: delivery,
        address_revision: route.address_revision,
        channel_generation: route.channel_generation,
        proof_fingerprint: digest({item.business_key, instance, revision})
      }
    end)
  end

  defp eligible_reasons(id, ids, channel_generation) do
    Repo.all(
      from(d in "notice_deliveries",
        prefix: "messaging",
        join: i in "email_attempt_items",
        prefix: "messaging",
        on: i.delivery_id == d.id and i.attempt_id == ^id and i.reason == "mention",
        join: r in "notice_reasons",
        prefix: "messaging",
        on: r.notice_id == d.notice_id,
        where: d.id in ^ids and r.type == "mention" and r.role_state == "proven",
        where: r.authorization_state == "allowed" and is_nil(r.revoked_at),
        where: r.email_generation == ^channel_generation,
        order_by: [d.id, r.id],
        lock: fragment("FOR NO KEY UPDATE OF ?", r),
        select: {d.id, r.instance_ref, r.source_revision}
      )
    )
  end

  defp digest(value), do: :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
end
