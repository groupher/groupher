defmodule GroupherServer.EventHub.Persist do
  @moduledoc """
  在调用方事实事务中登记已校验的事件和待派发意图。

      Registry -> 领域校验 -> 唯一插入 -> 首次事实
  """

  import Ecto.Query
  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Event, Meta, Payload, Registry}
  alias EventHub.Model

  @doc "返回首次事实。失败必须由事务 owner 传播并回滚。"
  def persist(registry, type, version, payload, meta) do
    with true <- Repo.in_transaction?(),
         {:ok, contract} <- Registry.event(registry, type, version),
         {:ok, routes} <- Registry.routes(registry, contract),
         {:ok, policy} <- policy(contract),
         {:ok, meta} <- validate_meta(meta, policy),
         {:ok, data} <- encode(contract, payload),
         {:ok, key} <- business_key(contract, payload),
         {:ok, :current} <- EventHub.Retention.admit(contract, key, meta) do
      insert(contract, key, data, meta, routes)
    else
      false -> {:error, :transaction_required}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "按事件 UUID 读取已登记的原事实，并按调用方预期类型校验。"
  def source_event(registry, id, type, version) do
    with {:ok, id} <- uuid(id),
         {:ok, contract} <- Registry.event(registry, type, version),
         %{type: stored_type, payload_version: ^version} = record <- Repo.get(Model.Event, id),
         true <- stored_type == Atom.to_string(contract.type) do
      runtime_event(contract, record)
    else
      _ -> {:error, :unknown_event}
    end
  end

  defp policy(%{persistence: nil}), do: {:error, :missing_persistence_policy}
  defp policy(%{persistence: policy}), do: {:ok, policy}

  defp validate_meta(%Meta{} = meta, policy) do
    with true <- is_nil(meta.event_id) and is_nil(meta.type) and is_nil(meta.payload_version),
         {:ok, occurred_at} <- normalize_time(meta.occurred_at),
         true <- valid_suboperation?(meta.suboperation_ref, policy.require_suboperation),
         {:ok, operation} <- uuid(meta.operation_ref),
         {:ok, parent} <- parent_id(meta.causation_id) do
      {:ok, %{meta | operation_ref: operation, causation_id: parent, occurred_at: occurred_at}}
    else
      _ -> {:error, :invalid_meta}
    end
  end

  defp validate_meta(_, _), do: {:error, :invalid_meta}

  defp normalize_time(
         %DateTime{
           calendar: Calendar.ISO,
           time_zone: "Etc/UTC",
           utc_offset: 0,
           std_offset: 0,
           microsecond: {0, precision}
         } = time
       )
       when precision in 0..6 do
    with {:ok, date} <- Date.new(time.year, time.month, time.day),
         {:ok, clock} <- Time.new(time.hour, time.minute, time.second) do
      DateTime.new(date, clock, "Etc/UTC")
    end
  end

  defp normalize_time(_), do: {:error, :invalid_time}

  defp uuid(value) when is_binary(value) and byte_size(value) == 36 do
    Ecto.UUID.cast(value)
  end

  defp uuid(_), do: {:error, :invalid_uuid}
  defp parent_id(nil), do: {:ok, nil}
  defp parent_id(value), do: uuid(value)

  defp valid_suboperation?(nil, required), do: not required

  defp valid_suboperation?(value, _) when is_binary(value) do
    byte_size(value) in 1..512 and String.valid?(value) and String.trim(value) != "" and
      not String.contains?(value, <<0>>)
  end

  defp valid_suboperation?(_, _), do: false

  defp encode(contract, payload) when is_map(payload) do
    fields = contract.required ++ contract.optional

    with true <- map_size(payload) <= length(fields),
         true <- Map.keys(payload) -- fields == [],
         data = Map.new(payload, fn {name, value} -> {Atom.to_string(name), value} end),
         {:ok, ^payload} <- decode(contract, data) do
      {:ok, data}
    else
      _ -> {:error, :invalid_payload}
    end
  end

  defp encode(_, _), do: {:error, :invalid_payload}

  defp decode(contract, data) do
    validator = fn payload ->
      Registry.validate(contract, payload)
    end

    Payload.decode_fields(contract, data, validator)
  end

  defp business_key(contract, payload) do
    dimensions = Enum.map(contract.persistence.identity, &Map.fetch!(payload, &1))

    with true <- valid_dimensions?(contract, dimensions),
         key = Jason.encode!(dimensions),
         true <- byte_size(key) <= 1024 do
      {:ok, key}
    else
      false -> {:error, :invalid_business_key}
    end
  end

  # 分析没有计划或单元，两个固定占位值仍属于五字段身份。领域验证器已核对阶段。
  defp valid_dimensions?(
         %{type: :doc_import_requested, module: GroupherServer.CMS.Import.Dispatch},
         [job, "analyze", attempt, 0, ""]
       ) do
    valid_dimension?(job) and valid_dimension?(attempt)
  end

  defp valid_dimensions?(_, dimensions), do: Enum.all?(dimensions, &valid_dimension?/1)

  defp valid_dimension?(n) when is_integer(n), do: n > 0
  defp valid_dimension?(s) when is_binary(s), do: String.trim(s) != ""
  defp valid_dimension?(_), do: false

  @doc "同一合同内按输入顺序返回首次事实，调用方必须传播失败并回滚。"
  def batch_persist(registry, type, version, rows) when is_list(rows) do
    with true <- Repo.in_transaction?(),
         {:ok, contract} <- Registry.event(registry, type, version),
         {:ok, routes} <- Registry.routes(registry, contract),
         {:ok, policy} <- policy(contract),
         {:ok, inputs} <- batch_prepare(rows, contract, routes, policy) do
      batch_insert(contract, inputs)
    else
      false -> {:error, :transaction_required}
      {:error, reason} -> {:error, reason}
    end
  end

  def batch_persist(_, _, _, _), do: {:error, :invalid_payload}

  defp batch_prepare(rows, contract, routes, policy) do
    now = DateTime.utc_now(:second)

    result =
      Enum.reduce_while(rows, {:ok, []}, fn
        {payload, meta}, {:ok, acc} ->
          with {:ok, meta} <- validate_meta(meta, policy),
               {:ok, data} <- encode(contract, payload),
               {:ok, key} <- business_key(contract, payload),
               {:ok, :current} <- EventHub.Retention.admit(contract, key, meta) do
            {:cont, {:ok, [attributes(contract, key, data, meta, routes, now) | acc]}}
          else
            {:error, reason} -> {:halt, {:error, reason}}
          end

        _, _ ->
          {:halt, {:error, :invalid_payload}}
      end)

    case result do
      {:ok, inputs} -> {:ok, Enum.reverse(inputs)}
      error -> error
    end
  end

  defp batch_insert(_, []), do: {:ok, []}

  defp batch_insert(contract, inputs) do
    unique = inputs |> Enum.uniq_by(& &1.business_key) |> Enum.sort_by(& &1.business_key)
    type = Atom.to_string(contract.type)
    keys = Enum.map(unique, & &1.business_key)

    {count, inserted} =
      Repo.insert_all(Model.Event, unique,
        conflict_target: [:type, :business_key],
        on_conflict: :nothing,
        returning: true
      )

    digests = Enum.map(keys, &:crypto.hash(:sha256, &1))

    if Repo.exists?(
         from(r in Model.Retirement, where: r.event_type == ^type and r.key_digest in ^digests)
       ) do
      Repo.rollback(:expired_fact)
    end

    records =
      if count == length(unique) do
        inserted
      else
        Repo.all(from(e in Model.Event, where: e.type == ^type and e.business_key in ^keys))
      end
      |> Map.new(&{&1.business_key, &1})

    result =
      Enum.reduce_while(inputs, {:ok, []}, fn attrs, {:ok, acc} ->
        case records[attrs.business_key] do
          nil ->
            {:halt, {:error, :event_unavailable}}

          record ->
            case compare_existing(contract, attrs, record) do
              {:ok, event} -> {:cont, {:ok, [event | acc]}}
              error -> {:halt, error}
            end
        end
      end)

    case result do
      {:ok, events} ->
        Enum.each(inserted, fn event -> EventHub.Publication.inserted(event.operation_ref) end)
        {:ok, Enum.reverse(events)}

      error ->
        error
    end
  end

  defp attributes(contract, key, data, meta, routes, now) do
    %{
      id: Ecto.UUID.generate(),
      type: Atom.to_string(contract.type),
      business_key: key,
      payload_version: contract.version,
      payload: data,
      expected_routes: routes,
      operation_ref: meta.operation_ref,
      suboperation_ref: meta.suboperation_ref,
      causation_id: meta.causation_id,
      occurred_at: meta.occurred_at,
      available_at: now,
      inserted_at: now,
      updated_at: now
    }
  end

  defp insert(contract, key, data, meta, routes) do
    attrs = attributes(contract, key, data, meta, routes, DateTime.utc_now(:second))

    case Repo.insert_all(Model.Event, [attrs],
           conflict_target: [:type, :business_key],
           on_conflict: :nothing,
           returning: true
         ) do
      {1, [record]} ->
        if EventHub.Retention.retired?(attrs.type, key), do: Repo.rollback(:expired_fact)

        with {:ok, event} <- runtime_event(contract, record) do
          EventHub.Publication.inserted(meta.operation_ref)
          {:ok, event}
        end

      {0, []} ->
        existing(contract, attrs)
    end
  end

  defp existing(contract, attrs) do
    case Repo.get_by(Model.Event, type: attrs.type, business_key: attrs.business_key) do
      nil ->
        if EventHub.Retention.retired?(attrs.type, attrs.business_key) do
          {:error, :expired_fact}
        else
          {:error, :event_unavailable}
        end

      record ->
        compare_existing(contract, attrs, record)
    end
  end

  defp compare_existing(contract, attrs, record) do
    fields =
      Enum.map(
        contract.persistence.identity ++ contract.persistence.compare,
        &Atom.to_string/1
      )

    same_fact =
      record.payload_version == attrs.payload_version and
        record.occurred_at == attrs.occurred_at and
        record.suboperation_ref == attrs.suboperation_ref and
        record.causation_id == attrs.causation_id and
        Map.take(record.payload, fields) == Map.take(attrs.payload, fields)

    if same_fact do
      runtime_event(contract, record)
    else
      {:error, :event_conflict}
    end
  end

  @doc "按当前合同读回事实，重验身份和字段。"
  def runtime_event(%{persistence: nil}, _record), do: {:error, :missing_persistence_policy}

  def runtime_event(contract, record) do
    with {:ok, payload} <- decode(contract, record.payload),
         {:ok, key} <- business_key(contract, payload),
         true <- key == record.business_key do
      meta = %Meta{
        operation_ref: record.operation_ref,
        suboperation_ref: record.suboperation_ref,
        causation_id: record.causation_id,
        occurred_at: record.occurred_at
      }

      {:ok,
       %Event{
         id: record.id,
         type: contract.type,
         version: record.payload_version,
         payload: payload,
         meta: meta
       }}
    else
      false -> {:error, :invalid_business_key}
      {:error, reason} -> {:error, reason}
    end
  end
end
