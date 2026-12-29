defmodule GroupherServerWeb.Schema.PublicContract do
  @moduledoc """
  Schema -> Action -> 渠道

  从编译后的根字段和 Passport 声明派生外部准入、签发选项与导出元数据。
  公开资源须显式标记公开视图及社区定位。身份操作只允许本人。
  """
  alias Absinthe.Type
  alias GroupherServerWeb.Middleware.Passport

  def action!(root, field, middleware) do
    case Type.meta(field, :public_contract) do
      nil -> nil
      true -> declaration!(root, field, middleware).action
      _ -> invalid!(root, field)
    end
  end

  def declaration!(root, field, middleware) do
    actions = for {{Passport, :call}, opts} <- middleware, do: opts[:action]

    {scope, action, locator} =
      case {Type.meta(field, :public_access), actions} do
        {nil, [action]} ->
          {:community, action, [:community]}

        {:identity, []} when root == :query ->
          {:identity, "identity.read", []}

        {[scope: scope, action: action, locator: locator], []}
        when root == :query and scope in [:community, :public] ->
          {scope, action, locator}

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
      action: action,
      locator: locator,
      effect: if(root == :mutation, do: :write, else: :read),
      limits: limits(Type.meta(field, :public_limits) || []),
      profile: Type.meta(field, :public_profile) || :delegated
    }
  end

  defp limits([]), do: %{}

  defp limits(rules) do
    if Keyword.keyword?(rules) do
      Map.new(rules, fn {key, value} -> {key, limits(value)} end)
    else
      rules
    end
  end

  defp invalid!(root, field) do
    raise ArgumentError, "invalid public contract: #{root}.#{field.identifier}"
  end

  def api_field_action(root, field, schema) do
    if Type.meta(field, :public_contract) == true do
      entry = declaration!(root, field, expanded_middleware(field, schema))
      if admitted?(entry, :api, :manual), do: entry.action
    end
  end

  def operations(schema) do
    for root <- [:query, :mutation],
        type = Absinthe.Schema.lookup_type(schema, root),
        not is_nil(type),
        {id, field} <- type.fields,
        Type.meta(field, :public_contract) == true,
        into: %{} do
      {{root, id}, declaration!(root, field, expanded_middleware(field, schema))}
    end
  end

  def grant_options(schema, mode \\ :api, type \\ :manual) do
    for(
      {_, operation} <- operations(schema),
      operation.scope != :identity,
      admitted?(operation, mode, type),
      do: operation.action
    )
    |> Enum.uniq()
    |> Enum.sort()
  end

  def admitted?(%{effect: :read, scope: scope, profile: :reporting}, :api, :manual) do
    scope != :identity
  end

  def admitted?(%{profile: :experiment, effect: :read}, :mcp, type)
      when type in [:manual, :oauth] do
    Application.get_env(:groupher_server, :mcp_discovery_experiment, false)
  end

  def admitted?(%{profile: :experiment}, _, _), do: false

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
