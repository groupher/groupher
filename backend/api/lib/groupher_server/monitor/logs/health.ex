defmodule GroupherServer.Monitor.Logs.Health do
  @moduledoc """
  日志采集入口独立于数据库报告活动和失败，事务内不提前声明提交成功。

      Logs 采集入口 -> 独立 Collection 信号 -> SourceHealth -> 检测资格
  """
  alias GroupherServer.Monitor

  def read(range), do: Monitor.SourceHealth.read(:logs, range)

  @doc "采集覆盖未证明完整时保留真实样本数，并禁止触发或恢复。"
  def qualify(result, window, options) do
    # 具体持久化失败及逐项权威恢复不依赖整段采集覆盖；空集合不能证明无异常。
    qualified =
      case options[:coverage] do
        check when is_function(check, 2) ->
          check.(window, :logs)

        _ when is_map_key(result, :authoritative) and result.authoritative == true ->
          {:ok, :pass}

        _ ->
          with {:ok, report} <- read(window.scope),
               true <- report.verified,
               :observed <- report.local.state,
               %DateTime{} = since <- report.local[:observed_since],
               true <- not DateTime.before?(window.from, since),
               true <-
                 is_nil(report.local[:last_failure_at]) or
                   DateTime.before?(report.local.last_failure_at, window.from),
               true <-
                 is_nil(report.attribution_failure_at) or
                   DateTime.before?(report.attribution_failure_at, window.from) do
            {:ok, :pass}
          else
            _ -> {:error, :logs_source_coverage_unavailable}
          end
      end

    case qualified do
      {:ok, :pass} ->
        result

      _ ->
        %{
          result
          | validity: :unavailable,
            groups:
              Enum.map(result.groups, fn group ->
                group |> Map.delete(:candidate) |> Map.put(:outcome, :unavailable)
              end)
        }
    end
  end

  def activity(attrs), do: Monitor.Collection.event(:logs, :activity, attrs)

  def result({:ok, _} = result, attrs) do
    if not GroupherServer.Repo.in_transaction?() do
      Monitor.Collection.event(:logs, :success, attrs)
    end

    result
  end

  def result({:error, _} = result, attrs) do
    Monitor.Collection.event(:logs, :failure, Map.put(attrs, :reason, :write_failed))
    result
  end

  def failure(attrs, reason) do
    Monitor.Collection.event(:logs, :failure, Map.put(attrs, :reason, reason))
  end
end
