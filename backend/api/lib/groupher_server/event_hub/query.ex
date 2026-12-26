defmodule GroupherServer.EventHub.Query do
  @moduledoc """
  只读状态查询。扫描上限按表计算，过滤权限在访问数据之前确认。

      授权 -> 来源及工作快照 -> 脱敏状态
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Authority, Model}

  @default_limit 25
  @max_limit 100

  @doc "每个工作单位最多返回指定条数，按稳定身份排序。"
  def status(actor, filters) do
    with {:ok, owner} <- Authority.owner(),
         {:ok, options} <- validate(filters),
         {:ok, :authorized} <- owner.authorize(:status, actor, options) do
      Repo.transact_result(fn ->
        now =
          Repo.one!(
            from(t in fragment("statement_timestamp()"),
              select: type(fragment("date_trunc('second', ?)", t), :utc_datetime)
            )
          )

        {:ok,
         %{
           observed_at: now,
           events: sources(options, now),
           work_items: work(Model.WorkItem, options, now),
           progress: work(Model.Progress, options, now)
         }}
      end)
    else
      {:error, _} = error -> error
      _ -> {:error, :unauthorized}
    end
  end

  @doc "按稳定来源 ID 核对实际交接去向与对应覆盖代次。"
  def inspect_event(actor, id) when is_binary(id) and byte_size(id) == 36 do
    with {:ok, owner} <- Authority.owner(),
         {:ok, :authorized} <- owner.authorize(:inspect, actor, id),
         {:ok, ^id} <- Ecto.UUID.cast(id) do
      Repo.transact_result(fn ->
        case Repo.one(
               from(e in Model.Event,
                 where: e.id == ^id,
                 select: %{id: e.id, status: e.dispatch_status, handoff: e.handoff}
               )
             ) do
          nil ->
            retired = Repo.exists?(from(r in Model.Retirement, where: r.event_id == ^id))
            {:ok, %{state: if(retired, do: :retired, else: :unknown)}}

          %{status: :dispatched, handoff: %{"listeners" => listeners}} = source
          when is_map(listeners) and map_size(listeners) in 1..32 ->
            {:ok, %{id: source.id, state: :dispatched, listeners: actual(source.id, listeners)}}

          %{status: :dispatched, handoff: %{"unused" => true}} ->
            {:ok, %{id: id, state: :dispatched, listeners: %{}}}

          %{status: :dispatched} ->
            {:ok, %{id: id, state: :unknown}}

          %{status: state} ->
            {:ok, %{id: id, state: state}}
        end
      end)
    else
      :error -> {:error, :invalid_id}
      {:error, _} = error -> error
      _ -> {:error, :unauthorized}
    end
  end

  def inspect_event(_, _), do: {:error, :invalid_id}

  defp actual(id, listeners) do
    work =
      Repo.all(
        from(w in Model.WorkItem,
          where: w.event_id == ^id,
          limit: 257,
          select: %{
            listener: w.listener_key,
            key: w.item_key,
            id: w.id,
            state: w.status,
            failure_generation: w.failure_generation,
            claim_generation: w.claim_generation
          }
        )
      )

    by_key = Map.new(work, &{{&1.listener, &1.key}, Map.drop(&1, [:listener, :key])})

    targets =
      for {listener, %{"target" => key}} <- listeners,
          is_binary(key),
          do: %{listener_key: listener, target_key: key}

    progress =
      if targets == [] do
        %{}
      else
        query =
          from(p in Model.Progress,
            join: v in values(targets, %{listener_key: :string, target_key: :string}),
            on: p.listener_key == v.listener_key and p.target_key == v.target_key,
            select:
              {{p.listener_key, p.target_key},
               %{
                 id: p.id,
                 applied: p.applied,
                 requested: p.requested,
                 state: p.status,
                 failure_generation: p.failure_generation
               }}
          )

        Map.new(Repo.all(query))
      end

    Map.new(listeners, fn
      {listener, %{"items" => items}} when is_list(items) and length(items) in 1..64 ->
        {listener,
         %{items: Enum.map(items, &Map.get(by_key, {listener, &1}, %{state: :unknown}))}}

      {listener, %{"target" => target, "requested" => generation}}
      when is_integer(generation) and generation > 0 ->
        result =
          case progress[{listener, target}] do
            %{requested: requested} = row when requested >= generation ->
              Map.merge(row, %{generation: generation, covered: row.applied >= generation})

            _ ->
              %{state: :unknown}
          end

        {listener, result}

      {listener, _} ->
        {listener, %{state: :unknown}}
    end)
  end

  defp validate(filters) when is_list(filters) do
    if Keyword.keyword?(filters) and Keyword.keys(filters) -- [:listener, :failed, :limit] == [] do
      options =
        Map.merge(%{listener: nil, failed: false, limit: @default_limit}, Map.new(filters))

      if valid_listener?(options.listener) and is_boolean(options.failed) and
           is_integer(options.limit) and options.limit in 1..@max_limit do
        {:ok, options}
      else
        {:error, :invalid_filter}
      end
    else
      {:error, :invalid_filter}
    end
  end

  defp validate(_), do: {:error, :invalid_filter}
  defp valid_listener?(nil), do: true

  defp valid_listener?(key) when is_binary(key) and byte_size(key) in 1..128 do
    Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, key)
  end

  defp valid_listener?(_), do: false

  defp sources(%{listener: key}, _) when is_binary(key), do: %{rows: [], truncated: false}

  defp sources(options, now) do
    query =
      from(e in Model.Event,
        order_by: e.id,
        limit: ^(options.limit + 1),
        select: %{
          id: e.id,
          status: e.dispatch_status,
          attempts: e.attempts,
          failure_generation: e.failure_generation,
          last_error_code: e.last_error_code,
          available_at: e.available_at,
          inserted_at: e.inserted_at
        }
      )

    query =
      if options.failed, do: from(e in query, where: e.dispatch_status == :failed), else: query

    page(query, options.limit, now)
  end

  defp work(model, options, now) do
    query =
      from(w in model,
        order_by: w.id,
        limit: ^(options.limit + 1),
        select: %{
          id: w.id,
          listener_key: w.listener_key,
          status: w.status,
          attempts: w.attempts,
          claim_generation: w.claim_generation,
          failure_generation: w.failure_generation,
          last_error_code: w.last_error_code,
          available_at: w.available_at,
          inserted_at: w.inserted_at,
          lease_until: w.lease_until
        }
      )

    query =
      if options.listener,
        do: from(w in query, where: w.listener_key == ^options.listener),
        else: query

    query = if options.failed, do: from(w in query, where: w.status == :failed), else: query

    query =
      if model == Model.Progress do
        from(w in query,
          select_merge: %{
            requested: w.requested,
            applied: w.applied,
            oldest_pending_at: w.oldest_pending_at,
            captured_requested: w.captured_requested
          }
        )
      else
        query
      end

    page(query, options.limit, now)
  end

  defp page(query, limit, now) do
    rows = Repo.all(query)

    %{
      rows: Enum.map(Enum.take(rows, limit), &diagnosis(&1, now)),
      truncated: length(rows) > limit
    }
  end

  defp diagnosis(row, now) do
    state =
      case row do
        %{status: :claimed, lease_until: until} ->
          if DateTime.compare(until, now) == :gt, do: :active, else: :expired

        %{status: :pending, requested: requested, applied: requested} ->
          :caught_up

        %{status: :pending, available_at: due} ->
          if DateTime.compare(due, now) == :gt, do: :deferred, else: :waiting

        _ ->
          row.status
      end

    code = row.last_error_code

    code =
      if is_binary(code) and Regex.match?(~r/\A[a-z][a-z0-9_]{0,127}\z/, code),
        do: code,
        else: nil

    %{row | last_error_code: code} |> Map.put(:state, state)
  end
end
