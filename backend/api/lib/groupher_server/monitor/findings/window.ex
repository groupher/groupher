defmodule GroupherServer.Monitor.Findings.Window do
  @moduledoc """
  固定 UTC 半开时间窗、入库截止点与检测范围。

      Detector options -> UTC window -> query and commit
  """

  @enforce_keys [:scope, :environment, :scope_key, :community_id, :from, :until, :ingested_before]
  defstruct @enforce_keys

  @type scope :: {:community, pos_integer()} | :global
  @type t :: %__MODULE__{}

  @doc "建立可在检测与写回之间传递的稳定窗口。"
  def new(scope, options) when is_map(options) do
    with {:ok, identity} <- identity(scope),
         {:ok, last} <- utc(Map.get_lazy(options, :until, fn -> DateTime.utc_now(:second) end)),
         {:ok, first} <-
           utc(Map.get_lazy(options, :from, fn -> DateTime.add(last, -30, :day) end)),
         {:ok, cutoff} <- utc(Map.get(options, :ingested_before, last)),
         true <- DateTime.before?(first, last) and not DateTime.before?(cutoff, last) do
      {:ok,
       struct!(
         __MODULE__,
         Map.merge(identity, %{scope: scope, from: first, until: last, ingested_before: cutoff})
       )}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_detector_window}
    end
  end

  @doc "返回受信任的范围与部署环境标识。"
  def identity({:community, id}) when is_integer(id) and id > 0 do
    {:ok, %{environment: environment(), scope_key: "community:#{id}", community_id: id}}
  end

  def identity(:global) do
    {:ok, %{environment: environment(), scope_key: "global", community_id: nil}}
  end

  def identity(_), do: {:error, :invalid_finding_scope}

  defp utc(%DateTime{utc_offset: 0, std_offset: 0} = datetime) do
    {:ok, DateTime.truncate(datetime, :second)}
  end

  defp utc(_), do: {:error, :invalid_detector_window}

  @doc "标记当前部署的原始记录与检测范围。"
  def environment do
    case Application.fetch_env(:groupher_server, :monitor_environment) do
      {:ok, value} when is_binary(value) ->
        if String.trim(value) == "" do
          raise ArgumentError, "MONITOR_ENVIRONMENT must not be empty"
        end

        value

      :error ->
        case Application.fetch_env!(:groupher_server, :env) do
          environment when environment in [:prod, "prod", "production"] ->
            raise ArgumentError, "MONITOR_ENVIRONMENT is required in production"

          environment ->
            to_string(environment)
        end

      _ ->
        raise ArgumentError, "MONITOR_ENVIRONMENT must be a string"
    end
  end
end
