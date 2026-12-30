defmodule GroupherServer.CMS.Review.Effects do
  @moduledoc """
  Enqueues durable AI review work from a CMS-owned request transaction.

  Business position:

      CMS ArtimentReview -> Review Effects -> Outbox event -> Oban worker
  """

  alias GroupherServer.CMS
  alias CMS.Model.ArtimentReview
  alias CMS.Outbox.DedupeKey

  @doc "Writes the request's reliable review event in the caller-owned transaction."
  @spec enqueue_artiment_review(ArtimentReview.t(), boolean()) ::
          {:ok, struct()} | {:error, term()}
  def enqueue_artiment_review(
        %ArtimentReview{id: request_id, operation_ref: operation_ref},
        defer_wakeup
      ) do
    register(request_attrs(request_id, operation_ref, defer_wakeup))
  end

  @doc "使用与单条审核完全相同的事件身份和交付配置。"
  def enqueue_doc_reviews_batch(requests) do
    attrs = Enum.map(requests, &request_attrs(&1.id, &1.operation_ref, false))
    CMS.Outbox.send_batch(attrs)
  end

  @doc "交接原审核请求，保留原始请求身份及输入。"
  def handoff(%ArtimentReview{} = request) do
    with {:ok, event} <- register(directed_attrs(request)),
         {:ok, :registered} <- verify_handoff(request) do
      {:ok, event}
    end
  end

  @doc "确认前校验原请求、权限范围及活跃任务。"
  def verify_handoff(%ArtimentReview{} = request) do
    with {:ok, event} <- CMS.Outbox.Directed.verify(directed_attrs(request)),
         {:ok, :pass} <- CMS.Review.Requests.validate_recovery_event(event),
         {:ok, %ArtimentReview{state: :queued} = current} <-
           CMS.Review.Requests.current(request.id),
         {:ok, payload} <- persisted_json(request.payload),
         {:ok, policy} <- persisted_json(request.policy_snapshot),
         true <- current.payload === payload and current.policy_snapshot === policy,
         true <-
           current.article_id == request.article_id and current.comment_id == request.comment_id and
             current.community_id == request.community_id and
             current.target_type == request.target_type do
      {:ok, :registered}
    else
      _ -> {:error, :handoff_unverified}
    end
  end

  # JSONB 将嵌套的图片身份键转为字符串。拒绝同名 atom 与字符串键的歧义。
  defp persisted_json(value) do
    with {:ok, json} <- Jason.encode(value, maps: :strict) do
      Jason.decode(json)
    end
  end

  defp register(attrs) do
    case CMS.Outbox.send(attrs) do
      {:ok, event} when is_map_key(attrs.data, "directed") ->
        CMS.Outbox.Directed.register(event, attrs)

      result ->
        result
    end
  end

  defp directed_attrs(request) do
    attrs = request_attrs(request.id, request.operation_ref, false)
    %{attrs | data: Map.put(attrs.data, "directed", "v1")}
  end

  defp request_attrs(request_id, operation_ref, defer_wakeup) do
    %{
      event: "cms.artiment_review",
      defer_wakeup: defer_wakeup,
      worker: GroupherServer.Jobs.CMSArtimentReview,
      resource_type: "artiment_review",
      resource_id: request_id,
      operation_ref: operation_ref,
      dedupe_key: DedupeKey.encode([request_id]),
      data: %{"request_id" => request_id}
    }
  end

  @doc "Projects immutable business fields for duplicate Outbox comparison."
  def payload_projection(event, data) do
    case event do
      "cms.artiment_review" ->
        fields = if data["directed"] == "v1", do: ["request_id", "directed"], else: ["request_id"]
        CMS.Outbox.Event.project_fields(data, fields)

      _ ->
        {:error, {:outbox_event_owner_missing, event}}
    end
  end
end
