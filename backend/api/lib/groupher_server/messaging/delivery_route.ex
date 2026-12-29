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

  @doc "本人邮件设置。账号邮箱本身不构成验证证明。"
  def preferences(recipient) do
    Repo.transact_result(fn ->
      {email, row} = lock(recipient)
      {:ok, settings(email, row)}
    end)
  end

  defp settings(_, nil), do: %{verified: false, enabled: false, revision: 0}

  defp settings(email, row) do
    verified =
      is_binary(email) and row.verified_at != nil and digest(email) == row.address_fingerprint

    %{verified: verified, enabled: verified and row.enabled, revision: row.address_revision}
  end

  @doc "签发一次性挑战。仅隔离收件进程可获得令牌。"
  def request_verification(recipient) do
    with {:ok, %{sink: sink}} <- isolated_provider(),
         {:ok, {email, token}} <- Repo.transact_result(fn -> issue(recipient) end) do
      send(sink, {:email_verification, email, token})
      {:ok, %{requested: true}}
    end
  end

  @doc "仅允许本机隔离供应商，禁止远程进程和空凭据。"
  def isolated_provider do
    config = Application.get_env(:groupher_server, :email_delivery, %{})

    case config do
      %{enabled: true, provider: "isolated", account: account, credential: credential, sink: sink}
      when @isolated and is_pid(sink) and is_binary(account) and is_binary(credential) ->
        if node(sink) == node() and String.valid?(account) and String.valid?(credential) and
             String.trim(account) != "" and String.trim(credential) != "" and Process.alive?(sink) do
          {:ok, config}
        else
          {:error, :provider_unavailable}
        end

      _ ->
        {:error, :provider_unavailable}
    end
  end

  defp issue(recipient) do
    {email, row} = lock(recipient)
    current = settings(email, row)

    cond do
      current.verified ->
        {:error, :already_verified}

      not is_binary(email) or byte_size(email) > 254 or
          not Regex.match?(~r/\A[^\s@]+@[^\s@]+\z/, email) ->
        {:error, :address_mismatch}

      true ->
        token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
        now = DateTime.utc_now(:second)
        revision = current.revision + 1

        proof = %{
          recipient_id: recipient,
          address_fingerprint: digest(email),
          address_revision: revision,
          channel_generation: if(row, do: row.channel_generation + 1, else: 1),
          enabled: false,
          verified_at: nil,
          operation_ref: Ecto.UUID.bingenerate(),
          intent_fingerprint: digest({recipient, revision}),
          updated_at: now
        }

        challenge = %{
          recipient_id: recipient,
          revision: revision,
          token_digest: digest(token),
          expires_at: DateTime.add(now, 900)
        }

        upsert("email_route_proofs", proof)
        upsert("email_challenges", challenge)
        {:ok, {email, token}}
    end
  end

  defp upsert(table, fields) do
    {1, nil} =
      Repo.insert_all(table, [fields],
        prefix: "messaging",
        conflict_target: [:recipient_id],
        on_conflict: {:replace, Map.keys(fields) -- [:recipient_id]}
      )
  end

  @doc "在账号锁内消费挑战，换址、过期和重复消费均拒绝。"
  def confirm_verification(recipient, token) when is_binary(token) and byte_size(token) == 43 do
    Repo.transact_result(fn ->
      {email, row} = lock(recipient)
      now = DateTime.utc_now(:second)

      challenge =
        from(c in "email_challenges",
          prefix: "messaging",
          where:
            c.recipient_id == ^recipient and c.token_digest == ^digest(token) and
              c.expires_at > ^now and c.revision == ^settings(email, row).revision
        )

      if row && row.address_fingerprint == digest(email) && Repo.delete_all(challenge) == {1, nil} do
        update_settings(recipient, email, row, false, now)
      else
        {:error, :invalid_challenge}
      end
    end)
  end

  def confirm_verification(_, _), do: {:error, :invalid_challenge}

  @doc "仅已验证地址可启用。旧修订不能覆盖新选择。"
  def set_enabled(recipient, enabled, revision) when is_boolean(enabled) do
    Repo.transact_result(fn ->
      {email, row} = lock(recipient)
      current = settings(email, row)

      cond do
        current.revision != revision -> {:error, :stale_route}
        not current.verified -> {:error, :route_denied}
        current.enabled == enabled -> {:ok, current}
        true -> update_settings(recipient, email, row, enabled, row.verified_at)
      end
    end)
  end

  defp update_settings(recipient, email, row, enabled, verified_at) do
    changes = %{
      enabled: enabled,
      verified_at: verified_at,
      updated_at: DateTime.utc_now(:second),
      address_revision: row.address_revision + 1,
      channel_generation: row.channel_generation + 1
    }

    query =
      from(p in "email_route_proofs", prefix: "messaging", where: p.recipient_id == ^recipient)

    {1, nil} = Repo.update_all(query, set: Map.to_list(changes))
    {:ok, settings(email, Map.merge(row, changes))}
  end

  @doc "仅在隔离提交事务内取得已验证地址，用后立即丢弃。"
  def destination_in_transaction(recipient) do
    if Repo.in_transaction?() do
      {email, row} = lock(recipient)
      if settings(email, row).enabled, do: {:ok, email}, else: {:error, :route_denied}
    else
      {:error, :transaction_required}
    end
  end

  @doc "在同一事务中先锁账号，再锁地址证明。缺失、撤销、换址或关闭均拒绝。"
  def current_in_transaction(recipient) do
    if Repo.in_transaction?() do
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

  @doc "批量锁定原账号及地址证明，统一按收件人顺序复核。"
  def generations_in_transaction(recipients)
      when is_list(recipients) and length(recipients) <= 500 do
    if Repo.in_transaction?() do
      emails =
        Repo.all(
          from(u in User,
            where: u.id in ^recipients,
            order_by: u.id,
            lock: "FOR NO KEY UPDATE",
            select: {u.id, u.email}
          )
        )
        |> Map.new()

      rows =
        Repo.all(
          from(p in "email_route_proofs",
            prefix: "messaging",
            where: p.recipient_id in ^recipients,
            order_by: p.recipient_id,
            lock: "FOR UPDATE",
            select:
              {p.recipient_id, p.address_fingerprint, p.verified_at, p.enabled,
               p.channel_generation}
          )
        )

      generations =
        for {recipient, fingerprint, %DateTime{}, true, generation} <- rows,
            is_binary(emails[recipient]) and emails[recipient] != "" and
              digest(emails[recipient]) == fingerprint,
            into: %{},
            do: {recipient, generation}

      {:ok, generations}
    else
      {:error, :transaction_required}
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
        on: i.delivery_id == d.id and i.attempt_id == ^id,
        join: r in "notice_reasons",
        prefix: "messaging",
        on: r.notice_id == d.notice_id,
        where: d.id in ^ids and r.role_state == "proven",
        where:
          i.reason == r.type or (i.reason == "interaction" and r.type in ["reply", "comment"]),
        where: r.authorization_state == "allowed" and is_nil(r.revoked_at),
        where: r.email_generation == ^channel_generation,
        order_by: [d.id, r.id],
        lock: fragment("FOR NO KEY UPDATE OF ?", r),
        select: {d.id, r.instance_ref, r.source_revision}
      )
    )
    |> Enum.uniq_by(&elem(&1, 0))
  end

  defp digest(value), do: :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
end
