defmodule GroupherServer.Messaging.DirectPreferences do
  @moduledoc """
  直接提及的站内渠道证明。来源事务冻结原设置，读取时只接受同一连续启用区间。
  CMS 负责原发生、提及实例及终止，当前资源权限由调用者另行核验。

  业务位置：

      CMS -> DirectPreferences -> Messaging
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, EventHub, Repo}
  alias Accounts.Model.User
  alias CMS.Model.{Mentions.Receipt, PostPublication}

  defmodule Preference do
    @moduledoc """
    本人当前直接提及站内设置。

    业务位置：

        本人设置 -> Preference -> 当前代次
    """
    use Ecto.Schema
    @schema_prefix "messaging"
    @primary_key {:recipient_id, :integer, autogenerate: false}
    schema "direct_preferences" do
      field(:generation, :integer)
      field(:enabled, :boolean)
      field(:operation_ref, Ecto.UUID)
      field(:changed_at, :utc_datetime)
    end
  end

  defmodule Proof do
    @moduledoc """
    原 R 首次确认时的不可变渠道证据。

    业务位置：

        首发事务 -> Proof -> 渠道核验
    """
    use Ecto.Schema
    @schema_prefix "messaging"
    @primary_key false
    schema "direct_mention_proofs" do
      field(:instance_id, Ecto.UUID, primary_key: true)
      field(:scope_ref, :integer, primary_key: true)
      field(:recipient_id, :integer)
      field(:occurrence_ref, Ecto.UUID)
      field(:occurred_at, :utc_datetime)
      field(:private_boundary, :integer)
      field(:private_member_id, :integer)
      field(:generation, :integer)
      field(:enabled, :boolean)
      field(:operation_ref, Ecto.UUID)
    end
  end

  @doc "直接渠道原凭据与可靠传输开关独立。"
  def enabled?, do: EventHub.comment_outbox_ready?()

  @doc "本人设置版本。零表示尚未显式设置，原发生凭据使用首个正代次。"
  def current(%User{id: id}) do
    case Repo.get(Preference, id) do
      nil -> {:ok, %{enabled: true, generation: 0}}
      row -> {:ok, Map.take(row, [:enabled, :generation])}
    end
  end

  # 隐式启用和首次确认启用共享原区间。按收件人固定标识，避免跨账号复用。
  defp default_channel(id) do
    <<ref::binary-size(16), _::binary>> = :crypto.hash(:sha256, "direct-default:#{id}")
    %{recipient_id: id, enabled: true, generation: 1, operation_ref: Ecto.UUID.load!(ref)}
  end

  defp effective(id, nil), do: default_channel(id)
  defp effective(_, row), do: row

  @doc "本人 Gate，锁定现行账户后再读取设置。"
  def authorize_in_transaction(%User{id: id}, {:direct_preferences, id}) do
    with true <- enabled?(),
         {:ok, _} <- lock_recipients([id]) do
      {:ok, id}
    else
      _ -> {:error, :direct_preference_denied}
    end
  end

  def authorize_in_transaction(_, _), do: {:error, :direct_preference_denied}

  @doc "在本人命令锁内按预期代次更新，同值保留原连续区间。"
  def change_in_transaction(id, params, operation_ref) do
    with true <- enabled?(),
         {:ok, _} <- lock_recipients([id]),
         {:ok, row} <- change(Repo.get(Preference, id), id, params, operation_ref),
         {:ok, _} <- recheck_closed(row, operation_ref) do
      {:ok,
       %{
         "recipient_id" => id,
         "generation" => row.generation,
         "enabled" => row.enabled,
         "operation_ref" => row.operation_ref
       }}
    else
      false -> {:error, :direct_preferences_disabled}
      {:error, _} = error -> error
    end
  end

  defp recheck_closed(
         %Preference{
           recipient_id: id,
           enabled: false,
           operation_ref: operation,
           generation: generation
         },
         operation
       ) do
    CMS.direct_comment_preference_closed_in_transaction(id, operation, max(1, generation - 1))
  end

  defp recheck_closed(_, _), do: {:ok, :unchanged}

  defp change(nil, id, %{generation: 0, enabled: enabled}, operation) do
    Repo.insert(%Preference{
      recipient_id: id,
      generation: 1,
      enabled: enabled,
      operation_ref: if(enabled, do: default_channel(id).operation_ref, else: operation),
      changed_at: DateTime.utc_now(:second)
    })
  end

  defp change(
         %Preference{generation: generation, enabled: enabled} = row,
         _,
         %{generation: generation, enabled: enabled},
         _
       ) do
    {:ok, row}
  end

  defp change(
         %Preference{generation: generation} = row,
         _,
         %{generation: generation, enabled: enabled},
         operation
       )
       when generation < 9_223_372_036_854_775_807 do
    row
    |> Ecto.Changeset.change(
      enabled: enabled,
      generation: generation + 1,
      operation_ref: operation,
      changed_at: DateTime.utc_now(:second)
    )
    |> Repo.update()
  end

  defp change(_, _, _, _), do: {:error, :stale_direct_preference}

  @doc "在评论发生事务中按收件人顺序冻结直接角色和提及共同的站内设置。"
  def comment_channels_in_transaction(ids) do
    with true <- enabled?(),
         {:ok, settings} <- lock_recipients(ids) do
      channels =
        Map.new(ids, fn id ->
          row = effective(id, settings[id])

          proof = %{
            generation: row.generation,
            enabled: row.enabled,
            preference_ref: row.operation_ref
          }

          {id, proof}
        end)

      {:ok, channels}
    else
      false -> {:error, :direct_preferences_disabled}
      {:error, _} = error -> error
    end
  end

  @doc "按原定向事件的偏好凭据复核连续启用状态。"
  def comment_channel_in_transaction(data) do
    id = data.recipient_id

    with true <- enabled?(),
         {:ok, settings} <- lock_recipients([id]),
         {:ok, original} <- original_channel(data),
         {:ok, current} <- preference_for(id, effective(id, settings[id])) do
      evaluate_channel(original, current)
    else
      false -> {:error, :direct_preferences_disabled}
      {:error, _} = error -> error
    end
  end

  @doc "批量核对同一收件人的原偏好凭据，关闭不撤销已经确认的历史。"
  def comment_history_in_transaction(recipient, sources) when length(sources) <= 500 do
    with true <- enabled?(),
         {:ok, settings} <- lock_recipients([recipient]),
         {:ok, current} <- preference_for(recipient, effective(recipient, settings[recipient])) do
      Enum.reduce_while(sources, {:ok, :verified}, fn data, result ->
        with true <- data.recipient_id == recipient,
             {:ok, %{enabled: true} = original} <- original_channel(data),
             {:ok, decision} <- evaluate_channel(original, current),
             true <- decision != :pending do
          {:cont, result}
        else
          _ -> {:halt, {:error, :inconsistent_direct_preference}}
        end
      end)
    else
      _ -> {:error, :direct_preferences_disabled}
    end
  end

  defp original_channel(%{
         recipient_id: id,
         generation: generation,
         enabled: enabled,
         preference_ref: ref
       }) do
    preference_for(id, %{
      recipient_id: id,
      generation: generation,
      enabled: enabled,
      operation_ref: ref
    })
  end

  defp original_channel(data) do
    case Map.take(data, [:generation, :enabled, :preference_ref]) do
      empty when map_size(empty) == 0 -> {:ok, nil}
      _ -> {:error, :inconsistent_direct_preference}
    end
  end

  @doc "新 P1 的原事务只冻结实际新 R，缺行冻结默认授权。"
  def capture_in_transaction(fact, receipts) do
    if enabled?() and receipts != [] do
      ids = Enum.map(receipts, & &1.recipient_id)

      with {:ok, audience} <-
             CMS.capture_mention_audience(fact.community_id, fact.private_boundary, ids),
           {:ok, preferences} <- lock_recipients(ids),
           {:ok, rows} <- frozen_rows(fact, receipts, preferences, audience) do
        {count, _} = Repo.insert_all(Proof, rows)
        {:ok, count}
      end
    else
      {:ok, 0}
    end
  end

  defp frozen_rows(fact, receipts, preferences, audience) do
    Enum.reduce_while(receipts, {:ok, []}, fn receipt, {:ok, rows} ->
      key = {:mention, receipt.instance_id, receipt.scope_ref}
      current = effective(receipt.recipient_id, preferences[receipt.recipient_id])

      with {:ok, proof} <- freeze(fact, receipt, current),
           grant = Map.fetch!(audience, receipt.recipient_id),
           {:ok, _} <- freeze_email(receipt.recipient_id, key, grant) do
        row =
          proof.identity
          |> Map.put(:occurred_at, receipt.occurred_at)
          |> Map.merge(proof.original || %{})
          |> Map.merge(grant)

        {:cont, {:ok, [row | rows]}}
      else
        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp freeze_email(_, _, %{private_boundary: boundary, private_member_id: nil})
       when is_integer(boundary) do
    {:ok, :denied}
  end

  defp freeze_email(recipient, key, _) do
    GroupherServer.Messaging.EmailQueue.freeze_in_transaction(recipient, key)
  end

  @doc "批量核验原 P1/R 与当前渠道。待查结果由调用方保留，禁止无界轮询。"
  def evidence_in_transaction(pairs) when is_list(pairs) and length(pairs) <= 500 do
    with true <- enabled?(),
         {:ok, preferences} <- lock_recipients(Enum.map(pairs, fn {_, r} -> r.recipient_id end)) do
      instances = Enum.map(pairs, fn {_, r} -> r.instance_id end)
      scopes = Enum.map(pairs, fn {_, r} -> r.scope_ref end)

      proofs =
        Repo.all(from(p in Proof, where: p.instance_id in ^instances and p.scope_ref in ^scopes))
        |> Map.new(&{{&1.instance_id, &1.scope_ref}, &1})

      receipts =
        Repo.all(
          from(r in Receipt,
            where:
              r.instance_id in ^instances and r.scope_ref in ^scopes and r.scope_type == :binding
          )
        )
        |> Map.new(&{{&1.instance_id, &1.scope_ref}, &1})

      sources =
        Enum.map(pairs, fn {_, receipt} ->
          {receipt.recipient_id, {:mention, receipt.instance_id, receipt.scope_ref}}
        end)

      with {:ok, emails} <- GroupherServer.Messaging.EmailQueue.channels_in_transaction(sources) do
        resolve_pairs(pairs, receipts, proofs, preferences, emails)
      end
    else
      false -> {:error, :direct_preferences_disabled}
      {:error, _} = error -> error
    end
  end

  defp resolve_pairs(pairs, receipts, proofs, preferences, emails) do
    Enum.reduce_while(pairs, {:ok, %{}}, fn {fact, supplied}, {:ok, results} ->
      key = {supplied.instance_id, supplied.scope_ref}

      with %Receipt{} = actual <- receipts[key],
           true <- identity(actual) == identity(supplied) and same_source?(fact, actual),
           {:ok, result} <-
             evaluate_source(fact, actual, proofs[key], preferences[actual.recipient_id], emails) do
        id = {actual.occurrence_ref, actual.scope_ref, actual.instance_id, actual.recipient_id}
        {:cont, {:ok, Map.put(results, id, result)}}
      else
        {:error, _} = error -> {:halt, error}
        _ -> {:halt, {:error, :inconsistent_direct_source}}
      end
    end)
  end

  defp evaluate_source(fact, receipt, proof, current, emails) do
    with {:ok, state} <-
           evaluate(receipt, restore(proof), effective(receipt.recipient_id, current)) do
      cond do
        is_nil(proof) ->
          {:ok, state}

        CMS.verify_mention_audience(fact, proof) != {:ok, :eligible} ->
          {:ok, :terminated}

        true ->
          with_email(receipt, state, emails)
      end
    end
  end

  defp with_email(%Receipt{revoked_at: nil, withdrawn_at: nil} = receipt, state, emails)
       when state != :pending do
    key = {:mention, receipt.instance_id, receipt.scope_ref}

    case Map.fetch(emails, {receipt.recipient_id, key}) do
      {:ok, nil} -> {:ok, state}
      {:ok, email} -> {:ok, {:with_email, state, email}}
      :error -> {:error, :inconsistent_direct_preference}
    end
  end

  defp with_email(_, state, _), do: {:ok, state}

  defp restore(nil), do: nil

  defp restore(row) do
    original = if row.generation, do: Map.take(row, [:generation, :enabled, :operation_ref])
    %{identity: identity(row), original: original}
  end

  defp lock_recipients(ids) do
    if Repo.in_transaction?() do
      ids = Enum.sort(Enum.uniq(ids))

      locked =
        Repo.all(
          from(u in User,
            where: u.id in ^ids,
            order_by: u.id,
            lock: "FOR NO KEY UPDATE",
            select: u.id
          )
        )

      if locked == ids do
        rows = Repo.all(from(p in Preference, where: p.recipient_id in ^ids))
        {:ok, Map.new(rows, &{&1.recipient_id, &1})}
      else
        {:error, :direct_preference_denied}
      end
    else
      {:error, :transaction_required}
    end
  end

  @doc "按已确认的原 P1 与 R 构造冻结值，缺失设置保留未知。"
  def freeze(%PostPublication{} = fact, %Receipt{} = receipt, preference) do
    with true <- same_source?(fact, receipt),
         {:ok, original} <- preference_for(receipt.recipient_id, preference) do
      {:ok, %{identity: identity(receipt), original: original}}
    else
      false -> {:error, :inconsistent_direct_source}
      {:error, _} = error -> error
    end
  end

  @doc "只对原凭据裁决渠道。关闭、代次中断或 R 终止均不可恢复。"
  def evaluate(%Receipt{} = receipt, proof, current) do
    with {:ok, preference} <- preference_for(receipt.recipient_id, current) do
      cond do
        proof && proof.identity != identity(receipt) ->
          {:error, :inconsistent_direct_source}

        receipt.revoked_at || receipt.withdrawn_at ->
          {:ok, :terminated}

        true ->
          evaluate_channel(proof && proof.original, preference)
      end
    end
  end

  defp evaluate_channel(original, preference) do
    cond do
      is_nil(original) ->
        {:ok, :pending}

      not original.enabled ->
        {:ok, :terminated}

      is_nil(preference) ->
        {:ok, :pending}

      preference.generation < original.generation ->
        {:error, :inconsistent_direct_preference}

      not preference.enabled or preference.generation != original.generation ->
        {:ok, :terminated}

      preference.operation_ref != original.operation_ref ->
        {:error, :inconsistent_direct_preference}

      true ->
        {:ok, {:enabled, {original.generation, preference.generation}}}
    end
  end

  defp same_source?(fact, receipt) do
    receipt.scope_type == :binding and receipt.source_type == :post and
      receipt.occurrence_type == :publication and receipt.occurrence_ref == fact.occurrence_ref and
      receipt.scope_ref == fact.scope_ref and receipt.source_ref == fact.target_ref and
      receipt.selection_ref == fact.selection_ref and receipt.occurred_at == fact.occurred_at and
      receipt.recipient_id != fact.author_id
  end

  defp identity(receipt) do
    Map.take(receipt, [:recipient_id, :instance_id, :scope_ref, :occurrence_ref])
  end

  defp preference_for(_, nil), do: {:ok, nil}

  defp preference_for(id, %{
         recipient_id: id,
         enabled: enabled,
         generation: generation,
         operation_ref: operation
       })
       when is_boolean(enabled) and is_integer(generation) and generation > 0 do
    case Ecto.UUID.cast(operation) do
      {:ok, ^operation} ->
        {:ok, %{enabled: enabled, generation: generation, operation_ref: operation}}

      _ ->
        {:error, :inconsistent_direct_preference}
    end
  end

  defp preference_for(_, _), do: {:error, :inconsistent_direct_preference}
end
