defmodule GroupherServer.CMS.RequestFacts do
  @moduledoc """
  在请求原事务中冻结每位收件人的最小发生证据。读取只证明来源与生命周期，
  消息授权由收件人锁内的现行权限证明决定。

      CMS 请求命令 -> 隔离事件 -> 原请求核验
  """

  use GroupherServer.EventHub, test_only: true
  alias GroupherServer.EventHub

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @identity [:request_type, :request_id, :revision, :event_type, :recipient_id]
  @proof [:scope_ref, :target_ref, :action, :operation_ref]

  event(:cms_request_recorded,
    required: @identity ++ @proof,
    optional: [:actor_id],
    identity: @identity,
    compare: @proof ++ [:actor_id],
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  @doc "隔离来源与收件人消费共用同一事件注册表。"
  def registry! do
    EventHub.assemble_isolated!(
      [__MODULE__, GroupherServer.CMS.RequestDelivery],
      [cms_request_notice: :runner],
      [],
      %{instance: "meh-07", build: "request-v1"}
    )
  end

  @doc "仅在隔离测试装配内替换旧 Outbox。"
  def enabled? do
    @test_build and Application.get_env(:groupher_server, :request_fact_joint, false)
  end

  @doc "校验请求发生的标识、范围及合法状态转换。"
  def valid?(data) do
    uuid?(data.request_id) and uuid?(data.operation_ref) and positive?(data.recipient_id) and
      data.action in ["invite", "apply"] and valid_scope?(data) and valid_transition?(data)
  end

  defp valid_scope?(%{request_type: "article_co_author", scope_ref: 0, target_ref: id}) do
    uuid?(id)
  end

  defp valid_scope?(%{request_type: "community_admin", scope_ref: id, target_ref: ref}) do
    positive?(id) and is_binary(ref) and ref != ""
  end

  defp valid_scope?(_), do: false

  defp valid_transition?(%{event_type: "expired", revision: 2} = data) do
    not Map.has_key?(data, :actor_id)
  end

  defp valid_transition?(%{event_type: "created", revision: 1, actor_id: id}), do: positive?(id)

  defp valid_transition?(%{event_type: event, revision: 2, actor_id: id}) do
    event in ["decided", "cancelled"] and positive?(id)
  end

  defp valid_transition?(_), do: false
  defp uuid?(id), do: is_binary(id) and Ecto.UUID.cast(id) == {:ok, id}
  defp positive?(id), do: is_integer(id) and id in 1..9_223_372_036_854_775_807

  if @test_build do
    import Ecto.Query
    alias GroupherServer.{CMS, Repo}
    alias CMS.Model.{ArticleCoAuthorRequest, Community, CommunityAdminRequest}
    alias EventHub.Meta

    @doc "按已锁定请求、原动作和收件人登记单一发生。"
    def capture(%schema{} = request, event, actor, recipients, operation)
        when schema in [ArticleCoAuthorRequest, CommunityAdminRequest] do
      with true <- enabled?() and Repo.in_transaction?(),
           true <- Repo.get(schema, request.id) == request,
           {:ok, scope} <- scope(request),
           {:ok, {actor_id, occurred_at}} <- transition(request, event),
           true <- Map.get(actor, :user_id) == actor_id do
        data =
          Map.merge(scope, %{
            request_id: request.id,
            revision: request.revision,
            event_type: Atom.to_string(event),
            action: Atom.to_string(request.type),
            operation_ref: operation
          })

        data = if is_nil(actor_id), do: data, else: Map.put(data, :actor_id, actor_id)
        persist(data, occurred_at, recipients)
      else
        {:error, _} = error -> error
        _ -> {:error, :invalid_request_fact}
      end
    end

    defp persist(data, occurred_at, recipients) do
      registry = registry!()

      recipients
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.reduce_while({:ok, []}, fn recipient, {:ok, events} ->
        payload = Map.put(data, :recipient_id, recipient)

        meta = %Meta{
          operation_ref: data.operation_ref,
          occurred_at: occurred_at,
          suboperation_ref: "#{data.request_id}:#{data.revision}:#{recipient}"
        }

        case EventHub.persist(registry, :cms_request_recorded, 1, payload, meta) do
          {:ok, event} -> {:cont, {:ok, [event | events]}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end

    defp scope(%ArticleCoAuthorRequest{article_id: id}) do
      {:ok, %{request_type: "article_co_author", scope_ref: 0, target_ref: id}}
    end

    defp scope(%CommunityAdminRequest{community_id: id}) do
      case Repo.get(Community, id) do
        %Community{ref: ref} ->
          {:ok, %{request_type: "community_admin", scope_ref: id, target_ref: ref}}

        nil ->
          {:error, :request_source_unavailable}
      end
    end

    defp transition(%{status: :pending, revision: 1} = request, :created) do
      {:ok, {request.created_by_id, request.inserted_at}}
    end

    defp transition(%{status: :decided} = request, :decided) do
      {:ok, {request.decided_by_id, request.decided_at}}
    end

    defp transition(%{status: :cancelled} = request, :cancelled) do
      {:ok, {request.cancelled_by_id, request.cancelled_at}}
    end

    defp transition(%{status: :expired} = request, :expired) do
      {:ok, {nil, request.updated_at}}
    end

    defp transition(_, _), do: {:error, :invalid_request_fact}

    @doc "隔离消息读取须匹配原收件人、原业务时间、动作和原范围。"
    def verify_inbox(recipient, rows) do
      with true <- enabled?() and Repo.in_transaction?(),
           {:ok, keyed} <- request_keys(recipient, rows) do
        keys = Map.keys(keyed)
        registry = registry!()

        records =
          Repo.all(
            from(e in EventHub.Model.Event,
              where: e.type == "cms_request_recorded" and e.business_key in ^keys
            )
          )

        if length(records) == length(rows) and
             Enum.all?(records, &matches?(registry, &1, keyed)) do
          {:ok, :checked}
        else
          {:error, :invalid_request_fact}
        end
      else
        _ -> {:error, :invalid_request_fact}
      end
    end

    defp request_keys(recipient, rows) do
      Enum.reduce_while(rows, {:ok, %{}}, fn row, {:ok, keys} ->
        with {"request", ref} <- row.occurrence,
             [type, id, revision, event] <- String.split(ref, ":"),
             {number, ""} <- Integer.parse(revision),
             key = Jason.encode!([type, id, number, event, recipient]),
             false <- Map.has_key?(keys, key) do
          {:cont, {:ok, Map.put(keys, key, row)}}
        else
          _ -> {:halt, {:error, :invalid_request_fact}}
        end
      end)
    end

    defp matches?(registry, record, keyed) do
      row = Map.fetch!(keyed, record.business_key)

      with {:ok, event} <- EventHub.verify_source(registry, record),
           data = event.payload,
           true <- event.meta.operation_ref == data.operation_ref,
           true <-
             event.meta.suboperation_ref ==
               "#{data.request_id}:#{data.revision}:#{data.recipient_id}",
           true <- DateTime.compare(event.meta.occurred_at, row.occurred_at) == :eq,
           original = fact(data, event.meta.occurred_at),
           {scope, id} = original.scope,
           true <- row.scope == {Atom.to_string(scope), id},
           true <- row.actor_id == original.actor_id,
           {:request, _, _, _, _, action} = original.source,
           {"request", ref} = row.occurrence do
        row.reason_ref == "#{ref}:#{action}"
      else
        _ -> false
      end
    end

    @doc "从已持久原事件恢复消息事实，保留旧修订的终止依据。"
    def source(event_id) do
      with true <- enabled?(),
           {:ok, event} <- EventHub.source_event(registry!(), event_id, :cms_request_recorded, 1),
           data = event.payload,
           true <- data.operation_ref == event.meta.operation_ref,
           true <-
             event.meta.suboperation_ref ==
               "#{data.request_id}:#{data.revision}:#{data.recipient_id}",
           {:ok, request} <- request(data),
           {:ok, scope} <- scope(request),
           true <-
             Map.take(data, Map.keys(scope)) == scope and
               data.action == Atom.to_string(request.type),
           {:ok, state} <- state(request, data, event.meta.occurred_at) do
        {:ok, %{fact: fact(data, event.meta.occurred_at), state: state}}
      else
        {:error, _} = error -> error
        _ -> {:error, :invalid_request_fact}
      end
    end

    defp request(data) do
      schema =
        if data.request_type == "article_co_author",
          do: ArticleCoAuthorRequest,
          else: CommunityAdminRequest

      case Repo.get(schema, data.request_id) do
        nil -> {:error, :request_source_unavailable}
        request -> {:ok, request}
      end
    end

    defp state(request, %{event_type: "created"} = data, time) do
      cond do
        data.actor_id != request.created_by_id or time != request.inserted_at ->
          {:error, :invalid_request_fact}

        request.status != :pending or
            DateTime.compare(request.expires_at, DateTime.utc_now()) != :gt ->
          {:ok, :superseded}

        true ->
          {:ok, :current}
      end
    end

    defp state(request, data, time) do
      with true <- request.revision == data.revision,
           {:ok, {actor, ^time}} <- transition(request, String.to_existing_atom(data.event_type)),
           true <- actor == Map.get(data, :actor_id) do
        {:ok, :current}
      else
        _ -> {:error, :invalid_request_fact}
      end
    end

    defp fact(data, time) do
      {type, scope} =
        case data.request_type do
          "article_co_author" -> {:article_co_author, {:shared, 0}}
          "community_admin" -> {:community_admin, {:community, data.scope_ref}}
        end

      action =
        if data.event_type == "created", do: String.to_existing_atom(data.action), else: :result

      %{
        recipient_id: data.recipient_id,
        actor_id: Map.get(data, :actor_id),
        scope: scope,
        source:
          {:request, type, data.request_id, data.revision,
           String.to_existing_atom(data.event_type), action},
        occurred_at: time
      }
    end
  else
    def capture(_, _, _, _, _), do: {:error, :request_facts_disabled}
    def verify_inbox(_, _), do: {:error, :request_facts_disabled}
    def source(_), do: {:error, :request_facts_disabled}
  end
end
