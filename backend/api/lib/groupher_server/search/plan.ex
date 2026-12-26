defmodule GroupherServer.Search.Plan do
  @moduledoc """
  执行前一次性校验所有分支，保留各来源的合法社区和类型组合。

      查询 -> 批量发现 -> 条件、排序和范围校验 -> 有序执行计划
  """

  alias GroupherServer.Search
  alias Search.{Filter, Registry}

  @doc "每次执行重新发现，禁止用上次 UI 发现结果代替本次授权。"
  def build(query, ctx, action) do
    names = Enum.map(query.sources, & &1["resource"])

    with true <- action == :suggest or length(names) == 1,
         true <- action != :suggest or query.sort == [],
         true <- Enum.all?(names, &Map.has_key?(ctx.registry, &1)),
         {:ok, scopes} <- Registry.discover(ctx, names) do
      Enum.reduce_while(query.sources, {:ok, []}, fn source, {:ok, acc} ->
        spec = ctx.registry[source["resource"]]

        case branch(query, source, spec, scopes[spec.resource], ctx, action) do
          {:ok, plan} -> {:cont, {:ok, [plan | acc]}}
          error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, plans} -> {:ok, Enum.reverse(plans)}
        error -> error
      end
    else
      false -> {:error, :invalid_query}
      error -> error
    end
  end

  defp branch(query, source, spec, scopes, ctx, action) do
    index = spec.index and query.text != ""

    with {:ok, tree} <- Filter.bind(source["filter"], spec.fields, ctx.actor),
         {:ok, sort} <- sort(query, spec, index),
         {:ok, scopes} <- scope(scopes, tree, query.communities, spec, sort, index) do
      cond do
        Map.get(spec, :structured_only, false) and query.text != "" ->
          {:error, :capability_unavailable}

        action == :suggest and not spec.suggest ->
          {:error, :capability_unavailable}

        query.text == "" and is_nil(tree) and not spec.browse ->
          {:error, :filter_required}

        true ->
          branch = %{
            resource: spec.resource,
            text: query.text,
            filter: tree,
            sort: sort,
            scopes: scopes
          }

          {:ok, %{spec: spec, query: branch, index: index}}
      end
    end
  end

  defp scope(scopes, tree, communities, spec, sort, index) do
    applicable = Enum.filter(scopes, &Filter.possible?(tree, &1.selectors))

    selected =
      if is_nil(communities),
        do: applicable,
        else: Enum.filter(applicable, &(&1.community in communities))

    checked = if communities == [], do: applicable, else: selected

    cond do
      spec.audit and communities not in [nil, []] and
          communities != Enum.map(applicable, & &1.community) ->
        {:error, :capability_unavailable}

      not spec.scoped and not is_nil(communities) ->
        {:error, :capability_unavailable}

      checked == [] ->
        {:error, :capability_unavailable}

      Map.get(spec, :structured_only, false) and
          length(Enum.uniq_by(checked, & &1.selectors)) > 1 ->
        {:error, :capability_unavailable}

      not Enum.all?(checked, &Filter.supported?(tree, &1.fields)) ->
        {:error, :invalid_filter}

      not index and not Enum.all?(checked, &(sort -- &1.sorts == [])) ->
        {:error, :unsupported_sort}

      true ->
        {:ok, selected}
    end
  end

  defp sort(%{sort: sort}, _, true) do
    if sort in [[], [%{"field" => "relevance", "direction" => "desc"}]] do
      {:ok, [relevance: :desc]}
    else
      {:error, :unsupported_sort}
    end
  end

  defp sort(%{sort: []}, spec, false), do: {:ok, [spec.default_sort]}

  defp sort(query, spec, false) do
    keys =
      Enum.map(query.sort, fn item ->
        Enum.find(spec.sorts, fn {field, direction} ->
          Atom.to_string(field) == item["field"] and
            Atom.to_string(direction) == item["direction"]
        end)
      end)

    if nil in keys or (query.text == "" and Keyword.has_key?(keys, :relevance)) do
      {:error, :unsupported_sort}
    else
      {:ok, keys}
    end
  end
end
