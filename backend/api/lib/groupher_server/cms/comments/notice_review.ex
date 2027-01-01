defmodule GroupherServer.CMS.Comments.NoticeReview do
  @moduledoc """
  审核命令只登记原目标。隔离工作每次复核一页，下一页和本页结果共同提交。

      Review -> NoticeReview -> post_comment_notice_rechecked -> NoticeDelivery
  """

  use GroupherServer.EventHub, key: :post_comment_review
  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Comments.NoticeFact
  alias CMS.Model.BindingInstance
  alias EventHub.{Meta, Model}

  @page_size 50

  listen([:post_comment_review_page])

  @doc "在审核事务中登记唯一首页。文章级复核以文章 UUID 为目标。"
  def request(article, target, operation) do
    data = %{article_ref: article, target_ref: target, change_ref: operation, cursor: "first"}
    request(data)
  end

  @doc "登记指定原社区的文章评论复核首页。"
  def request_community(article, community_id, operation) do
    request(%{
      article_ref: article,
      target_ref: article,
      change_ref: operation,
      cursor: "first",
      community_id: community_id
    })
  end

  @doc "同一社区按文章逐条登记首页，重放沿用原事件时间。"
  def request_community_batch([], _, _), do: {:ok, :checked}

  def request_community_batch(articles, community_id, operation) do
    keys = Enum.map(articles, &Jason.encode!([&1, &1, operation, "first"]))

    times =
      Repo.all(
        from(e in Model.Event,
          where:
            e.type == "post_comment_review_page" and e.operation_ref == ^operation and
              e.business_key in ^keys,
          select: {e.business_key, e.occurred_at}
        )
      )
      |> Map.new()

    now = DateTime.utc_now(:second)

    rows =
      Enum.zip_with(articles, keys, fn article, key ->
        data = %{
          article_ref: article,
          target_ref: article,
          change_ref: operation,
          cursor: "first",
          community_id: community_id
        }

        meta = %Meta{
          operation_ref: operation,
          occurred_at: Map.get(times, key, now),
          suboperation_ref: to_string(article)
        }

        {data, meta}
      end)

    with {:ok, events} <-
           EventHub.batch_persist(NoticeFact.registry!(), :post_comment_review_page, 1, rows),
         {:ok, _} <- CMS.Comments.NoticeOutbox.handoff_batch(events) do
      {:ok, :checked}
    end
  end

  defp request(data) do
    operation = data.change_ref
    key = Jason.encode!([data.article_ref, data.target_ref, operation, data.cursor])
    time = first_time(:post_comment_review_page, key, operation)
    meta = %Meta{operation_ref: operation, occurred_at: time}
    persist(NoticeFact.registry!(), data, meta)
  end

  defp first_time(type, key, operation) do
    case Repo.get_by(Model.Event, type: to_string(type), business_key: key) do
      %Model.Event{operation_ref: ^operation, occurred_at: time} -> time
      _ -> DateTime.utc_now(:second)
    end
  end

  def valid?(data) do
    Ecto.UUID.cast(data.article_ref) == {:ok, data.article_ref} and
      Ecto.UUID.cast(data.change_ref) == {:ok, data.change_ref} and
      (data.target_ref == data.article_ref or
         (is_integer(data.target_ref) and data.target_ref > 0)) and
      is_binary(data.cursor) and byte_size(data.cursor) in 1..512 and
      (is_nil(data[:community_id]) or
         (is_integer(data.community_id) and data.community_id > 0))
  end

  @impl true
  def handle(%EventHub.Event{payload: data, meta: meta} = event, callback) do
    registry = NoticeFact.registry!()

    with true <- callback.item_key == "main",
         true <- meta.operation_ref == data.change_ref,
         true <- meta.suboperation_ref == to_string(data.target_ref),
         {:ok, _} <- verify_parent(registry, event),
         {:ok, sources} <- page(data, meta.occurred_at),
         {:ok, _} <- enqueue(registry, sources, meta.operation_ref, meta.occurred_at),
         {:ok, _} <- continue(registry, event, sources) do
      {:ok, :completed}
    else
      false -> {:error, {:failed, :invalid_source}}
      {:error, :invalid_source} -> {:error, {:failed, :invalid_source}}
      {:error, _} -> {:error, {:retry, :review_page_unavailable}}
    end
  end

  defp verify_parent(_, %{payload: %{cursor: "first"}, meta: %{causation_id: nil}}) do
    {:ok, :first}
  end

  defp verify_parent(registry, %{id: id, payload: data, meta: meta} = event) do
    # 父页事务同时写入派生事实和续页。以已持久化的续页核对末键，避免迟到来源改变父页。
    with {:ok, ^event} <- EventHub.source_event(registry, id, :post_comment_review_page, 1),
         {:ok, parent} <-
           EventHub.source_event(registry, meta.causation_id, :post_comment_review_page, 1),
         true <- Map.delete(parent.payload, :cursor) == Map.delete(data, :cursor),
         true <- parent.meta.operation_ref == meta.operation_ref,
         true <- parent.meta.suboperation_ref == meta.suboperation_ref,
         true <- parent.meta.occurred_at == meta.occurred_at,
         true <- data.cursor != "first" do
      {:ok, :continuation}
    else
      _ -> {:error, :invalid_source}
    end
  end

  defp page(data, cutoff) do
    query =
      from(e in Model.Event,
        where:
          e.type == "post_comment_noticed" and
            e.occurred_at <= ^cutoff and
            fragment("?->>'article_ref' = ?", e.payload, ^data.article_ref),
        order_by: [asc: e.business_key],
        limit: @page_size
      )

    query =
      if data.cursor == "first" do
        query
      else
        from(e in query, where: e.business_key > ^data.cursor)
      end

    query =
      if is_integer(data.target_ref) do
        id = Integer.to_string(data.target_ref)

        from(e in query,
          where:
            fragment("?->>'comment_id' = ?", e.payload, ^id) or
              (fragment("?->>'role' = 'reply'", e.payload) and
                 fragment("?->>'target_ref' = ?", e.payload, ^id))
        )
      else
        query
      end

    {:ok, Repo.all(restrict_community_scope(query, data))}
  end

  defp restrict_community_scope(query, %{community_id: id, article_ref: article}) do
    scopes =
      from(b in BindingInstance,
        where: b.article_id == ^article and b.community_id == ^id,
        select: fragment("?::text", b.id)
      )

    from(e in query,
      where: fragment("?->>'scope_ref'", e.payload) in subquery(scopes)
    )
  end

  defp restrict_community_scope(query, _), do: query

  defp continue(registry, event, sources) when length(sources) == @page_size do
    data = %{event.payload | cursor: List.last(sources).business_key}

    meta = %Meta{
      operation_ref: event.meta.operation_ref,
      causation_id: event.id,
      occurred_at: event.meta.occurred_at
    }

    persist(registry, data, meta)
  end

  defp continue(_, _, _), do: {:ok, :complete}

  defp persist(registry, data, meta) do
    meta = %{meta | suboperation_ref: to_string(data.target_ref)}
    NoticeFact.persist_delivery(registry, :post_comment_review_page, 1, data, meta)
  end

  @doc "按原事件和审核操作去重，保留原子操作和绑定证据。"
  def enqueue(registry, sources, operation, time) do
    keys = Enum.map(sources, &Jason.encode!([&1.id, operation]))

    existing =
      Repo.all(
        from(e in Model.Event,
          where:
            e.type == "post_comment_notice_rechecked" and e.operation_ref == ^operation and
              e.business_key in ^keys,
          select: {e.causation_id, e.occurred_at}
        )
      )
      |> Map.new()

    Enum.reduce_while(sources, {:ok, :checked}, fn source, _ ->
      payload = %{
        comment_id: source.payload["comment_id"],
        recipient_id: source.payload["recipient_id"],
        change_ref: operation,
        origin_ref: source.id
      }

      meta = %Meta{
        operation_ref: operation,
        occurred_at: Map.get(existing, source.id, time),
        suboperation_ref: source.suboperation_ref,
        causation_id: source.id
      }

      case NoticeFact.persist_delivery(registry, :post_comment_notice_rechecked, 1, payload, meta) do
        {:ok, _} -> {:cont, {:ok, :checked}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end
