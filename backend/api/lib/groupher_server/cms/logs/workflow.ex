defmodule GroupherServer.CMS.Logs.Workflow do
  @moduledoc """
  验证社区和操作者对应的日志读取权限后，将筛选交给 Observer。

      GraphQL -> CMS Passport admission -> Observer
  """

  alias GroupherServer.{Auth, CMS, Observer}
  alias Auth.Actor

  @doc "用与 Events 相同的社区权限读取发现及证据。"
  def findings(community, actor, action, options, scope) do
    case authorize(community, actor, options, scope) do
      {:ok, :pass} ->
        result = finding({:community, community.id}, action, options)
        outcome = if match?({:ok, _}, result), do: "allowed", else: "invalid"
        Observer.diagnostic_read_audit(community.id, actor_id(actor), action, options, outcome)
        result

      {:error, reason} ->
        Observer.diagnostic_read_denied(community.id, actor_id(actor), action, options)
        {:error, reason}
    end
  end

  defp finding(scope, :findings_list, options) do
    Observer.findings_list(scope, Map.put(options, :source, "logs"))
  end

  defp finding(scope, :finding_detail, %{finding_id: id}) do
    case Observer.finding_detail(scope, id) do
      {:ok, %{source: "logs"} = finding} -> {:ok, finding}
      {:ok, _} -> {:ok, nil}
      result -> visible_finding(result)
    end
  end

  defp finding(scope, :finding_evidence, %{finding_id: id} = options) do
    options =
      options
      |> Map.put(:receipt_outcomes, &CMS.Command.Receipt.Outcomes.read/2)
      |> Map.put(:source, "logs")

    visible_finding(Observer.finding_evidence(scope, id, options))
  end

  defp visible_finding({:error, :finding_not_found}), do: {:ok, nil}
  defp visible_finding(result), do: result

  @doc "授权读取社区诊断记录，并保留对外错误合同。"
  def read(community, actor, action, filter, scope) do
    case authorize(community, actor, filter, scope) do
      {:ok, :pass} ->
        case Observer.diagnostic_read(community.id, actor_id(actor), action, filter) do
          {:error, :invalid_log_time_window} -> {:error, CMS.ErrorCat.invalid_log_time_window()}
          {:error, :invalid_log_filter} -> {:error, CMS.ErrorCat.invalid_log_filter()}
          result -> result
        end

      {:error, reason} ->
        Observer.diagnostic_read_denied(community.id, actor_id(actor), action, filter)
        {:error, reason}
    end
  end

  defp authorize(community, actor, filter, scope) do
    case Observer.community_logs_access(actor, community.id, scope, filter[:login]) do
      {:ok, :pass} ->
        {:ok, :pass}

      {:error, :permission_denied} ->
        {:error, CMS.Gate.PassportAccess.ErrorCat.permission_denied()}
    end
  end

  defp actor_id(%Actor{user: %{id: id}}), do: id
  defp actor_id(%{id: id}), do: id
  defp actor_id(_), do: nil
end
