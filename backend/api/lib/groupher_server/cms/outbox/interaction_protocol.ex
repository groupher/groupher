defmodule GroupherServer.CMS.Outbox.InteractionProtocol do
  @moduledoc """
  仅供隔离装配验证的结构化互动来源。原表唯一保存事件，监听器只规划本批的专用待办。

      InteractionEvent -> EventHub 静态协议 -> InteractionRoutes -> 专用事务

  普通 EventHub 持久化和 Runner 均不接受此来源。原 Dispatcher 负责锁、待办、进度及确认。
  """

  use GroupherServer.EventHub, key: :interaction_dispatch, test_only: true

  event(:interaction_change,
    required: [
      :target_type,
      :stable_target_ref,
      :article_ref,
      :article_thread,
      :type,
      :emotion,
      :action,
      :fact_ref,
      :rule_version
    ]
  )

  listen([:interaction_change])

  alias GroupherServer.{CMS, EventHub}
  alias CMS.Interactions.{Config, Model.InteractionEvent}
  alias CMS.Outbox.InteractionRoutes
  alias EventHub.{Event, Meta}

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @fields ~w(target_type stable_target_ref article_ref article_thread type emotion action fact_ref rule_version)a

  @doc "仅测试构建可显式装配，默认清单和生产调度不登记此监听器。"
  def registry do
    if @test_build do
      identity = %{
        instance: to_string(node()),
        build: Base.encode16(__MODULE__.module_info(:md5))
      }

      registry =
        EventHub.assemble_isolated!(
          [__MODULE__],
          [interaction_dispatch: :interaction],
          [],
          identity
        )

      {:ok, registry}
    else
      {:error, :interaction_isolation_required}
    end
  end

  @doc "按已锁定的源批次验证静态路由，保持逐源身份及失败隔离。"
  def plan(registry, sources) when is_list(sources) and length(sources) in 1..500 do
    with {:ok, contract} <- EventHub.source_contract(registry, :interaction_change, 1, __MODULE__) do
      {valid, failed} =
        Enum.reduce(sources, {[], %{}}, fn source, {events, failed} ->
          case to_event(contract, source) do
            {:ok, event} -> {[event | events], failed}
            {:error, reason} -> {events, Map.put(failed, source.id, {:error, reason})}
          end
        end)

      {:ok, routes} = handle_source_batch(valid)
      results = Map.merge(routes, failed)

      if map_size(results) == length(sources) do
        {:ok, results}
      else
        {:error, :duplicate_interaction_source}
      end
    end
  end

  def plan(_, _), do: {:error, :invalid_interaction_batch}

  @doc false
  @impl true
  def handle_source_batch(events) do
    sources = Enum.map(events, & &1.payload)
    ticket_sources = InteractionRoutes.ticket_sources(sources)
    routes = Map.new(events, &{&1.id, InteractionRoutes.consumers(&1.payload, ticket_sources)})
    {:ok, routes}
  end

  defp to_event(contract, %InteractionEvent{payload_version: 1} = source) do
    data = Map.new(@fields, &{Atom.to_string(&1), scalar(Map.fetch!(source, &1))})

    with {:ok, _} <- EventHub.decode_source(contract, data, &valid?/1),
         true <- identity?(source) do
      meta = %Meta{
        operation_ref: source.operation_ref,
        suboperation_ref: source.suboperation_ref,
        occurred_at: source.occurred_at
      }

      {:ok,
       %Event{
         id: source.id,
         type: contract.type,
         version: source.payload_version,
         payload: Map.take(source, @fields),
         meta: meta
       }}
    else
      _ -> {:error, :invalid_interaction_source}
    end
  end

  defp to_event(_, _), do: {:error, :unsupported_interaction_source}

  defp scalar(value) when is_atom(value) and not is_nil(value), do: Atom.to_string(value)
  defp scalar(value), do: value

  defp valid?(payload) do
    payload.rule_version == 1 and payload.action in ["add", "remove"] and
      payload.article_thread in Enum.map(Config.article_threads(), &Atom.to_string/1) and
      Ecto.UUID.cast(payload.article_ref) == {:ok, payload.article_ref} and
      valid_target?(payload) and valid_reaction?(payload)
  end

  defp valid_target?(%{target_type: "article"} = payload) do
    payload.article_ref == payload.stable_target_ref
  end

  defp valid_target?(%{target_type: "comment", stable_target_ref: target}) do
    case Integer.parse(target) do
      {id, ""} -> id > 0 and Integer.to_string(id) == target
      _ -> false
    end
  end

  defp valid_target?(_), do: false

  defp valid_reaction?(%{type: "upvote", emotion: "fixed"}), do: true
  defp valid_reaction?(%{type: "collect", target_type: "article", emotion: "fixed"}), do: true

  defp valid_reaction?(%{type: "emotion", target_type: target, emotion: emotion}) do
    vocabulary =
      if target == "comment",
        do: Config.comment_emotions(),
        else: Config.emotions() -- [:upvote, :collect]

    emotion in Enum.map(vocabulary, &Atom.to_string/1)
  end

  defp valid_reaction?(_), do: false

  defp identity?(source) do
    prefix = "#{source.target_type}_#{source.type}/"

    expected =
      "#{source.target_type}/#{source.stable_target_ref}/#{source.type}/#{source.emotion}/#{source.action}/#{source.fact_ref}"

    Ecto.UUID.cast(source.id) == {:ok, source.id} and
      Ecto.UUID.cast(source.operation_ref) == {:ok, source.operation_ref} and
      source.suboperation_ref == expected and String.starts_with?(source.fact_ref, prefix) and
      match?(%DateTime{time_zone: "Etc/UTC"}, source.occurred_at)
  end
end
