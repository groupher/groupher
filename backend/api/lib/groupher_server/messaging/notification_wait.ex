defmodule GroupherServer.Messaging.NotificationWait do
  @moduledoc """
  已知互动发生但站内证据暂缺时保存待查。恢复必须在锁内复核原范围、锚点和授权代次。

      occurrence proof -> pending or suspended work -> verified recovery -> attribution
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Messaging, Repo}
  alias Accounts.Model.User
  alias Messaging.NotificationStore

  @prefix "messaging"
  @max_id 9_223_372_036_854_775_807

  @doc "保存有完整身份的事实级工作。未知角色只留待查，不生成理由或展示。"
  def defer(
        %{
          recipient_id: recipient,
          scope: {scope, ref},
          occurrence: occurrence,
          occurred_at: %DateTime{} = time,
          generation: generation,
          state: state,
          due_at: due,
          expires_at: %DateTime{} = expiry
        } = input
      )
      when recipient in 1..@max_id and generation in 1..@max_id and
             state in [:pending, :suspended] and
             ((scope == :shared and ref == 0) or (scope == :binding and ref in 1..@max_id)) do
    valid_due =
      (state == :suspended and is_nil(due)) or
        (state == :pending and is_struct(due, DateTime) and DateTime.compare(due, expiry) == :lt)

    with true <- valid_due and DateTime.compare(time, expiry) == :lt,
         {:ok, type, instance, target_type, target_ref} <- identity(occurrence, scope, input) do
      locked(recipient, fn now ->
        key = %{
          recipient_id: recipient,
          scope_type: to_string(scope),
          scope_ref: ref,
          occurrence_type: type,
          occurrence_ref: instance
        }

        row = Map.merge(key, %{occurred_at: time, inserted_at: now, updated_at: now})
        Repo.insert_all("notice_facts", [row], prefix: @prefix, on_conflict: :nothing)

        notice =
          Repo.one!(
            from(n in "notice_facts",
              where: ^Map.to_list(key),
              select: %{id: n.id, time: n.occurred_at, withdrawn_at: n.withdrawn_at}
            ),
            prefix: @prefix
          )

        cond do
          not is_nil(notice.withdrawn_at) -> {:ok, :withdrawn}
          DateTime.compare(notice.time, time) != :eq -> {:error, :identity_conflict}
          true -> store_wait(notice.id, key, input, target_type, target_ref, now)
        end
      end)
    else
      _ -> {:error, :invalid_wait}
    end
  end

  def defer(_), do: {:error, :invalid_wait}

  defp identity({:comment, id}, _, _) when id in 1..@max_id do
    {:ok, "comment", to_string(id), "comment", to_string(id)}
  end

  defp identity({type, id}, :binding, %{target_ref: target})
       when type in [:publication, :edit] and is_binary(id) and is_binary(target) do
    if Ecto.UUID.cast(id) == {:ok, id} and Ecto.UUID.cast(target) == {:ok, target} do
      {:ok, to_string(type), id, "article", target}
    end
  end

  defp identity(_, _, _), do: nil

  defp store_wait(id, key, input, target_type, target_ref, now) do
    case lookup(id) do
      nil ->
        if Repo.exists?(
             from(m in "message_members", where: m.notice_id == ^id and m.active and m.visible),
             prefix: @prefix
           ) do
          {:ok, :already_presented}
        else
          attrs =
            Map.merge(Map.take(key, [:recipient_id, :scope_type, :scope_ref]), %{
              notice_id: id,
              channel: "inbox",
              state: to_string(input.state),
              target_type: target_type,
              target_ref: target_ref,
              generation: input.generation,
              due_at: input.due_at,
              expires_at: input.expires_at,
              inserted_at: now,
              updated_at: now
            })

          {1, [%{id: wait_id}]} =
            Repo.insert_all("notice_waits", [attrs], returning: [:id], prefix: @prefix)

          {:ok, wait_id}
        end

      %{state: "isolated"} ->
        {:ok, :isolated}

      existing ->
        if existing.generation == input.generation and existing.target_ref == target_ref and
             DateTime.compare(existing.expires_at, input.expires_at) == :eq do
          {:ok, existing.id}
        else
          {:error, :identity_conflict}
        end
    end
  end

  defp lookup(id) do
    Repo.one(
      from(w in "notice_waits",
        where: w.notice_id == ^id and w.channel == "inbox" and is_nil(w.reason_id),
        select: %{
          id: w.id,
          generation: w.generation,
          target_ref: w.target_ref,
          state: w.state,
          expires_at: w.expires_at
        }
      ),
      prefix: @prefix
    )
  end

  @doc "按原凭据恢复，授权查询在收件人锁内执行。未核准时保留工作。"
  def recover(recipient, wait_id, verify) when is_function(verify, 1) do
    locked(recipient, fn now ->
      query =
        from(w in "notice_waits",
          join: n in "notice_facts",
          on: w.notice_id == n.id,
          where:
            w.id == ^wait_id and w.recipient_id == ^recipient and w.channel == "inbox" and
              is_nil(w.reason_id),
          select: %{
            id: w.id,
            recipient_id: w.recipient_id,
            scope_type: w.scope_type,
            scope_ref: w.scope_ref,
            occurrence_type: n.occurrence_type,
            occurrence_ref: n.occurrence_ref,
            target_ref: w.target_ref,
            occurred_at: n.occurred_at,
            withdrawn_at: n.withdrawn_at,
            generation: w.generation,
            state: w.state,
            expires_at: w.expires_at
          }
        )

      case Repo.one(query, prefix: @prefix) do
        nil ->
          {:error, :unavailable}

        %{state: "isolated"} ->
          {:ok, :isolated}

        %{withdrawn_at: time} when not is_nil(time) ->
          {:ok, :withdrawn}

        work ->
          if DateTime.compare(work.expires_at, now) == :gt do
            resolve(work, verify.(work), now)
          else
            isolate(work, now)
          end
      end
    end)
  end

  defp resolve(work, {:ok, %{generation: generation, event: event}}, now) do
    cond do
      not matches?(work, event) ->
        {:error, :identity_conflict}

      generation != work.generation ->
        isolate(work, now)

      true ->
        {1, _} =
          Repo.delete_all(from(w in "notice_waits", where: w.id == ^work.id), prefix: @prefix)

        NotificationStore.reconcile(event)
    end
  end

  defp resolve(%{state: "pending"}, {:ok, :pending}, _), do: {:ok, :pending}

  defp resolve(work, {:ok, {:pending, %DateTime{} = due}}, now) do
    if DateTime.compare(due, now) == :gt and DateTime.compare(due, work.expires_at) == :lt do
      update_work(work, :pending, due, now)
    else
      {:error, :invalid_wait}
    end
  end

  defp resolve(work, {:ok, :suspended}, now), do: update_work(work, :suspended, nil, now)
  defp resolve(_, _, _), do: {:error, :unavailable}

  defp matches?(%{occurrence_type: "comment"} = work, %{
         recipient_id: recipient,
         scope: {scope, ref},
         source: {:comment, id, _, _, _},
         occurred_at: %DateTime{} = time
       })
       when scope in [:binding, :shared] and is_integer(id) do
    work.recipient_id == recipient and work.scope_type == to_string(scope) and
      work.scope_ref == ref and
      work.occurrence_ref == to_string(id) and DateTime.compare(time, work.occurred_at) == :eq
  end

  defp matches?(%{occurrence_type: occurrence} = work, %{
         recipient_id: recipient,
         scope: {:binding, ref},
         source: {type, id, _},
         target_ref: target,
         occurred_at: %DateTime{} = time
       })
       when type in [:publication, :edit] do
    occurrence == to_string(type) and work.recipient_id == recipient and
      work.scope_type == "binding" and work.scope_ref == ref and
      work.occurrence_ref == id and work.target_ref == target and
      DateTime.compare(time, work.occurred_at) == :eq
  end

  defp matches?(_, _), do: false

  defp isolate(work, now) do
    update_work(work, :isolated, nil, now)
  end

  defp update_work(work, state, due, now) do
    {1, _} =
      Repo.update_all(
        from(w in "notice_waits", where: w.id == ^work.id),
        [set: [state: to_string(state), due_at: due, updated_at: now]],
        prefix: @prefix
      )

    {:ok, state}
  end

  defp locked(recipient, operation) do
    Repo.transact_result(fn ->
      case Repo.one(
             from(u in User, where: u.id == ^recipient, select: u.id, lock: "FOR NO KEY UPDATE")
           ) do
        nil -> {:error, :missing_recipient}
        _ -> operation.(DateTime.utc_now())
      end
    end)
  end
end
