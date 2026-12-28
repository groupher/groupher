defmodule GroupherServer.CMS.Articles.MentionOutbox do
  @moduledoc """
  交接原文章提及工作，领取时复核原事件和传输归属。

      原文章事件 -> CMS Outbox -> 原资格与当前授权 -> 统一站内消息
  """

  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Articles.EditMention
  alias CMS.Outbox.Event

  @types [
    :article_edit_mention_recorded,
    :article_edit_mention_retracted,
    :article_publication_mention_recorded,
    :article_publication_mention_retracted,
    :article_first_mention_delivery
  ]

  @doc "原事务登记唯一的文章领取任务。"
  def enqueue(event, type) when type in @types do
    CMS.Articles.Effects.Outbox.enqueue_mention(event)
  end

  def enqueue(_, type)
      when type in [:article_edit_mention_waiting, :article_publication_mention_waiting] do
    {:ok, :waiting}
  end

  @doc "只领取原事务拥有的文章事件，并保留缺证工作。"
  def deliver(%Event{resource_id: id, operation_ref: operation, data: %{"origin_ref" => id}}) do
    Repo.transact_result(fn ->
      with {:error, :event_hub_disabled} <- EventHub.live_registry(:direct_mentions),
           %EventHub.Model.Event{operation_ref: ^operation, type: type} = stored <-
             Repo.get(EventHub.Model.Event, id),
           type when not is_nil(type) <- Enum.find(@types, &(Atom.to_string(&1) == type)),
           {:ok, event} <- EventHub.verify_source(EventHub.comment_outbox!(), stored) do
        consume(event)
      else
        _ -> {:error, :invalid_article_notice_route}
      end
    end)
    |> case do
      {:error, {:retry, :temporarily_hidden}} -> {:defer, 3600}
      result -> result
    end
  end

  def deliver(_), do: {:error, :invalid_article_notice_route}

  defp consume(%{type: :article_first_mention_delivery} = event) do
    CMS.Articles.FirstMention.deliver(event)
  end

  defp consume(event), do: EditMention.handle(event, %{item_key: "main"})
end
