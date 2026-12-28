defmodule GroupherServer.Subs.TopicEvents do
  @moduledoc """
  话题 Match 交接。只登记不可变身份，投影由 TopicInbox 负责。

      首次 Match -> TopicEvents -> EventHub 交接
  """
  use GroupherServer.EventHub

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

  event(:subs_post_topic_choice_changed,
    required: [:community_ref, :recipient_id, :subscription_id, :condition_id, :boundary, :action],
    identity: [:condition_id, :boundary],
    compare: [:community_ref, :recipient_id, :subscription_id, :action],
    validator: :valid_choice?,
    require_suboperation: true
  )

  @doc "从启动快照取得话题路由，测试环境允许显式隔离装配。"
  def registry! do
    case EventHub.live_registry(:post_subscriptions) do
      {:ok, %{post_topics: true} = live} -> live
      _ -> fixture_registry!()
    end
  end

  if Application.compile_env(:groupher_server, :env) == :test do
    defp fixture_registry! do
      EventHub.assemble_fixture!(
        [__MODULE__],
        [],
        [
          subs_post_topic_matched: "isolated topic evidence only",
          subs_post_topic_choice_changed: "isolated topic recheck evidence only"
        ],
        [],
        %{instance: "meh-09", build: "topic-v1"}
      )
    end
  else
    defp fixture_registry!, do: raise(ArgumentError, "controlled topic snapshot unavailable")
  end

  @doc "本人变更与原话题重查范围在同一事务登记。"
  def choice_changed(action, community, recipient, result, operation)

  def choice_changed(action, community, recipient, result, operation)
      when action in [:pause, :resume, :cancel] do
    payload =
      result
      |> Map.take([:subscription_id, :condition_id, :boundary])
      |> Map.merge(%{
        community_ref: community,
        recipient_id: recipient,
        action: to_string(action)
      })

    meta = %Meta{
      operation_ref: operation,
      suboperation_ref: to_string(payload.condition_id),
      occurred_at: DateTime.utc_now(:second)
    }

    if Subs.Config.topics_enabled?() do
      registry =
        case EventHub.live_registry(:post_subscriptions) do
          {:ok, %{post_topics: true} = live} ->
            live

          _ ->
            Application.get_env(:groupher_server, :isolated_topic_recheck_registry) || registry!()
        end

      EventHub.persist(registry, :subs_post_topic_choice_changed, 1, payload, meta)
    else
      {:ok, :unchanged}
    end
  end

  def choice_changed(_, _, _, _, _), do: {:ok, :unchanged}

  @doc false
  def valid_choice?(payload) do
    is_binary(payload.community_ref) and payload.community_ref != "" and
      payload.action in ["pause", "resume", "cancel"] and
      Enum.all?(
        [payload.recipient_id, payload.subscription_id, payload.condition_id, payload.boundary],
        &(is_integer(&1) and &1 > 0)
      )
  end

  @doc "同事务登记本次首次命中的不可变交接身份。"
  def publish(registry, %Match{authorization_type: :public_post_topic} = record) do
    with {:ok, _} <-
           EventHub.persist(
             registry,
             :subs_post_topic_matched,
             1,
             Map.take(record, @payload),
             metadata(record)
           ) do
      {:ok, record}
    end
  end

  @doc "交接负载与不可变 Match 身份必须完全一致。"
  def valid_record?(event, record) do
    event.payload == Map.take(record, @payload) and event.meta == metadata(record)
  end

  @doc "核对批量读出的原话题事件存储值及业务身份。"
  def valid_stored_record?(event, record) do
    payload = Map.new(@payload, &{Atom.to_string(&1), Map.fetch!(record, &1)})
    meta = metadata(record)
    keys = [:operation_ref, :suboperation_ref, :causation_id]

    event.type == "subs_post_topic_matched" and event.payload_version == 1 and
      event.payload == payload and event.business_key == Jason.encode!([record.match_ref]) and
      Map.take(event, keys) == Map.take(meta, keys) and
      DateTime.compare(event.occurred_at, meta.occurred_at) == :eq
  end

  defp metadata(record) do
    %Meta{
      operation_ref: record.operation_ref,
      suboperation_ref: record.match_ref,
      causation_id: record.source_event_id,
      occurred_at: record.occurred_at
    }
  end

  @doc false
  def valid?(payload), do: Subs.MatchEvents.valid?(payload)
end
