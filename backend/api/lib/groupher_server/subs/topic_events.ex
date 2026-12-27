defmodule GroupherServer.Subs.TopicEvents do
  @moduledoc """
  隔离话题 Match 交接。只登记不可变身份，不启用消息投影。

      首次 Match -> TopicEvents -> 隔离 EventHub 交接
  """
  use GroupherServer.EventHub, test_only: true

  alias GroupherServer.{EventHub, Subs}
  alias EventHub.Meta
  alias Subs.Model.Match

  @payload [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref]

  event(:subs_post_topic_matched,
    required: [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    identity: [:match_ref],
    compare: [:recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    validator: :valid?,
    require_suboperation: true
  )

  @doc "仅隔离验收，消息消费须另行接入。"
  def registry! do
    EventHub.assemble_isolated!(
      [__MODULE__],
      [],
      [subs_post_topic_matched: "isolated topic evidence only"],
      %{instance: "meh-09", build: "topic-v1"}
    )
  end

  @doc "同事务登记本次首次命中的不可变交接身份。"
  def publish(registry, %Match{authorization_type: :public_post_topic} = record) do
    meta = %Meta{
      operation_ref: record.operation_ref,
      suboperation_ref: record.match_ref,
      causation_id: record.source_event_id,
      occurred_at: record.occurred_at
    }

    with {:ok, _} <-
           EventHub.persist(
             registry,
             :subs_post_topic_matched,
             1,
             Map.take(record, @payload),
             meta
           ) do
      {:ok, record}
    end
  end

  @doc false
  def valid?(payload), do: Subs.MatchEvents.valid?(payload)
end
