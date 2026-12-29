defmodule GroupherServer.Monitor.Logs.Search do
  @moduledoc """
  以可信入口固定单个社区或平台范围。执行前重读 Passport，读写审计由 Monitor 所有。

      可信范围 -> 当前授权 -> 日志窗口与过滤 -> 游标与审计
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Monitor, Passport, Search}
  alias Monitor.Logs.{Persist, Query}
  alias Monitor.Logs.Model.Event

  @fields %{
    event: %{
      type: :text,
      nullable: false,
      ops: [:prefix, :contains],
      source: {:field, :event, :event}
    },
    level: %{
      type: :text,
      nullable: false,
      ops: [:prefix, :contains],
      source: {:field, :event, :level}
    },
    duration_ms: %{
      type: :integer,
      nullable: true,
      ops: [:eq, :gt, :gte, :lt, :lte, :is_null],
      source: {:field, :event, :duration_ms}
    },
    occurred_at: %{
      type: :utc_datetime,
      nullable: false,
      ops: [:gte, :lt],
      source: {:field, :event, :occurred_at}
    }
  }
  @specification %{
    resource: :log,
    audit: true,
    modes: [:cursor],
    fields: @fields,
    keywords: [:event],
    schema: Event,
    sorts: [occurred_at: :desc],
    default_sort: {:occurred_at, :desc},
    order_fields: [:occurred_at, :event_id]
  }

  @doc "日志只支持固定入口的 Cursor，禁用建议。"
  def search_resources, do: [@specification]

  @doc "只暴露当前授权范围内的日志字段。"
  def search_capabilities(ctx) do
    case authorize(ctx) do
      {:ok, _, ref} ->
        fields = Map.new(@fields, fn {key, spec} -> {key, spec.ops} end)
        scope = %{community: ref, selectors: %{}, fields: fields, sorts: @specification.sorts}
        {:ok, %{log: [scope]}}

      {:error, _} ->
        {:ok, %{log: []}}
    end
  end

  @doc "查询固定范围内的日志事件，同一操作记录一次审计。"
  def search(query, ctx, pagi), do: search(query, ctx, pagi, &postgres/4)

  @doc "存储只接收已授权范围，授权与审计留在调用边界。"
  def search(%{resource: :log, scopes: [%{community: ref}]} = query, ctx, pagi, read)
      when is_function(read, 4) do
    case authorize(ctx) do
      {:ok, range, ^ref} ->
        result = read.(range, query, ctx, pagi)
        outcome = if match?({:ok, _}, result), do: "allowed", else: "invalid"
        with {:ok, _} <- audit(range, ctx, outcome), do: result

      _ ->
        deny(ctx)
    end
  end

  def search(_, ctx, _, _), do: deny(ctx)

  @doc "拒绝审计不保留外部输入或未经授权的社区。"
  def audit_denied(ctx, _reason), do: audit(:global, ctx, "denied")

  defp deny(ctx) do
    with {:ok, _} <- audit_denied(ctx, :permission_denied), do: {:error, :permission_denied}
  end

  defp audit(range, ctx, outcome) do
    id = if range == :global, do: nil, else: range
    actor_id = if is_integer(ctx.actor), do: ctx.actor, else: nil
    Persist.audit(id, actor_id, :list, %{}, outcome)
  end

  defp authorize(%Search.Ctx{entry: {:monitor, _}, purpose: :monitor, actor: id} = ctx)
       when id in 1..9_223_372_036_854_775_807 do
    with {:ok, actor} <- Accounts.front_desk_fresh_user(id) do
      permitted(ctx, actor)
    end
  end

  defp authorize(_), do: {:error, :permission_denied}

  defp permitted(%{monitor_scope: :global}, actor) do
    with {:ok, scope} <- Passport.global_scope(actor),
         {:ok, :pass} <- Monitor.Gate.read_access(actor, :global, "logs", scope) do
      {:ok, :global, nil}
    end
  end

  defp permitted(%{monitor_scope: {:community, ref}, communities: refs}, actor) do
    with true <- is_binary(ref) and ref in refs,
         {:ok, {id, scope}} <- CMS.log_search_scope(actor, ref),
         {:ok, :pass} <-
           Monitor.Gate.read_access(actor, {:community, id}, "logs", scope) do
      {:ok, id, ref}
    else
      _ -> {:error, :permission_denied}
    end
  end

  defp permitted(_, _), do: {:error, :permission_denied}

  defp postgres(range, query, ctx, pagi) do
    anchor = ctx.anchor
    days = min(7, Application.fetch_env!(:groupher_server, :logger_retention_days))
    since = DateTime.add(anchor, -days, :day)

    base =
      from(e in Query.scoped(range, %{}),
        where: e.occurred_at >= ^since and e.occurred_at < ^anchor,
        select: map(e, [:event_id, :community_id, :occurred_at, :event, :level, :duration_ms])
      )

    Search.direct(base, query, ctx, pagi, @specification)
  end
end
