defmodule GroupherServer.Search.Direct do
  @moduledoc """
  在领域授权根查询上执行直接检索。关键词单独编译，保留结构化条件的完整预算。

      授权范围 -> 关键词和过滤 -> 轻量建议或 Pagi
  """

  import Ecto.Query
  alias GroupherServer.{Pagi, Repo, Search}
  alias Helper.ORM
  alias Helper.ORM.Pagi.{CursorCodec, Order}
  alias Helper.QueryBuilder.SQL

  @doc "从签名游标恢复首次时间。Pagi 仍校验完整排序和请求指纹。"
  def anchor(%{index: false, spec: %{resource: resource}}, ctx, %Pagi.Params.Cursor{after: cursor})
      when is_binary(cursor) and resource in [:artiment, :log] do
    with {:ok, payload} <- CursorCodec.decode(cursor, surface: surface(resource)),
         [time, _] <- String.split(payload.fingerprint, "|", parts: 2),
         {:ok, anchor, 0} <- DateTime.from_iso8601(time) do
      {:ok, %{ctx | anchor: anchor}}
    else
      {:error, _} = error -> error
      _ -> {:error, :cursor_query_mismatch}
    end
  end

  def anchor(_, ctx, _), do: {:ok, ctx}

  @doc "关键词与结构化分支取交集，建议不查询总数。"
  def run(base, branch, ctx, paging, spec) do
    with {:ok, query} <- filter(base, keyword(branch.text, spec.keywords), spec.fields, ctx),
         {:ok, query} <- filter(query, branch.filter, spec.fields, ctx) do
      execute(query, branch, ctx, paging, spec)
    end
  end

  defp keyword("", _), do: nil

  defp keyword(text, fields) do
    {:or, Enum.map(fields, &{:contains, &1, text})}
  end

  @doc "对已经过领域授权的查询应用一个显式结构化条件。"
  def filter(query, nil, _, _), do: {:ok, query}

  def filter(query, tree, fields, ctx) do
    SQL.filter(query, tree, fields, Search.Query.limits(), now: ctx.anchor)
  end

  @doc "对同一授权输入投影各条件的真值，不分页。"
  def project_conditions(query, conditions, fields, ctx) do
    SQL.project_conditions(query, conditions, fields, Search.Query.limits(), ctx.anchor)
  end

  defp execute(query, _, ctx, :suggest, spec) when ctx.suggest_limit in 1..100 do
    ordered =
      case spec[:binding] do
        nil -> order_by(query, [row], desc: row.id)
        name -> order_by(query, [row, {^name, binding}], desc: row.id, desc: binding.id)
      end

    {:ok, Repo.all(limit(ordered, ^ctx.suggest_limit))}
  end

  defp execute(_, _, _, :suggest, _), do: {:error, :budget_exceeded}

  defp execute(query, branch, ctx, params, spec) do
    fields = Map.get(spec, :order_fields, [:id])

    order = %Order{
      fields: fields,
      directions: Enum.map(fields, fn _ -> :desc end),
      cursor_fields: fields
    }

    options = [
      for: spec.schema,
      order: order,
      surface: surface(spec.resource),
      query_fingerprint: fingerprint(branch, ctx)
    ]

    options =
      case ctx.entry do
        {entry, config} when entry in [:list, :monitor] and not is_nil(config) ->
          Keyword.put(options, :config, config)

        _ ->
          options
      end

    ORM.pagi(query, params, options)
  end

  defp surface(resource), do: "search." <> Atom.to_string(resource)

  defp fingerprint(branch, ctx) do
    entry = if is_tuple(ctx.entry), do: elem(ctx.entry, 0), else: ctx.entry
    binding = {branch, ctx.actor, ctx.purpose, entry}
    digest = :crypto.hash(:sha256, :erlang.term_to_binary(binding)) |> Base.encode64()
    DateTime.to_iso8601(ctx.anchor) <> "|" <> digest
  end
end
