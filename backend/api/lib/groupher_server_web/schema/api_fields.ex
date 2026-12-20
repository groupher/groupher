defmodule GroupherServerWeb.Schema.ApiFields do
  @moduledoc """
  Reads the API grant from the Passport declaration on an opted-in GraphQL root field.

      Schema declaration -> runtime admission and credential issuance
  """
  alias GroupherServerWeb.Middleware.Passport

  @doc "Returns the sole grant declared by the Passport middleware on an API root field."
  def action!(root, field, middleware) do
    case Absinthe.Type.meta(field, :api) do
      nil ->
        nil

      true ->
        actions =
          for {{Passport, :call}, opts} <- middleware,
              do: opts[:action]

        with [action] <- actions,
             {:ok, %{scope: :community, grantable: true}} <-
               GroupherServer.Passport.action(action) do
          action
        else
          _ ->
            raise ArgumentError,
                  "#{root}.#{field.identifier} requires exactly one grantable community Passport action"
        end

      _ ->
        raise ArgumentError, "invalid API marker on #{root}.#{field.identifier}"
    end
  end

  @doc "读取已投影根字段的服务端准入声明，不使用客户端操作名。"
  def field_action(root, field, schema) do
    action!(root, field, expanded_middleware(field, schema))
  end

  @doc "Lists the grants used by the explicitly open query and mutation fields."
  def grant_options(schema) do
    for root <- [:query, :mutation],
        {_key, field} <- Absinthe.Schema.lookup_type(schema, root).fields,
        Absinthe.Type.meta(field, :api) != nil do
      action!(root, field, expanded_middleware(field, schema))
    end
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp expanded_middleware(%{middleware: [{{Absinthe.Middleware, :shim}, _}] = chain}, schema) do
    Absinthe.Middleware.unshim(chain, schema)
  end

  defp expanded_middleware(field, _schema), do: field.middleware
end
