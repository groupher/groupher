defmodule GroupherServer.Test.Subs.TopicRecheckProbe do
  @moduledoc """
  用真实 EventHub 领取隔离验证话题撤权，不投影站内消息。

      本人变更 -> EventHub 领取 -> 原话题交接与授权复核
  """
  use GroupherServer.EventHub, key: :isolated_topic_recheck_probe, isolated: true, test_only: true

  alias GroupherServer.{EventHub, Subs}

  listen([:subs_post_topic_choice_changed])

  @doc "装配已经登记的话题事件与验收监听器。"
  def registry! do
    EventHub.assemble_fixture!(
      [Subs.TopicEvents, __MODULE__],
      [isolated_topic_recheck_probe: :runner],
      [
        subs_post_topic_selection: "isolated selection evidence only",
        subs_post_topic_tags: "isolated tag evidence only",
        subs_post_topic_matched: "isolated topic evidence only"
      ],
      [],
      %{instance: "meh-09", build: "topic-recheck-probe"}
    )
  end

  @impl true
  def handle(event, _) do
    registry = registry!()

    with {:ok, %{items: [_ | _] = items, next: nil}} <-
           Subs.topic_recheck_page_in_transaction(registry, event.id, nil),
         true <-
           Enum.all?(items, fn item ->
             Subs.verify_topic_in_transaction(registry, item.event_id) == {:ok, :terminated}
           end) do
      {:ok, :completed}
    else
      _ -> {:error, {:retry, :topic_recheck_unverified}}
    end
  end
end
