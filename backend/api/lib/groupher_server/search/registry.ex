defmodule GroupherServer.Search.Registry do
  @moduledoc """
  启动时从可信领域根门面建立只读注册表，身份和模块状态每次请求重新发现。

      领域声明 -> 静态校验 -> 按领域一次批量发现 -> 有效组合
  """

  alias GroupherServer.Search
  alias Search.Ctx

  @ops %{
    enum: [:eq, :in],
    reference: [:eq, :in],
    integer: [:eq, :gt, :gte, :lt, :lte],
    float: [:eq, :gt, :gte, :lt, :lte],
    utc_datetime: [:eq, :gt, :gte, :lt, :lte, :within],
    text: [:contains, :prefix],
    boolean: [:eq]
  }

  @doc "同一资源只允许一个声明，拒绝不完整的回调和能力。"
  def build(providers) when is_list(providers) do
    Enum.reduce_while(providers, {:ok, %{}}, fn provider, {:ok, registry} ->
      with true <- is_atom(provider) and Code.ensure_loaded?(provider),
           true <- function_exported?(provider, :search_resources, 0),
           [_ | _] = declarations <- provider.search_resources(),
           {:ok, registry} <- register(declarations, provider, registry) do
        {:cont, {:ok, registry}}
      else
        {:error, _} = error -> {:halt, error}
        _ -> {:halt, {:error, :invalid_provider}}
      end
    end)
  end

  def build(_), do: {:error, :invalid_provider}

  defp register(declarations, provider, registry) do
    Enum.reduce_while(declarations, {:ok, registry}, fn declaration, {:ok, acc} ->
      with {:ok, spec} <- validate(declaration, provider),
           name = Atom.to_string(spec.resource),
           false <- Map.has_key?(acc, name) do
        {:cont, {:ok, Map.put(acc, name, spec)}}
      else
        true -> {:halt, {:error, :duplicate_resource}}
        error -> {:halt, error}
      end
    end)
  end

  defp validate(
         %{resource: resource, fields: fields, sorts: sorts, default_sort: default} = spec,
         provider
       )
       when is_atom(resource) and resource not in [nil, true, false] and is_map(fields) and
              is_list(sorts) do
    spec =
      Map.merge(
        %{
          index: false,
          structured_only: false,
          suggest: false,
          browse: false,
          scoped: true,
          audit: false,
          dimensions: [],
          modes: [:offset, :cursor]
        },
        spec
      )

    callbacks = [search_capabilities: 1, search: 3]

    callbacks =
      if spec.index == true, do: callbacks ++ [scan_keys: 2, documents: 2], else: callbacks

    callbacks = if spec.suggest == true, do: callbacks ++ [suggest: 2], else: callbacks
    callbacks = if spec.audit == true, do: callbacks ++ [audit_denied: 2], else: callbacks

    cond do
      not Enum.all?(
        [spec.index, spec.structured_only, spec.suggest, spec.browse, spec.scoped, spec.audit],
        &is_boolean/1
      ) ->
        {:error, :invalid_declaration}

      spec.audit and spec.suggest ->
        {:error, :invalid_declaration}

      spec.structured_only and spec.index ->
        {:error, :invalid_declaration}

      not is_list(spec.modes) or spec.modes == [] or spec.modes -- [:offset, :cursor] != [] ->
        {:error, :invalid_declaration}

      spec.index and not engine?(spec[:engine]) ->
        {:error, :missing_callback}

      not Enum.all?(fields, &valid_field?/1) ->
        {:error, :invalid_declaration}

      not valid_dimensions?(spec) ->
        {:error, :invalid_declaration}

      not Enum.all?(sorts, &valid_sort?/1) or default not in sorts or
          elem(default, 0) == :relevance ->
        {:error, :invalid_declaration}

      not Enum.all?(callbacks, fn {fun, arity} -> function_exported?(provider, fun, arity) end) ->
        {:error, :missing_callback}

      true ->
        {:ok, Map.put(spec, :provider, provider)}
    end
  end

  defp validate(_, _), do: {:error, :invalid_declaration}

  defp valid_dimensions?(%{dimensions: dimensions, fields: fields, resource: resource})
       when is_list(dimensions) do
    required = if resource == :artiment, do: [:type, :thread], else: []

    required -- dimensions == [] and Enum.uniq(dimensions) == dimensions and
      Enum.all?(dimensions, &match?(%{type: :enum}, fields[&1]))
  end

  defp valid_dimensions?(_), do: false

  defp engine?(module) do
    is_atom(module) and Code.ensure_loaded?(module) and function_exported?(module, :fetch, 4) and
      function_exported?(module, :version, 0)
  end

  defp valid_sort?({field, direction}) do
    is_atom(field) and field not in [nil, true, false] and direction in [:asc, :desc]
  end

  defp valid_sort?(_), do: false

  defp valid_field?({name, %{type: type, ops: [_ | _] = ops, nullable: nullable} = field})
       when is_atom(name) and name not in [nil, true, false] and is_boolean(nullable) and
              is_map_key(@ops, type) do
    allowed = if nullable, do: [:is_null | @ops[type]], else: @ops[type]
    ops -- allowed == [] and valid_type?(type, field)
  end

  defp valid_field?(_), do: false

  defp valid_type?(:enum, %{values: [_ | _] = values}) do
    Enum.all?(values, &(is_atom(&1) and &1 not in [nil, true, false]))
  end

  defp valid_type?(:reference, %{value_type: type}), do: type in [:integer, :string]
  defp valid_type?(type, _), do: type not in [:enum, :reference]

  @doc "同一领域一次发现，按请求身份和入口限制返回能力。"
  def discover(%Ctx{} = ctx, names) do
    specs = Map.take(ctx.registry, names)

    specs
    |> Map.values()
    |> Enum.group_by(& &1.provider)
    |> Enum.reduce_while({:ok, %{}}, fn {provider, resources}, {:ok, acc} ->
      case provider.search_capabilities(ctx) do
        {:ok, capabilities} when is_map(capabilities) ->
          result =
            Map.new(resources, fn spec ->
              scopes = Map.get(capabilities, spec.resource, [])
              {spec.resource, Enum.filter(scopes, &visible?(&1, spec, ctx))}
            end)

          {:cont, {:ok, Map.merge(acc, result)}}

        {:error, _} = error ->
          {:halt, error}

        _ ->
          {:halt, {:error, :source_unavailable}}
      end
    end)
  end

  defp visible?(
         %{community: community, selectors: selectors, fields: fields, sorts: sorts},
         spec,
         ctx
       )
       when is_map(selectors) and is_map(fields) and is_list(sorts) do
    allowed =
      cond do
        spec.audit and ctx.monitor_scope == :global -> is_nil(community)
        spec.scoped -> community in ctx.communities
        true -> is_nil(community)
      end

    allowed = allowed and spec.audit == match?({:monitor, _}, ctx.entry)

    allowed and Enum.sort(Map.keys(selectors)) == Enum.sort(spec.dimensions) and
      sorts -- spec.sorts == [] and
      Enum.all?(selectors, fn {key, value} ->
        case spec.fields[key] do
          %{type: :enum, values: values} -> value in values
          _ -> false
        end
      end) and
      Enum.all?(fields, fn {field, ops} ->
        is_list(ops) and Map.has_key?(spec.fields, field) and ops -- spec.fields[field].ops == []
      end)
  end

  defp visible?(_, _, _), do: false
end
