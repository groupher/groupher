defmodule GroupherServerWeb.Schema.PublicContract do
  @moduledoc """
  Schema -> Action -> 渠道

  从编译后的根字段和 Passport 声明派生外部准入、签发选项与导出元数据。
  公开资源须显式标记公开视图及社区定位。身份操作只允许本人。
  """
  alias Absinthe.Type
  alias GroupherServerWeb.Middleware.Passport

  def action!(root, field, middleware) do
    case Type.meta(field, :open) do
      nil -> nil
      true -> declaration!(root, field, middleware).action
      _ -> invalid!(root, field)
    end
  end

  def declaration!(root, field, middleware) do
    passports = for {{Passport, :call}, opts} <- middleware, do: opts
    visibility = Type.meta(field, :visibility)

    {scope, action, locator} =
      case {root, visibility, passports} do
        {:query, :identity, [:identity]} ->
          {:identity, "identity.read", []}

        {root, visibility, [opts]}
        when root in [:query, :mutation] and visibility in [nil, :internal] and is_list(opts) ->
          action = opts[:action]
          locator = Keyword.get(opts, :locator, [:community])
          public? = opts[:public] == true

          if (public? and (root != :query or visibility == :internal)) or
               (visibility == :internal and root != :query) do
            invalid!(root, field)
          end

          {if(public?, do: :public, else: :community), action, locator}

        _ ->
          invalid!(root, field)
      end

    if scope != :identity do
      unless match?(
               {:ok, %{scope: :community, grantable: true}},
               GroupherServer.Passport.action(action)
             ) and
               match?([_ | _], locator) and Map.has_key?(field.args, hd(locator)) do
        invalid!(root, field)
      end
    end

    %{
      scope: scope,
      visibility: visibility || :public,
      action: action,
      locator: locator,
      effect: if(root == :mutation, do: :write, else: :read),
      experiment: Type.meta(field, :experiment) == true
    }
  end

  defp invalid!(root, field) do
    raise ArgumentError, "invalid public contract: #{root}.#{field.identifier}"
  end

  def api_field_action(root, field, schema) do
    if Type.meta(field, :open) == true do
      entry = declaration!(root, field, expanded_middleware(field, schema))
      if admitted?(entry, :api, :manual), do: entry.action
    end
  end

  def operations(schema) do
    for root <- [:query, :mutation],
        type = Absinthe.Schema.lookup_type(schema, root),
        not is_nil(type),
        {id, field} <- type.fields,
        Type.meta(field, :open) == true,
        into: %{} do
      entry = declaration!(root, field, expanded_middleware(field, schema))

      if entry.scope != :identity and not valid_locator?(schema, field.args, entry.locator) do
        invalid!(root, field)
      end

      {{root, id}, entry}
    end
  end

  defp valid_locator?(schema, fields, [key | rest]) do
    case fields[key] do
      nil ->
        false

      field ->
        case Absinthe.Schema.lookup_type(schema, field.type) do
          %Type.Scalar{identifier: :string} -> rest == []
          %Type.InputObject{fields: nested} -> valid_locator?(schema, nested, rest)
          _ -> false
        end
    end
  end

  defp valid_locator?(_, _, []), do: false

  def grant_options(schema, mode \\ :api, type \\ :manual) do
    for(
      {_, operation} <- operations(schema),
      operation.scope != :identity,
      not operation.experiment,
      admitted?(operation, mode, type),
      do: operation.action
    )
    |> Enum.uniq()
    |> Enum.sort()
  end

  def admitted?(%{experiment: true, effect: :read}, :mcp, type)
      when type in [:manual, :oauth] do
    Application.get_env(:groupher_server, :mcp_discovery_experiment, false)
  end

  def admitted?(%{experiment: true}, _, _), do: false

  def admitted?(%{effect: effect}, :api, :manual) when effect in [:read, :write], do: true

  def admitted?(%{effect: :read}, :mcp, type) when type in [:manual, :oauth], do: true

  def admitted?(%{effect: :write}, :mcp, :manual) do
    Application.get_env(:groupher_server, :mcp_manual_commands_enabled, false)
  end

  def admitted?(_, _, _), do: false

  defp expanded_middleware(%{middleware: [{{Absinthe.Middleware, :shim}, _}] = chain}, schema) do
    Absinthe.Middleware.unshim(chain, schema)
  end

  defp expanded_middleware(field, _schema), do: field.middleware
end
