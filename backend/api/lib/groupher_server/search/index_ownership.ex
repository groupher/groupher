defmodule GroupherServer.Search.IndexOwnership do
  @moduledoc """
  搜索接管的持久写权。命令持有共享锁，冻结和交接只持控制行及索引状态锁。

      写权凭据 -> 登记请求 -> 冻结 -> 排空原代 -> 独占投影
  """

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo, Search}
  alias Search.Model.{ExternalAttempt, IndexState, WriterState}
  alias CMS.Interactions.Model.ConsumerProgress
  alias CMS.SearchArtiments.Model.{DeletionDelivery, DocumentKey}

  @logical "artiments"
  @legacy "legacy"

  @doc "显式配置四个身份维度。外部任务号命名空间不含部署环境。"
  def target(%{provider: provider, account: account, environment: environment, index: remote}) do
    if Enum.all?([provider, account, environment, remote], &valid_ref?/1) do
      {:ok,
       %{
         index_name: digest([provider, account, environment, remote]),
         task_namespace: digest([provider, account, remote])
       }}
    else
      {:error, :invalid_search_target}
    end
  end

  def target(_), do: {:error, :invalid_search_target}

  @doc "初始 legacy 行仅用于明确登记原状态。绑定后账号和索引不可替换。"
  def bind(config, operation) do
    with {:ok, target} <- target(config),
         {:ok, ^operation} <- Ecto.UUID.cast(operation) do
      Repo.transact_result(fn ->
        with {:ok, state} <- lock(:exclusive),
             true <-
               state.index_name == @legacy and state.mode == :legacy and state.generation == 1,
             {:ok, :clear} <- attempts_drained(state) do
          write_state(state, Map.merge(target, %{operation_ref: operation}))
        else
          false -> {:error, :writer_already_bound}
          error -> error
        end
      end)
    else
      :error -> {:error, :invalid_operation}
      error -> error
    end
  end

  @doc "旧查询只允许在原代且新来源关闭时执行，返回前再次核对写权。"
  def legacy_read(read) when is_function(read, 0) do
    with {:ok, writer} <- legacy_reader(),
         {:ok, _} = result <- read.(),
         {:ok, ^writer} <- legacy_reader() do
      result
    else
      {:error, _} = error -> error
      _ -> {:error, :legacy_frozen}
    end
  end

  defp legacy_reader do
    with {:ok, false} <- source_active(),
         %WriterState{mode: :legacy} = state <- Repo.get_by(WriterState, logical_index: @logical),
         {:ok, _} <- configured(state) do
      {:ok, {state.index_name, state.generation}}
    else
      _ -> {:error, :legacy_frozen}
    end
  end

  @doc "源事务先锁写权再登记旧意图，停流期继续业务事实但不新增旧工作。"
  def legacy_intent(register) when is_function(register, 0) do
    transaction = fn ->
      with {:ok, state} <- current(:shared),
           {:ok, active?} <- source_active() do
        case {state.mode, active?} do
          {:legacy, false} -> register.()
          {_, true} -> {:ok, :suppressed}
          _ -> {:error, :missing_search_sources}
        end
      end
    end

    if Repo.in_transaction?() do
      transaction.()
    else
      Repo.transact_result(transaction)
    end
  end

  @doc "外部调用前独立登记未知结果，提交后才可发出请求。"
  def begin_legacy_delivery(identity, action, request)
      when action in [:upsert, :delete, :metrics, :settings] do
    independent(fn ->
      with {:ok, state} <- current(:shared),
           true <- state.mode == :legacy,
           namespace <- digest(identity),
           true <- state.index_name == @legacy or state.task_namespace == namespace,
           {:ok, false} <- source_active() do
        now = DateTime.utc_now(:second)

        %ExternalAttempt{
          index_name: state.index_name,
          task_namespace: namespace,
          generation: state.generation,
          operation_ref: Ecto.UUID.generate(),
          suboperation_ref: "direct",
          action: action,
          request_digest: digest(request),
          state: :unknown,
          inserted_at: now,
          updated_at: now
        }
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.unique_constraint(:request_digest,
          name: :external_attempts_pending_direct_index
        )
        |> insert_direct_attempt()
      else
        false -> {:error, :legacy_frozen}
        {:ok, true} -> {:error, :legacy_frozen}
        error -> error
      end
    end)
  end

  defp insert_direct_attempt(changeset) do
    case Repo.insert(changeset) do
      {:error, %Ecto.Changeset{errors: [request_digest: {_, _}]}} ->
        {:error, :legacy_pending}

      result ->
        result
    end
  end

  @doc "记录供应商原任务号。"
  def legacy_submitted(attempt, task_ref) when is_binary(task_ref) do
    submitted(:current_legacy, attempt, task_ref)
  end

  @doc "同步适配器返回完成后，以原请求号记下本地回执。"
  def legacy_sync_completed(["synchronous", _] = identity, %ExternalAttempt{} = attempt) do
    if digest(identity) == attempt.task_namespace do
      change_attempt(:current_legacy, attempt, :unknown, :confirmed, attempt.operation_ref)
    else
      {:error, :stale_search_attempt}
    end
  end

  @doc "在供应商确认原任务已完成后关闭请求。"
  def legacy_confirmed(attempt, task_ref) when is_binary(task_ref) do
    confirmed(:current_legacy, attempt, task_ref)
  end

  @doc "按原供应商命名空间读取已登记且未完成的任务号。"
  def legacy_task(identity, %ExternalAttempt{} = attempt) do
    independent(fn ->
      with {:ok, _} <- attempt_writer(:current_legacy, attempt),
           {:ok, current} <- lock_attempt(attempt),
           true <- current.state == :submitted and current.task_namespace == digest(identity),
           true <- same_request?(attempt, current) do
        {:ok, current}
      else
        false -> {:error, :stale_search_attempt}
        error -> error
      end
    end)
  end

  def legacy_task(_, _), do: {:error, :stale_search_attempt}

  defp source_active do
    case EventHub.live_registry(:search) do
      {:ok, _} -> {:ok, true}
      {:error, :event_hub_disabled} -> {:ok, false}
      error -> error
    end
  end

  defp independent(fun) do
    if Repo.in_transaction?() do
      {:error, :independent_transaction_required}
    else
      Repo.transact_result(fun)
    end
  end

  defp current(lock_mode) do
    with {:ok, state} <- lock(lock_mode) do
      configured(state)
    end
  end

  defp configured(state) do
    case Application.get_env(:groupher_server, :search_writer_target) do
      nil ->
        if state.index_name == @legacy and state.mode == :legacy and state.generation == 1 do
          {:ok, state}
        else
          {:error, :search_writer_mismatch}
        end

      %{generation: generation} = config ->
        verify_target(state, config, generation)

      _ ->
        {:error, :invalid_search_target}
    end
  end

  @doc "将查询版本和写权作为同一快照读取，暂停和缺证时拒绝。"
  def index_version do
    with {:ok, {_, id}} <- index_snapshot(), do: {:ok, id}
  end

  @doc "正式查询只使用已接管代次与同一快照下的重建版本。"
  def owned_index_version do
    with {:ok, _} <- EventHub.live_registry(:search),
         {:ok, {%{mode: :owned, generation: generation}, id}} <- index_snapshot() do
      {:ok, "#{generation}/#{id}"}
    else
      _ -> {:error, :source_unavailable}
    end
  end

  defp index_snapshot do
    result =
      Repo.one(
        from(w in WriterState,
          join: i in IndexState,
          on: i.index_name == w.logical_index,
          where: w.logical_index == ^@logical and w.mode != :paused and i.state == :ready,
          select: {w, i.rebuild_id}
        )
      )

    with {%WriterState{} = state, id} <- result,
         {:ok, _} <- configured(state) do
      {:ok, {state, id}}
    else
      _ -> {:error, :source_unavailable}
    end
  end

  @doc "索引写入与重建先锁写权。暂停时拒绝投影和重建。"
  def admit_projection do
    with {:ok, state} <- current(:shared),
         true <- state.mode in [:legacy, :draining, :owned] do
      {:ok, state}
    else
      false -> {:error, :projection_paused}
      error -> error
    end
  end

  @doc "原生产者的共享准入必须覆盖登记事务。冻结后不新增旧工作。"
  def admit_legacy(config, generation) do
    with {:ok, state} <- verify(config, generation, :shared),
         true <- state.mode == :legacy do
      {:ok, state}
    else
      false -> {:error, :legacy_frozen}
      error -> error
    end
  end

  @doc "在原事务内保存固定请求，重放只返回原身份和状态。"
  def prepare(config, generation, operation, suboperation, action, request)
      when action in [:upsert, :delete, :metrics, :settings] do
    with {:ok, ^operation} <- Ecto.UUID.cast(operation),
         true <- valid_ref?(suboperation),
         {:ok, state} <- admit_legacy(config, generation) do
      now = DateTime.utc_now(:second)

      attrs = %{
        index_name: state.index_name,
        operation_ref: operation,
        suboperation_ref: suboperation,
        task_namespace: state.task_namespace,
        generation: state.generation,
        action: action,
        request_digest: digest(request),
        state: :prepared,
        inserted_at: now,
        updated_at: now
      }

      case Repo.insert_all(ExternalAttempt, [attrs],
             on_conflict: :nothing,
             conflict_target: [:index_name, :operation_ref, :suboperation_ref],
             returning: true
           ) do
        {1, [attempt]} -> {:ok, attempt}
        {0, []} -> replay(attrs)
      end
    else
      :error -> {:error, :invalid_operation}
      false -> {:error, :invalid_suboperation}
      error -> error
    end
  end

  def prepare(_, _, _, _, _, _), do: {:error, :invalid_search_action}

  @doc "只允许原已登记请求申请一次发送；提交前先保存未知状态，崩溃不自动重发。"
  def start(config, %ExternalAttempt{} = attempt) do
    change_attempt(config, attempt, :prepared, :unknown, nil)
  end

  @doc "记录供应商原任务号，仅在同代次、原请求和命名空间内可确认。"
  def submitted(config, %ExternalAttempt{} = attempt, task_ref) do
    if valid_ref?(task_ref) do
      change_attempt(config, attempt, :unknown, :submitted, task_ref)
    else
      {:error, :invalid_task_ref}
    end
  end

  @doc "接收可验证的已完成任务凭据，不根据排空或进程存活猜测外部结果。"
  def confirmed(config, %ExternalAttempt{task_ref: ref} = attempt, ref) when is_binary(ref) do
    change_attempt(config, attempt, :submitted, :confirmed, ref)
  end

  def confirmed(_, _, _), do: {:error, :task_mismatch}

  @doc "冻结只结束新登记，原代已登记的工作保留其确认权。"
  def freeze(config, generation, operation) do
    transition(config, generation, operation, :legacy, :draining, false)
  end

  @doc "从冻结状态恢复旧生产者前，所有已知外部请求须处置完毕。"
  def resume_legacy(config, generation, operation) do
    transition(config, generation, operation, :draining, :legacy, true)
  end

  @doc "接管必须在完整来源配置下，并确认旧工作和外部请求均已处置。"
  def take_over(config, generation, operation) do
    with {:ok, _} <- GroupherServer.EventHub.live_registry(:search) do
      transition(config, generation, operation, :draining, :owned, true)
    end
  end

  @doc "仅允许已接管的受控写端停止或恢复。"
  def pause(config, generation, operation) do
    transition(config, generation, operation, :owned, :paused, true)
  end

  def resume_projection(config, generation, operation) do
    transition(config, generation, operation, :paused, :owned, true)
  end

  defp change_attempt(config, attempt, expected, next, task_ref) do
    independent(fn ->
      with {:ok, state} <- attempt_writer(config, attempt),
           true <- state.mode in [:legacy, :draining],
           {:ok, current} <- lock_attempt(attempt),
           true <- same_request?(attempt, current) and current.state == expected,
           true <- current.task_ref == attempt.task_ref do
        current
        |> Ecto.Changeset.change(state: next, task_ref: task_ref)
        |> Ecto.Changeset.unique_constraint(:task_ref,
          name: :external_attempts_task_namespace_task_ref_index
        )
        |> Repo.update()
      else
        false -> {:error, :stale_search_attempt}
        error -> error
      end
    end)
  end

  defp attempt_writer(:current_legacy, %{index_name: index_name, generation: generation}) do
    with {:ok, state} <- current(:shared),
         true <- state.index_name == index_name and state.generation == generation do
      {:ok, state}
    else
      false -> {:error, :search_writer_mismatch}
      error -> error
    end
  end

  defp attempt_writer(config, attempt) do
    with {:ok, state} <- verify(config, attempt.generation, :shared),
         true <-
           state.index_name == attempt.index_name and
             state.task_namespace == attempt.task_namespace do
      {:ok, state}
    else
      false -> {:error, :search_writer_mismatch}
      error -> error
    end
  end

  defp replay(attrs) do
    with {:ok, current} <- lock_attempt(attrs),
         true <- same_request?(attrs, current) do
      {:ok, current}
    else
      false -> {:error, :search_request_conflict}
      error -> error
    end
  end

  defp lock_attempt(attempt) do
    query =
      from(a in ExternalAttempt,
        where:
          a.index_name == ^attempt.index_name and a.operation_ref == ^attempt.operation_ref and
            a.suboperation_ref == ^attempt.suboperation_ref,
        lock: "FOR UPDATE"
      )

    case Repo.one(query) do
      %ExternalAttempt{} = row -> {:ok, row}
      nil -> {:error, :missing_search_attempt}
    end
  end

  defp same_request?(left, right) do
    fields = [
      :index_name,
      :task_namespace,
      :generation,
      :operation_ref,
      :suboperation_ref,
      :action,
      :request_digest
    ]

    Map.take(left, fields) == Map.take(right, fields)
  end

  defp transition(config, generation, operation, old, new, advance) do
    with {:ok, ^operation} <- Ecto.UUID.cast(operation) do
      Repo.transact_result(fn ->
        with {:ok, state} <- verify(config, generation, :exclusive),
             true <- state.mode == old,
             %IndexState{state: :ready} <-
               Repo.one(
                 from(i in IndexState, where: i.index_name == ^@logical, lock: "FOR UPDATE")
               ),
             {:ok, :clear} <- ready(state, old, new) do
          next = if advance, do: generation + 1, else: generation
          write_state(state, %{mode: new, generation: next, operation_ref: operation})
        else
          false -> {:error, :search_writer_state_mismatch}
          nil -> {:error, :missing_search_index}
          %IndexState{} -> {:error, :search_rebuilding}
          error -> error
        end
      end)
    else
      :error -> {:error, :invalid_operation}
    end
  end

  defp ready(state, :legacy, :draining), do: attempts_drained(state, [:submitted, :unknown])

  defp ready(state, old, new) do
    with {:ok, :clear} <- attempts_drained(state) do
      if old == :draining and new == :owned and (legacy_pending?() or projection_pending?()) do
        {:error, :legacy_pending}
      else
        {:ok, :clear}
      end
    end
  end

  defp attempts_drained(state), do: attempts_drained(state, [:prepared, :submitted, :unknown])

  @doc "只读清点接管阻断项，返回存在标记，保留原请求和任务凭据。"
  def drain_status do
    with %WriterState{} = state <- Repo.get_by(WriterState, logical_index: @logical),
         {:ok, _} <- configured(state) do
      attempts =
        for status <- [:prepared, :submitted, :unknown] do
          {status, Repo.exists?(attempts_query(state, [status]))}
        end

      pending =
        Map.new(legacy_queries() ++ projection_queries(), fn {key, query} ->
          {key, Repo.exists?(query)}
        end)

      {:ok,
       %{
         mode: state.mode,
         generation: state.generation,
         attempts: Map.new(attempts),
         pending: pending
       }}
    else
      nil -> {:error, :missing_search_writer}
      error -> error
    end
  end

  defp attempts_drained(state, pending) do
    if Repo.exists?(attempts_query(state, pending)) do
      {:error, :legacy_pending}
    else
      {:ok, :clear}
    end
  end

  defp attempts_query(state, pending) do
    from(a in ExternalAttempt, where: a.index_name == ^state.index_name and a.state in ^pending)
  end

  defp projection_pending?, do: pending?(projection_queries())
  defp legacy_pending?, do: pending?(legacy_queries())

  defp pending?(queries), do: Enum.any?(queries, fn {_, query} -> Repo.exists?(query) end)

  defp projection_queries do
    pending =
      from(e in GroupherServer.EventHub.Model.Event,
        where:
          e.type in ["artiment_search_source", "artiment_search_page", "artiment_search_module"] and
            e.dispatch_status != :dispatched
      )

    work =
      from(w in GroupherServer.EventHub.Model.WorkItem,
        where: w.listener_key == "artiment_search" and w.status != :completed
      )

    [source_events: pending, source_work: work]
  end

  defp legacy_queries do
    progress =
      from(p in ConsumerProgress,
        where:
          p.consumer == "search" and
            (p.status in [:failed, :claimed] or p.requested > p.applied)
      )

    deletion = from(d in DeletionDelivery, where: d.state != :confirmed)
    keys = from(k in DocumentKey, where: k.latest_document_revision > k.confirmed_revision)

    outbox =
      from(e in CMS.Outbox.Event,
        where:
          e.event in [
            "article.search_sync",
            "article.published",
            "article.updated",
            "article.visibility_changed",
            "article.review_changed"
          ] and e.status != :done
      )

    jobs =
      from(j in Oban.Job,
        where:
          j.worker in ["GroupherServer.Jobs.SearchIndex", "GroupherServer.Jobs.CMSOutboxSearch"] and
            j.state not in ["completed", "cancelled"]
      )

    [progress: progress, deletion: deletion, document_keys: keys, outbox: outbox, jobs: jobs]
  end

  defp verify(config, generation, lock_mode) do
    with {:ok, state} <- lock(lock_mode) do
      verify_target(state, config, generation)
    end
  end

  defp verify_target(state, config, generation) do
    with {:ok, expected} <- target(config),
         true <-
           Map.take(state, [:index_name, :task_namespace]) == expected and
             state.generation == generation do
      {:ok, state}
    else
      false -> {:error, :search_writer_mismatch}
      error -> error
    end
  end

  defp lock(mode) do
    if Repo.in_transaction?() do
      query = from(w in WriterState, where: w.logical_index == ^@logical)
      query = if mode == :shared, do: lock(query, "FOR SHARE"), else: lock(query, "FOR UPDATE")

      case Repo.one(query) do
        %WriterState{} = state -> {:ok, state}
        nil -> {:error, :missing_search_writer}
      end
    else
      {:error, :transaction_required}
    end
  end

  defp write_state(state, attrs) do
    state |> Ecto.Changeset.change(attrs) |> Repo.update()
  end

  defp digest(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
    |> Base.encode16(case: :lower)
  end

  defp valid_ref?(value) do
    is_binary(value) and byte_size(value) in 1..512 and String.valid?(value) and
      String.trim(value) != "" and
      not String.contains?(value, <<0>>)
  end
end
