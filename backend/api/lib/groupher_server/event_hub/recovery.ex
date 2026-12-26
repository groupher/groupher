defmodule GroupherServer.EventHub.Recovery do
  @moduledoc """
  受控人工恢复。按原工作及失败代次锁定，原子保存凭据和唤醒。

      权限重验 -> 锁定失败对象 -> 核对恢复资格 -> 审计、重置、唤醒
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Jobs, Repo}
  alias EventHub.{Authority, Model}

  @max_generation 9_223_372_036_854_775_807
  @frozen ~w(unknown_outcome external_unknown delivery_unknown permanent_rejection)

  @doc "仅对已授权的失败对象及指定代次恢复一次。"
  def retry(request) do
    with {:ok, owner} <- Authority.owner(),
         {:ok, request} <- validate(request),
         {:ok, :authorized} <- owner.authorize(:retry, request, nil) do
      Repo.transact_result(fn ->
        with {:ok, row} <- lock(request),
             {:ok, :authorized} <- owner.authorize(:retry, request, row),
             {:ok, :current} <- generation(row, request) do
          recover(owner, row, request)
        else
          {:error, _} = error -> error
          _ -> {:error, :unauthorized}
        end
      end)
    end
  end

  defp validate(
         %{
           work_type: type,
           work_id: id,
           operation_ref: operation,
           failure_generation: generation,
           actor_type: actor_type,
           actor_ref: actor,
           reason_code: reason
         } = request
       )
       when type in [:event, :work_item, :progress] and actor_type in [:platform, :owner] and
              is_integer(generation) and generation in 1..@max_generation and
              is_binary(actor) and byte_size(actor) in 1..128 and is_binary(reason) and
              byte_size(reason) in 1..128 and map_size(request) == 7 do
    if valid_id?(id) and valid_id?(operation) and String.valid?(actor) and
         String.trim(actor) != "" and
         Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, reason) do
      {:ok, request}
    else
      {:error, :invalid_recovery}
    end
  end

  defp validate(_), do: {:error, :invalid_recovery}

  defp valid_id?(id) when is_binary(id) and byte_size(id) == 36 do
    Ecto.UUID.cast(id) == {:ok, id}
  end

  defp valid_id?(_), do: false

  defp lock(%{work_type: :work_item, work_id: id}) do
    source = from(w in Model.WorkItem, where: w.id == ^id, select: w.event_id)

    case Repo.one(
           from(e in Model.Event,
             where: e.id in subquery(source),
             select: e.id,
             lock: "FOR UPDATE"
           )
         ) do
      nil ->
        {:error, :unknown_work}

      event_id ->
        lock_row(from(w in Model.WorkItem, where: w.id == ^id and w.event_id == ^event_id))
    end
  end

  defp lock(%{work_type: :event, work_id: id}) do
    lock_row(from(e in Model.Event, where: e.id == ^id))
  end

  defp lock(%{work_type: :progress, work_id: id}) do
    lock_row(from(p in Model.Progress, where: p.id == ^id))
  end

  defp lock_row(query) do
    case Repo.one(from(w in query, lock: "FOR UPDATE")) do
      nil -> {:error, :unknown_work}
      row -> {:ok, row}
    end
  end

  defp generation(row, request) do
    if row.failure_generation == request.failure_generation do
      {:ok, :current}
    else
      {:error, :stale_generation}
    end
  end

  defp recover(owner, row, request) do
    case existing(request) do
      {:ok, :new} -> requeue(owner, row, request)
      result -> result
    end
  end

  defp existing(request) do
    records =
      Repo.all(
        from(r in Model.Recovery,
          where:
            r.operation_ref == ^request.operation_ref or
              (r.work_type == ^request.work_type and r.work_id == ^request.work_id and
                 r.failure_generation == ^request.failure_generation),
          limit: 2
        )
      )

    case records do
      [] ->
        {:ok, :new}

      [record] ->
        cond do
          Map.take(record, Map.keys(request)) == request ->
            {:ok, %{outcome: :already_recovered, receipt_id: record.id}}

          record.operation_ref == request.operation_ref ->
            {:error, :operation_conflict}

          true ->
            {:error, :generation_recovered}
        end

      _ ->
        {:error, :operation_conflict}
    end
  end

  defp requeue(owner, row, request) do
    with {:ok, :failed} <- eligible(row),
         {:ok, :current} <- owner.recoverable(request, row),
         {:ok, receipt} <- record(row, request),
         {:ok, _} <- reset(row),
         {:ok, _} <- Jobs.event_hub_wake(request.operation_ref) do
      {:ok, %{outcome: :requeued, receipt_id: receipt}}
    else
      {:error, _} = error -> error
      _ -> {:error, :recovery_denied}
    end
  end

  defp eligible(%Model.Event{dispatch_status: :failed} = row), do: eligible_failure(row)
  defp eligible(%{status: :failed, lease_until: nil} = row), do: eligible_failure(row)
  defp eligible(_), do: {:error, :not_failed}

  defp eligible_failure(%{last_error_code: error}) when error in @frozen, do: {:error, :frozen}

  defp eligible_failure(row) do
    model = row.__struct__

    query =
      from(w in model, where: w.id == ^row.id and w.available_at <= fragment("clock_timestamp()"))

    if Repo.exists?(query), do: {:ok, :failed}, else: {:error, :not_due}
  end

  defp record(row, request) do
    data =
      Map.merge(request, %{
        id: Ecto.UUID.generate(),
        inserted_at: DateTime.utc_now(:second),
        previous_attempts: row.attempts,
        previous_error_code: row.last_error_code,
        previous_claim_generation: Map.get(row, :claim_generation),
        listener_key: Map.get(row, :listener_key)
      })

    case Repo.insert_all(Model.Recovery, [data], on_conflict: :nothing) do
      {1, _} -> {:ok, data.id}
      {0, _} -> {:error, :operation_conflict}
    end
  end

  defp reset(row) do
    now = DateTime.utc_now(:second)
    status = if is_struct(row, Model.Event), do: :dispatch_status, else: :status
    changes = %{attempts: 0, available_at: now, updated_at: now, last_error_code: nil}
    Repo.update(Ecto.Changeset.change(row, Map.put(changes, status, :pending)))
  end
end
