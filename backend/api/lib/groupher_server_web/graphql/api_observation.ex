defmodule GroupherServerWeb.GraphQL.ApiObservation do
  @moduledoc """
  在执行前固定 API 全部根字段与真实目标，独立于授权、执行结果及审计写入。

      已验证的 API Blueprint -> 规范根字段与目标 -> 执行结果 / 完成补写

  仅保留服务端字段分类和目标身份，不保存原始变量、文档或错误消息。
  """
  @behaviour Absinthe.Plugin
  alias Absinthe.Resolution.Projector
  alias GroupherServer.{Auth, CMS, FrontDesk}
  alias CMS.Model.Community
  alias GroupherServerWeb.Schema.PublicContract

  @impl true
  def before_resolution(
        %{context: %{api_request: true, actor: %Auth.Actor{credential: %{mode: :api}}}} =
          execution
      ) do
    if Map.has_key?(execution.acc, __MODULE__) do
      execution
    else
      prepare(execution)
    end
  end

  def before_resolution(execution), do: execution

  defp prepare(%{result: %{emitter: operation}} = execution) do
    {fields, cache} =
      Projector.project(
        operation.selections,
        operation.schema_node,
        [operation],
        execution.fields_cache,
        execution
      )

    {targets, _} =
      Enum.map_reduce(fields, %{}, fn field, communities ->
        action =
          PublicContract.api_field_action(operation.type, field.schema_node, execution.schema)

        operation_entry = execution.context[:public_operations][field.alias || field.name]

        reference =
          if operation_entry && operation_entry.locator != [],
            do: get_in(field.argument_data, operation_entry.locator)

        reference =
          reference || field.argument_data[:community] || field.argument_data[:community_ref]

        {community, communities} = target(action, reference, communities)
        key = field.alias || field.name
        operation_type = if action, do: "#{operation.type}.#{field.schema_node.identifier}"

        {{key, %{community: community, reference: reference, operation_type: operation_type}},
         communities}
      end)

    observation = %{targets: Map.new(targets), decisions: %{}}
    remember(execution.context[:http_request_id], observation)

    GroupherServer.Monitor.api_request_target(
      Map.merge(identity(observation), %{
        request_id: execution.context[:http_request_id],
        credential_id: execution.context.actor.credential.id
      })
    )

    %{execution | fields_cache: cache, acc: Map.put(execution.acc, __MODULE__, observation)}
  rescue
    _ ->
      GroupherServer.Monitor.report_collection(:api, :failure, %{
        reason: :target_collection_failed
      })

      execution
  end

  defp prepare(execution), do: execution

  defp target(nil, _, cache), do: {nil, cache}

  defp target(_, reference, cache) when is_binary(reference) do
    case Map.fetch(cache, reference) do
      {:ok, value} ->
        {value, cache}

      :error ->
        value =
          case FrontDesk.resolve_community(reference, mode: :internal) do
            {:ok, community} -> community
            _ -> nil
          end

        {value, Map.put(cache, reference, value)}
    end
  end

  defp target(_, _, cache), do: {nil, cache}

  @doc "复用本字段已确定的目标资源，仅供内部准入校验使用。"
  def community(%{context: %{api_request: true}} = resolution) do
    [key] = Absinthe.Resolution.path(resolution)
    entry = GroupherServerWeb.GraphQL.PublicAdmission.operation(resolution)

    reference =
      if entry && entry.locator != [],
        do: get_in(resolution.arguments, Enum.map(entry.locator, &Access.key/1))

    reference =
      reference || resolution.arguments[:community] || resolution.arguments[:community_ref]

    case {get_in(resolution.acc, [__MODULE__, :targets, key]), reference} do
      {%{community: %Community{id: expected} = community}, %Community{id: actual}}
      when expected == actual ->
        community

      {%{reference: expected, community: community}, reference} when expected == reference ->
        community

      _ ->
        nil
    end
  end

  def community(_), do: nil

  @doc "记录根字段审计是否实际写入，失败不破坏独立的目标事实。"
  def decision(%{context: %{api_request: true}} = resolution, recorded?) do
    [key] = Absinthe.Resolution.path(resolution)

    case resolution.acc[__MODULE__] do
      nil ->
        resolution

      observation ->
        observation = put_in(observation.decisions[key], recorded?)
        remember(resolution.context[:http_request_id], observation)
        %{resolution | acc: Map.put(resolution.acc, __MODULE__, observation)}
    end
  end

  def decision(resolution, _), do: resolution

  @doc "从完整根字段事实和最终 GraphQL 结果产生完成摘要。"
  def attributes(%{execution: execution, result: result}) do
    observation = execution.acc[__MODULE__]
    Map.merge(identity(observation), outcome(result, not is_nil(execution.result)))
  end

  def attributes(_), do: Map.merge(identity(nil), %{execution_status: "not_executed"})

  defp identity(nil), do: %{community_id: nil, operation_type: "unknown", access_complete: false}

  defp identity(%{targets: targets, decisions: decisions}) do
    communities =
      Enum.map(targets, fn {_, target} -> target.community && target.community.id end)
      |> Enum.uniq()

    community =
      case communities do
        [id] when is_integer(id) -> id
        _ -> nil
      end

    operations = Enum.map(targets, fn {_, target} -> target.operation_type end) |> Enum.uniq()

    operation =
      cond do
        operations == [] or nil in operations -> "unknown"
        length(operations) == 1 -> hd(operations)
        true -> "mixed"
      end

    %{
      community_id: community,
      operation_type: operation,
      root_field_count: map_size(targets),
      access_complete:
        map_size(targets) > 0 and Enum.all?(Map.keys(targets), &(decisions[&1] == true))
    }
  end

  defp outcome(result, executed?) do
    errors = Map.get(result, :errors, [])
    data = Map.get(result, :data)
    failed = MapSet.new(errors, fn error -> List.first(Map.get(error, :path, [])) end)

    status =
      cond do
        not executed? ->
          "not_executed"

        errors == [] and is_map(data) ->
          "succeeded"

        errors != [] and is_map(data) and
            Enum.any?(Map.keys(data), &(not MapSet.member?(failed, &1))) ->
          "partial_failed"

        errors != [] ->
          "failed"

        true ->
          "unknown"
      end

    classes =
      Enum.map(errors, fn error ->
        case get_in(error, [:extensions, :code]) do
          4353 -> "authorization"
          code when is_integer(code) -> "application"
          _ -> if executed?, do: "unknown", else: "validation"
        end
      end)
      |> Enum.uniq()
      |> Enum.sort()

    %{
      execution_status: status,
      execution_error_count: length(errors),
      execution_error_classes: classes
    }
  end

  @doc "响应没有最终 Blueprint 时保留已确认的异常目标；没有执行事实则标明未执行。"
  def response_attributes(request_id) do
    if Process.get({__MODULE__, request_id}) do
      exception_attributes(request_id)
    else
      %{execution_status: "not_executed", operation_type: "unknown", community_id: nil}
    end
  end

  @doc "异常退出仍使用已确定的全部目标；不伪造 GraphQL 正常结果。"
  def exception_attributes(request_id) do
    Process.get({__MODULE__, request_id})
    |> identity()
    |> Map.merge(%{
      execution_status: "unknown",
      execution_error_count: nil,
      execution_error_classes: ["internal"]
    })
  end

  defp remember(id, observation) when is_binary(id) do
    Process.put({__MODULE__, id}, observation)
  end

  defp remember(_, _), do: nil

  @doc "在请求结束时删除进程内事实，避免同一进程复用时串请求。"
  def clear(request_id), do: Process.delete({__MODULE__, request_id})

  @impl true
  def after_resolution(execution), do: execution
  @impl true
  def pipeline(pipeline, _), do: pipeline
end
