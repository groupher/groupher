defmodule GroupherServer.CMS.Import.Dispatch do
  @moduledoc """
  在尝试登记事务内持久化调度意图。监听器按原身份向 Worker 请求启动或接续实例。

      Job 尝试 -> Event Hub -> 事务外服务请求 -> 同实例确认

  分析和单元任务只传执行身份。领取、权限与实际工作由 Worker 回调 Phoenix 处理。
  """

  use GroupherServer.EventHub, key: :doc_import_dispatch, isolated: true

  alias GroupherServer.{EventHub, Repo, ServiceAuth}

  @fields [:job_id, :phase, :attempt, :plan_revision, :unit_id]
  @resource "https://import.groupher.com/internal/import/dispatch"
  @path "/internal/import/dispatch"
  @scope "import:dispatch"

  event(:doc_import_requested,
    required: @fields,
    identity: @fields,
    compare: [],
    validator: :valid_payload?,
    require_suboperation: true
  )

  event(:doc_import_preview_requested,
    required: [:job_id, :plan_revision],
    identity: [:job_id, :plan_revision],
    compare: [],
    validator: :valid_preview?,
    require_suboperation: true
  )

  listen([:doc_import_requested, :doc_import_preview_requested])

  def valid_preview?(%{job_id: id, plan_revision: revision} = payload) do
    map_size(payload) == 2 and uuid?(id) and positive?(revision)
  end

  def valid_preview?(_), do: false

  def preview(payload) do
    if valid_preview?(payload) do
      persist(:doc_import_preview_requested, payload, preview_ref(payload))
    else
      {:error, :import_input_invalid}
    end
  end

  defp preview_ref(payload), do: "import-#{payload.job_id}-preview-#{payload.plan_revision}"

  @doc "随原事务登记。相同尝试沿用首次发生时间，避免重放产生新的事实。"
  def publish(payload) do
    if valid_payload?(payload) do
      persist(:doc_import_requested, payload, instance_id(payload))
    else
      {:error, :import_input_invalid}
    end
  end

  defp persist(type, payload, instance) do
    with true <- Repo.in_transaction?(),
         {:ok, registry} <- EventHub.live_registry(:doc_import) do
      meta = %EventHub.Meta{
        operation_ref: payload.job_id,
        suboperation_ref: instance,
        occurred_at: occurred_at(type, payload.job_id, instance)
      }

      case EventHub.persist(registry, type, 1, payload, meta) do
        {:ok, _} = result -> result
        {:error, _} -> {:error, :import_dispatch_unavailable}
      end
    else
      false -> {:error, :import_input_invalid}
      {:error, _} -> {:error, :import_dispatch_unavailable}
    end
  end

  defp occurred_at(type, job_id, instance) do
    case Repo.get_by(EventHub.Model.Event,
           type: Atom.to_string(type),
           operation_ref: job_id,
           suboperation_ref: instance
         ) do
      nil -> DateTime.utc_now(:second)
      event -> event.occurred_at
    end
  end

  @doc false
  def valid_payload?(
        %{
          job_id: job_id,
          phase: phase,
          attempt: attempt,
          plan_revision: revision,
          unit_id: unit
        } = payload
      ) do
    map_size(payload) == 5 and uuid?(job_id) and positive?(attempt) and
      case phase do
        "analyze" -> revision == 0 and unit == ""
        "apply" -> positive?(revision) and uuid?(unit)
        _ -> false
      end
  end

  def valid_payload?(_), do: false

  defp positive?(value), do: is_integer(value) and value in 1..9_223_372_036_854_775_807

  defp uuid?(value) do
    is_binary(value) and byte_size(value) == 36 and Ecto.UUID.cast(value) == {:ok, value}
  end

  @doc false
  def instance_id(payload) do
    id = "import-#{payload.job_id}-#{payload.phase}-#{payload.attempt}"

    case payload.phase do
      "analyze" -> id
      "apply" -> "#{id}-#{payload.plan_revision}-#{payload.unit_id}"
    end
  end

  @impl true
  @doc false
  def handle(
        %EventHub.Event{type: :doc_import_preview_requested, version: 1, payload: payload},
        meta
      ) do
    with true <- valid_preview?(payload),
         true <-
           meta.operation_ref == payload.job_id and meta.suboperation_ref == preview_ref(payload),
         false <- Repo.in_transaction?() do
      case request("/internal/import/preview", payload) do
        {:ok,
         %{
           status: 200,
           body: %{"jobId" => id, "planRevision" => revision, "planDigest" => digest}
         }}
        when id == payload.job_id and revision == payload.plan_revision and is_binary(digest) ->
          if Regex.match?(~r/\A[0-9a-f]{64}\z/, digest) do
            {:ok, :completed}
          else
            {:error, {:retry, :import_dispatch_unavailable}}
          end

        {:ok, response} ->
          result(response, nil)

        _ ->
          {:error, {:retry, :import_dispatch_unavailable}}
      end
    else
      _ -> {:error, {:failed, :invalid_import_dispatch}}
    end
  end

  def handle(%EventHub.Event{type: :doc_import_requested, version: 1, payload: payload}, meta) do
    with true <- valid_payload?(payload),
         instance = instance_id(payload),
         true <- meta.operation_ref == payload.job_id and meta.suboperation_ref == instance,
         false <- Repo.in_transaction?() do
      dispatch(payload, instance)
    else
      _ -> {:error, {:failed, :invalid_import_dispatch}}
    end
  end

  @doc "以派发身份查询原实例，不创建或重启 Workflow。"
  def status(payload) do
    with true <- valid_payload?(payload),
         instance = instance_id(payload),
         {:ok, %{status: 200, body: %{"instanceId" => ^instance, "status" => status}}} <-
           request("/internal/import/status", payload),
         true <- is_binary(status) do
      {:ok, status}
    else
      _ -> {:error, :import_dispatch_unavailable}
    end
  end

  defp dispatch(payload, instance) do
    case request(@path, payload) do
      {:ok, response} -> result(response, instance)
      _ -> {:error, {:retry, :import_dispatch_unavailable}}
    end
  end

  defp request(path, payload) do
    config = Application.get_env(:groupher_server, __MODULE__, [])
    origin = Keyword.get(config, :origin)

    options =
      Application.fetch_env!(:groupher_server, :docs_import_http) |> Keyword.fetch!(:dispatch)

    with false <- Repo.in_transaction?(),
         true <- is_binary(origin) and origin != "",
         {:ok, token} <- ServiceAuth.client_token(@resource, [@scope]) do
      Req.post(String.trim_trailing(origin, "/") <> path,
        json: body(payload),
        headers: [{"authorization", "Bearer " <> token}],
        redirect: false,
        retry: false,
        receive_timeout: Keyword.fetch!(options, :receive_timeout),
        connect_options: Keyword.fetch!(options, :connect_options),
        plug: Keyword.get(config, :plug)
      )
    else
      _ -> {:error, :import_dispatch_unavailable}
    end
  end

  defp body(%{job_id: id, plan_revision: revision} = payload) when map_size(payload) == 2 do
    %{jobId: id, planRevision: revision}
  end

  defp body(payload) do
    key = %{jobId: payload.job_id, phase: payload.phase, attempt: payload.attempt}

    case payload.phase do
      "analyze" -> key
      "apply" -> Map.merge(key, %{planRevision: payload.plan_revision, unitId: payload.unit_id})
    end
  end

  defp result(%{status: 200, body: %{"instanceId" => instance}}, instance)
       when is_binary(instance) do
    {:ok, :completed}
  end

  defp result(%{status: status, body: %{"retryable" => false}}, _)
       when status in 400..499 and status not in [408, 429] do
    {:error, {:failed, :import_dispatch_rejected}}
  end

  defp result(_, _), do: {:error, {:retry, :import_dispatch_unavailable}}
end
