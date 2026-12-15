defmodule GroupherServerWeb.Resolvers.Observer.Mcp do
  @moduledoc """
  将平台 Traces 查询映射到 Observer 读取合同。

      平台 GraphQL -> Observer -> Traces 与 Findings
  """
  alias GroupherServer.{CMS, Observer}

  @doc "读取同一快照的总体和按工具统计。"
  def overview(_parent, args, %{context: context}) do
    Observer.mcp_insights_overview(context[:actor], filter(args)) |> present_result()
  end

  @doc "读取具备全局权限的观察者可见的反馈。"
  def feedback(_parent, args, %{context: context}) do
    filters = Map.put(filter(args), :category, args[:category])

    Observer.mcp_feedback_page(context[:actor], filters, Map.take(args, [:first, :after]))
    |> present_result()
  end

  @doc "读取一页平台调用摘要。"
  def page(_parent, args, %{context: context}) do
    Observer.mcp_calls_page(context[:actor], filter(args), Map.take(args, [:first, :after]))
    |> present_result()
  end

  @doc "在同一权限和筛选下读取指定调用。"
  def read(_parent, %{call_id: call_id} = args, %{context: context}) do
    Observer.mcp_call(context[:actor], call_id, filter(args))
    |> present_result()
  end

  @doc "分页读取授予平台权限的请求可见的 MCP 发现。"
  def findings(_parent, args, %{context: context}) do
    with {:ok, :pass} <- Observer.mcp_insights_access(context[:actor]) do
      args
      |> Map.take([:component, :detector, :include_inactive, :sort])
      |> finding_status_filter(args)
      |> Map.merge(finding_page(args))
      |> Map.put(:source, "mcp")
      |> then(&Observer.findings_list(:global, &1))
    end
    |> present_result()
  end

  @doc "读取单项 MCP 发现及原检测窗口。"
  def finding(_parent, %{finding_id: id}, %{context: context}) do
    with {:ok, :pass} <- Observer.mcp_insights_access(context[:actor]) do
      case Observer.finding_detail(:global, id) do
        {:ok, %{source: "mcp"} = result} -> {:ok, result}
        {:ok, _} -> {:ok, nil}
        {:error, :finding_not_found} -> {:ok, nil}
        error -> error
      end
    end
    |> present_result()
  end

  @doc "按原发现的筛选窗口读取 MCP 证据。"
  def evidence(_parent, %{finding_id: id} = args, %{context: context}) do
    with {:ok, :pass} <- Observer.mcp_insights_access(context[:actor]) do
      options =
        args
        |> filter()
        |> Map.merge(finding_page(args))
        |> Map.merge(%{
          source: "mcp",
          snapshot_token: args.snapshot_token,
          review: args[:review] == true,
          history: args[:history] == true
        })

      Observer.finding_evidence(:global, id, options)
    end
    |> present_result()
  end

  @doc "读取平台 MCP 检测均已有完成记录时的最近时间。"
  def latest_analysis(_source, _args, _resolution), do: Observer.mcp_findings_latest_analysis()

  @doc "以乐观版本和当前管理权限提交处置。"
  def update_status(_parent, args, %{context: context}) do
    actor = context[:actor]

    with {:ok, :pass} <- Observer.mcp_insights_manage(actor) do
      action = %{open: :reopen, resolved: :resolve, ignored: :ignore}[args.status]

      Observer.mcp_finding_decide(args.finding_id, actor.user.id, action, %{
        release: args[:release],
        expected_version: args.expected_version
      })
    end
    |> present_result()
  end

  @doc "使用同一观测窗口读取两个发布版本的规则样本。"
  def version_comparison(_parent, args, %{context: context}) do
    with {:ok, :pass} <- Observer.mcp_insights_access(context[:actor]) do
      filter =
        %{from: args[:window_start], until: args[:window_end]}
        |> Map.reject(fn {_key, value} -> is_nil(value) end)

      case Observer.mcp_finding_compare(
             args.finding_id,
             args.baseline_release,
             args.current_release,
             filter
           ) do
        {:ok, comparison} ->
          {:ok,
           %{
             window_start: comparison.window_from,
             window_end: comparison.window_until,
             visible_until: comparison.ingested_before,
             baseline: comparison.before,
             current: comparison.after
           }}

        error ->
          error
      end
    end
    |> present_result()
  end

  @doc "预览指定发现转成反馈或关联产品项时可公开的内容。"
  def product_preview(_parent, args, %{context: context}) do
    Observer.mcp_finding_product_preview(
      context[:actor],
      args.finding_id,
      args.community,
      args.product_type,
      args[:target_ref]
    )
    |> present_result()
  end

  @doc "复验预览和目标授权后提交产品关联。"
  def product_commit(_parent, args, %{context: context}) do
    data = args |> Map.put(:community_slug, args.community) |> Map.delete(:community)
    Observer.mcp_finding_product_commit(context[:actor], data) |> present_result()
  end

  @doc "平台发现详情按当前读取权限返回已保存的产品关联。"
  def product_links(%{finding_id: id}, _args, _resolution) do
    Absinthe.Resolution.Helpers.batch({__MODULE__, :product_link_batch}, id, fn
      {:ok, by_finding} -> {:ok, Map.get(by_finding, id, [])}
      error -> present_result(error)
    end)
  end

  @doc "将一个 GraphQL 请求内已授权的发现合并为一次关联查询。"
  def product_link_batch(_configuration, ids), do: Observer.mcp_finding_product_links(ids)

  @doc "将产品类型映射到 GraphQL 的固定枚举。"
  def product_type(%{product_type: type}, _, _) when type in [:feedback_post, "feedback_post"] do
    {:ok, :feedback_post}
  end

  def product_type(%{product_type: type}, _, _) when type in [:roadmap, "roadmap"] do
    {:ok, :roadmap}
  end

  def product_type(%{product_type: type}, _, _) when type in [:changelog, "changelog"] do
    {:ok, :changelog}
  end

  @doc "将持久化的处置值映射到 GraphQL 枚举。"
  def finding_status(%{status: "resolved"}, _, _), do: {:ok, :resolved}
  def finding_status(%{status: "ignored"}, _, _), do: {:ok, :ignored}
  def finding_status(_, _, _), do: {:ok, :open}

  defp finding_status_filter(options, %{status: status})
       when is_atom(status) and not is_nil(status) do
    Map.put(options, :status, Atom.to_string(status))
  end

  defp finding_status_filter(options, _), do: options

  defp filter(args), do: Map.get(args, :filter) || %{}

  defp finding_page(args) do
    %{first: args[:first], cursor: args[:after]}
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp present_result({:ok, value}), do: {:ok, value}

  defp present_result({:error, :permission_denied}) do
    {:error, CMS.permission_denied_error()}
  end

  defp present_result({:error, :finding_not_found}) do
    {:error, %{message: "MCP finding not found.", extensions: %{code: "mcp_finding_not_found"}}}
  end

  defp present_result({:error, :mcp_finding_not_found}) do
    present_result({:error, :finding_not_found})
  end

  defp present_result({:error, :mcp_product_target_not_found}) do
    {:error,
     %{
       message: "The target does not exist in the selected community.",
       extensions: %{code: "mcp_product_target_not_found"}
     }}
  end

  defp present_result({:error, :invalid_mcp_product_preview}) do
    {:error,
     %{
       message: "Create a new preview before submitting this association.",
       extensions: %{code: "invalid_mcp_product_preview"}
     }}
  end

  defp present_result({:error, %{message: _} = error}), do: {:error, error}

  defp present_result({:error, reason})
       when reason in [:finding_disposition_conflict, :finding_recurrence_unverified] do
    {:error,
     %{
       message:
         "The finding state or recurrence changed. Refresh and review the latest evidence.",
       extensions: %{code: Atom.to_string(reason)}
     }}
  end

  defp present_result({:error, reason})
       when reason in [:finding_snapshot_stale, :invalid_finding_cursor] do
    {:error,
     %{
       message: "Refresh the finding and its evidence.",
       extensions: %{code: Atom.to_string(reason)}
     }}
  end

  defp present_result({:error, reason})
       when reason in [
              :invalid_mcp_call_filter,
              :invalid_finding_filter,
              :invalid_finding_page_size,
              :invalid_finding_sort,
              :invalid_finding_id,
              :invalid_finding_decision,
              :invalid_finding_release_comparison,
              :invalid_detector_window
            ] do
    {:error,
     %{
       message: "Invalid MCP Insights filter or cursor.",
       extensions: %{code: "invalid_mcp_insights_filter"}
     }}
  end

  defp present_result({:error, _}), do: {:error, GroupherServerWeb.ErrorCat.unexpected_error()}

  @doc "从已采集的白名单摘要返回公开字段。"
  def summary(%{summary: %{} = summary}, _, _) do
    {:ok,
     %{
       days: summary["days"],
       dimension: summary["dimension"],
       received: summary["received"],
       allowed: summary["allowed"]
     }}
  end

  def summary(_, _, _), do: {:ok, nil}
end
