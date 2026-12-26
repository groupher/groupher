defmodule GroupherServer.Search.Execution do
  @moduledoc """
  完整校验后分派领域查询和索引。建议按来源隔离执行错误。

      可信上下文 -> 校验所有分支 -> run 单页或 suggest 分组
  """

  alias GroupherServer.{Pagi, Search}
  alias Pagi.Params
  alias Search.{Ctx, Index, Pagination, Plan, Query, Registry}
  alias Helper.ORM.Pagi.{Config, Page}

  @doc "返回当前身份可使用的资源及逐社区能力。"
  def capabilities(%Ctx{} = ctx) do
    with {:ok, scopes} <- Registry.discover(ctx, Map.keys(ctx.registry)) do
      {:ok, Map.reject(scopes, fn {_, values} -> values == [] end)}
    end
  end

  @doc "单来源执行，直接路径透传 nil，索引路径独立校验 Cursor。"
  def run(input, %Ctx{} = ctx, pagi) do
    ctx = start(ctx)

    with {:ok, query} <- Query.decode(input),
         {:ok, [plan]} <- Plan.build(query, ctx, :run),
         {:ok, page} <- prepare(plan, ctx, pagi),
         {:ok, ctx} <- ready(ctx) do
      case execute(plan, ctx, page) do
        {:ok, _} = result -> checked(result, ctx)
        error -> error
      end
    else
      {:error, reason} -> denied(input, ctx, reason)
    end
  end

  defp prepare(%{index: true}, _, pagi), do: Pagination.prepare(:index, pagi)

  defp prepare(plan, ctx, pagi) do
    with {:ok, page} <- Pagination.prepare(ctx.entry, pagi) do
      api =
        case page.params do
          %Params.Cursor{} -> :cursor
          %Params.Offset{} -> :offset
          nil -> (page.config || Config.default()).api
        end

      if api in plan.spec.modes, do: {:ok, page}, else: {:error, :unsupported_pagination}
    end
  end

  @doc "只有所有分支通过校验才执行。保留来源顺序及空组。"
  def suggest(input, %Ctx{} = ctx) do
    ctx = start(ctx)

    with {:ok, query} <- Query.decode(input),
         {:ok, plans} <- Plan.build(query, ctx, :suggest) do
      {:ok, Enum.map(plans, &group(&1, ctx))}
    else
      {:error, reason} -> denied(input, ctx, reason)
    end
  end

  defp start(ctx) do
    %{
      ctx
      | anchor: DateTime.utc_now(),
        deadline: System.monotonic_time(:millisecond) + ctx.timeout_ms
    }
  end

  defp ready(ctx) do
    if System.monotonic_time(:millisecond) < ctx.deadline do
      {:ok, ctx}
    else
      {:error, :budget_exceeded}
    end
  end

  defp checked(result, ctx) do
    with {:ok, _} <- ready(ctx), do: result
  end

  defp group(plan, ctx) do
    result =
      with {:ok, _} <- ready(ctx) do
        case plan do
          %{query: %{scopes: []}} -> {:ok, []}
          %{index: true} -> Index.run(plan, ctx, nil)
          _ -> plan.spec.provider.suggest(plan.query, ctx)
        end
      end

    case checked(result, ctx) do
      {:ok, hits} when is_list(hits) ->
        %{resource: plan.spec.resource, hits: Enum.take(hits, ctx.suggest_limit)}

      {:error, :budget_exceeded} ->
        %{resource: plan.spec.resource, error: :budget_exceeded}

      _ ->
        %{resource: plan.spec.resource, error: :source_unavailable}
    end
  end

  defp execute(%{index: true} = plan, ctx, page), do: Index.run(plan, ctx, page.params)
  defp execute(%{query: %{scopes: []}}, _, page), do: empty(page)
  defp execute(plan, ctx, page), do: plan.spec.provider.search(plan.query, ctx, page.params)

  defp empty(page) do
    config = page.config || Config.default()

    with {:ok, params} <-
           Pagi.validate(page.params, config, not is_nil(page.config)) do
      case params do
        %Params.Cursor{} ->
          {:ok,
           %Page.Cursor{
             entries: [],
             start_cursor: nil,
             end_cursor: nil,
             has_previous_page: false,
             has_next_page: false
           }}

        %Params.Offset{} ->
          {:ok,
           %Page.Offset{
             entries: [],
             page: params.page,
             size: params.size,
             total_count: 0,
             total_pages: 0,
             has_previous_page: false,
             has_next_page: false
           }}
      end
    end
  end

  defp denied(input, ctx, reason) do
    names =
      case Query.decode(input) do
        {:ok, query} -> Enum.map(query.sources, & &1["resource"])
        _ -> []
      end

    audit =
      Enum.find(ctx.registry, fn {name, spec} ->
        spec.audit and (name in names or match?({:monitor, _}, ctx.entry))
      end)

    case audit do
      nil ->
        {:error, reason}

      {_, spec} ->
        with {:ok, _} <- spec.provider.audit_denied(ctx, reason), do: {:error, reason}
    end
  end
end
