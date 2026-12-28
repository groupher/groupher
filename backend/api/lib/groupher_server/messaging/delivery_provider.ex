defmodule GroupherServer.Messaging.DeliveryProvider do
  @moduledoc """
  MSG5.a 隔离供应商替身。独立账本仅用于故障注入，生命周期由测试调用方持有。
  原请求只在同步内存调用中使用，账本不保留正文、地址或任意错误。

      frozen delivery -> isolated ledger -> callback or lookup -> original attempt
  """

  alias GroupherServer.Messaging
  alias Messaging.DeliveryStore

  @doc "建立隔离账本。测试进程可跨应用重启或回档保留同一账本。"
  def start_link do
    Agent.start_link(fn -> empty(nil) end)
  end

  @doc "文件账本以独占目录约束单写者。正常关闭须使用 close/1。"
  def start_link(mode, path) when mode in [:new, :restore] and is_binary(path) do
    path = Path.expand(path)

    case File.mkdir(path <> ".lock") do
      :ok -> start_locked(mode, path)
      {:error, :eexist} -> {:error, :ledger_busy}
      {:error, _} -> {:error, :ledger_unavailable}
    end
  end

  defp start_locked(mode, path) do
    {:ok, ledger} = start_link()

    case Agent.get_and_update(ledger, fn state ->
           case open_ledger(mode, path) do
             {:ok, snapshot} -> {:opened, snapshot}
             {:error, reason} -> {{:error, reason}, state}
           end
         end) do
      :opened ->
        {:ok, ledger}

      {:error, reason} ->
        Agent.stop(ledger)
        File.rmdir!(path <> ".lock")
        {:error, reason}
    end
  end

  @doc "停止新操作，等待在途调用结束后同步并关闭文件。异常退出保留标记。"
  def close(ledger) do
    ref = make_ref()
    caller = self()

    with {:ok, path} <- begin_close(ledger, caller, ref) do
      receive do
        {^ref, :drained} -> finish_close(ledger, path)
      end
    end
  end

  defp begin_close(ledger, caller, ref) do
    Agent.get_and_update(ledger, fn
      %{closing: nil, storage: path} = state when is_binary(path) ->
        next = %{state | closing: {caller, ref}}
        notify_drained(next)
        {{:ok, path}, next}

      state ->
        {{:error, :ledger_closed}, state}
    end)
  end

  defp finish_close(ledger, path) do
    result =
      Agent.get(ledger, fn
        %{failed: true} -> {:error, :ledger_unavailable}
        _ -> sync_and_close(path)
      end)

    Agent.stop(ledger)
    if result == {:ok, :closed}, do: File.rmdir!(path <> ".lock")
    result
  end

  defp sync_and_close(path) do
    with true <- :dets.sync(table(path)) == :ok,
         true <- :dets.close(table(path)) == :ok do
      {:ok, :closed}
    else
      _ -> {:error, :ledger_unavailable}
    end
  rescue
    ArgumentError -> {:error, :ledger_unavailable}
  end

  defp notify_drained(%{active: 0, closing: {caller, ref}}), do: send(caller, {ref, :drained})
  defp notify_drained(_), do: nil

  defp with_ledger(ledger, fun) do
    with {:ok, :admitted} <- admit(ledger) do
      try do
        fun.()
      after
        Agent.update(ledger, fn state ->
          next = %{state | active: state.active - 1}
          notify_drained(next)
          next
        end)
      end
    end
  end

  defp admit(ledger) do
    Agent.get_and_update(ledger, fn
      %{closing: nil, failed: false} = state ->
        {{:ok, :admitted}, %{state | active: state.active + 1}}

      state ->
        {{:error, :ledger_closed}, state}
    end)
  catch
    :exit, {reason, _} when reason in [:noproc, :normal] -> {:error, :ledger_closed}
  end

  defp empty(storage) do
    %{
      requests: %{},
      request_keys: MapSet.new(),
      items: %{},
      events: %{},
      calls: 0,
      accepted: 0,
      recovery: nil,
      storage: storage,
      active: 0,
      closing: nil,
      failed: false
    }
  end

  defp open_ledger(mode, path) do
    with true <- File.exists?(path) == (mode == :restore),
         {:ok, table} <-
           :dets.open_file(table(path), file: String.to_charlist(path), repair: false) do
      case load_snapshot(mode, path, :dets.lookup(table, :ledger)) do
        {:ok, state} ->
          {:ok, state}

        {:error, reason} ->
          :dets.close(table)
          {:error, reason}
      end
    else
      _ -> {:error, :ledger_unavailable}
    end
  rescue
    ArgumentError -> {:error, :ledger_unavailable}
  end

  defp table(path), do: {__MODULE__, path}

  defp load_snapshot(:new, path, []), do: persist(empty(path))

  defp load_snapshot(:restore, path, [
         {:ledger, %{storage: path, request_keys: %MapSet{}} = state, digest}
       ]) do
    if checksum(state) == digest do
      {:ok, Map.merge(state, %{active: 0, closing: nil, failed: false})}
    else
      {:error, :ledger_unavailable}
    end
  end

  defp load_snapshot(_, _, _), do: {:error, :ledger_unavailable}

  defp checksum(state), do: :crypto.hash(:sha256, :erlang.term_to_binary(state, [:deterministic]))

  defp persist(%{storage: nil} = state), do: {:ok, state}

  defp persist(%{storage: path} = state) when is_binary(path) do
    snapshot = Map.drop(state, [:active, :closing, :failed])

    with true <- :dets.insert(table(path), {:ledger, snapshot, checksum(snapshot)}) == :ok,
         true <- :dets.sync(table(path)) == :ok do
      {:ok, state}
    else
      _ -> {:error, :ledger_unavailable}
    end
  rescue
    ArgumentError -> {:error, :ledger_unavailable}
  end

  defp update(ledger, fun) do
    Agent.get_and_update(ledger, fn
      %{failed: true} = state ->
        {{:error, :ledger_unavailable}, state}

      state ->
        {result, updated} = fun.(state)

        case persist(updated) do
          {:ok, saved} -> {result, saved}
          {:error, reason} -> {{:error, reason}, %{state | failed: true}}
        end
    end)
  end

  @doc "调度必须使用可跨进程恢复的文件账本。"
  def persistent(ledger) do
    with_ledger(ledger, fn ->
      Agent.get(ledger, fn
        %{storage: path, failed: false} when is_binary(path) -> {:ok, :persistent}
        _ -> {:error, :ledger_unavailable}
      end)
    end)
  end

  @doc "回档前启用隔离，仅允许独立证据覆盖的健康业务身份。空集合禁止所有提交。"
  def isolate(ledger, healthy_keys) when is_list(healthy_keys) do
    with_ledger(ledger, fn ->
      update(ledger, &{{:ok, :isolated}, %{&1 | recovery: MapSet.new(healthy_keys)}})
    end)
  end

  @doc "仅提交一次。调用和本地确认分离，允许先处理回调，或丢失响应。"
  def submit(ledger, identity, current, reply)
      when reply in [:accept, :disconnect, :unknown, :permanent_rejection, :credentials_expired] do
    with_ledger(ledger, fn -> submit_locked(ledger, identity, current, reply) end)
  end

  def submit(_, _, _, _), do: {:error, :unsupported_result}

  @doc "使用原地址证明复核后的隔离提交，响应丢失时只允许按原键对账。"
  def submit_verified(
        ledger,
        recipient,
        {:email, account, _, _} = identity,
        current,
        reply,
        %{ledger: ledger, account: account} = config
      )
      when reply in [:accept, :disconnect, :unknown, :permanent_rejection, :credentials_expired] do
    with_ledger(ledger, fn ->
      with {:ok, ^config} <- Messaging.DeliveryRoute.isolated_provider(),
           {:ok, proof} <- DeliveryStore.proof(identity),
           {:ok, :ready} <- check_available(ledger, proof) do
        case DeliveryStore.invoke_verified(recipient, identity, current, fn message ->
               with {:ok, address} <-
                      Messaging.DeliveryRoute.destination_in_transaction(recipient),
                    {:ok, response} <- record(ledger, proof, reply) do
                 if reply in [:accept, :disconnect] do
                   send(config.sink, {:email_delivery, address, message})
                 end

                 {:ok, response}
               end
             end) do
          {:ok, result} -> result
          error -> error
        end
      else
        {:error, _} = error -> error
        _ -> {:error, :provider_unavailable}
      end
    end)
  end

  defp submit_locked(ledger, identity, current, reply) do
    with {:ok, proof} <- DeliveryStore.proof(identity),
         {:ok, :ready} <- check_available(ledger, proof) do
      case DeliveryStore.invoke(identity, current, fn _message -> record(ledger, proof, reply) end) do
        {:ok, result} -> result
        error -> error
      end
    end
  end

  defp check_available(ledger, proof) do
    Agent.get(ledger, fn
      %{failed: true} ->
        {:error, :ledger_unavailable}

      state ->
        if blocked?(state, proof) do
          {:error, :reconcile_only}
        else
          {:ok, :ready}
        end
    end)
  end

  defp blocked?(state, proof) do
    (state.recovery != nil and not MapSet.subset?(MapSet.new(proof.keys), state.recovery)) or
      MapSet.member?(state.request_keys, request_key(proof.identity)) or
      Enum.any?(proof.keys, &Map.has_key?(state.items, &1))
  end

  defp request_key({:email, account, key, _generation}), do: {account, key}

  defp record(ledger, proof, reply) do
    update(ledger, fn state ->
      if blocked?(state, proof) do
        {{:error, :reconcile_only}, state}
      else
        {response, result} = outcome(reply, state.calls + 1)
        entries = Enum.reduce(proof.keys, state.items, &Map.put(&2, &1, proof.identity))
        request = %{keys: proof.keys, result: result, response: response, bounced: false}
        count = if match?({:accepted, _}, result), do: 1, else: 0

        next = %{
          state
          | requests: Map.put(state.requests, proof.identity, request),
            request_keys: MapSet.put(state.request_keys, request_key(proof.identity)),
            items: entries,
            calls: state.calls + 1,
            accepted: state.accepted + count
        }

        {{:ok, response}, next}
      end
    end)
  end

  defp outcome(:accept, number) do
    accepted = {:accepted, "receipt-#{number}"}
    {accepted, accepted}
  end

  defp outcome(:disconnect, number), do: {:response_lost, {:accepted, "receipt-#{number}"}}
  defp outcome(:unknown, _), do: {:response_lost, :not_found}
  defp outcome(failure, _), do: {failure, :not_found}

  @doc "同步响应只接受本账本实际返回的值，未知结果不释放归属。"
  def response(ledger, identity, response) do
    with_ledger(ledger, fn -> response_locked(ledger, identity, response) end)
  end

  defp response_locked(ledger, identity, response) do
    with {:ok, request} <- request(ledger, identity),
         true <- response == request.response do
      DeliveryStore.observe({identity, response})
    else
      false -> {:error, :response_mismatch}
      error -> error
    end
  end

  @doc "按原账户、键、代次和稳定业务身份对账。缺少原尝试时保持隔离。"
  def reconcile(ledger, identity) do
    with_ledger(ledger, fn -> reconcile_locked(ledger, identity) end)
  end

  defp reconcile_locked(ledger, identity) do
    with {:ok, request} <- request(ledger, identity) do
      DeliveryStore.observe({identity, request.result})
    end
  end

  defp request(ledger, identity) do
    with {:ok, proof} <- DeliveryStore.proof(identity) do
      Agent.get(ledger, fn state ->
        case state.requests[identity] do
          %{keys: keys} = request when keys == proof.keys -> {:ok, request}
          _ -> {:error, :reconcile_only}
        end
      end)
    end
  end

  @doc "回档后按稳定身份只读核查原归属，缺证或跨包必须人工核对。"
  def recovery(ledger, identity) do
    with_ledger(ledger, fn -> recovery_locked(ledger, identity) end)
  end

  defp recovery_locked(ledger, identity) do
    with {:ok, proof} <- DeliveryStore.proof(identity) do
      Agent.get(ledger, &recover(&1, proof.keys))
    end
  end

  defp recover(state, keys) do
    case Enum.uniq(Enum.map(keys, &state.items[&1])) do
      [nil] ->
        {:error, :missing_evidence}

      [original] ->
        case state.requests[original] do
          %{keys: ^keys, result: result} -> {:ok, %{original: original, result: result}}
          _ -> {:error, :reconcile_only}
        end

      _ ->
        {:error, :reconcile_only}
    end
  end

  @doc "仅替身签发的事件可进入回调处理，令牌为进程内引用。"
  def issue(ledger, {:email, account, _, _} = identity, event_id, type)
      when is_binary(event_id) and byte_size(event_id) in 1..128 and
             type in [:accepted, :failed, :bounced] do
    with_ledger(ledger, fn -> issue_locked(ledger, identity, account, event_id, type) end)
  end

  def issue(_, _, _, _), do: {:error, :event_mismatch}

  defp issue_locked(ledger, identity, account, event_id, type) do
    update(ledger, fn state ->
      key = {account, event_id}

      case {state.events[key], state.requests[identity]} do
        {nil, %{result: {:accepted, _}}} ->
          event = %{identity: identity, event_id: event_id, type: type, source: make_ref()}
          {{:ok, event}, put_in(state.events[key], event)}

        {%{identity: ^identity, type: ^type} = event, _} ->
          {{:ok, event}, state}

        _ ->
          {{:error, :event_mismatch}, state}
      end
    end)
  end

  @doc "按账户和事件去重。退信独立记录，不重开已受理项目。"
  def callback(ledger, %{identity: {:email, account, _, _} = identity, event_id: id} = event) do
    with_ledger(ledger, fn -> callback_locked(ledger, identity, account, id, event) end)
  end

  def callback(_, _), do: {:error, :event_mismatch}

  defp callback_locked(ledger, identity, account, id, event) do
    with true <- Agent.get(ledger, &(&1.events[{account, id}] == event)),
         {:ok, request} <- request(ledger, identity) do
      apply_event(ledger, identity, event.type, request)
    else
      false -> {:error, :event_mismatch}
      error -> error
    end
  end

  defp apply_event(_, identity, :accepted, request) do
    DeliveryStore.observe({identity, request.result})
  end

  defp apply_event(_, identity, :failed, _), do: DeliveryStore.observe({identity, :response_lost})

  defp apply_event(ledger, identity, :bounced, request) do
    with {:ok, attempt} <- DeliveryStore.observe({identity, request.result}) do
      update(ledger, &{{:ok, attempt}, put_in(&1.requests[identity].bounced, true)})
    end
  end
end
