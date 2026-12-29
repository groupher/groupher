defmodule GroupherServerWeb.McpGraphqlContext do
  @moduledoc """
  Authenticates the MCP-only GraphQL transport before Absinthe execution.

      MCP Bearer credential -> verified authorization -> public operation context
  """
  import Plug.Conn

  alias GroupherServer.{Accounts, Auth}
  alias GroupherServerWeb.{CredentialAccess, Schema.PublicContract}
  alias GroupherServerWeb.McpGraphql.{Observation, Policy}
  alias GroupherServerWeb.ServiceAuth.Verifier

  def init(opts), do: opts

  def call(conn, _) do
    conn = fetch_query_params(conn)

    with true <- Application.get_env(:groupher_server, :mcp_graphql_enabled, false),
         {:ok, :post} <- post_method(conn),
         {:ok, raw_token} <- bearer_token(get_req_header(conn, "authorization")),
         {:ok, credential} <- verify_credential(raw_token) do
      conn = Observation.identify(conn, raw_token, credential.user)
      Logger.metadata(credential_id: credential.id, user_id: credential.user_id)

      case admit_operation(conn.params, credential) do
        {:ok, action, community, kind} ->
          conn = Observation.community(conn, credential.grants, community)

          case Policy.admit(credential, community, kind) do
            {:ok, :pass} ->
              Absinthe.Plug.put_options(conn,
                context: %{
                  cur_user: credential.user,
                  credential: credential,
                  mcp_request: true,
                  mcp_discovery: kind == :discovery,
                  credential_access: CredentialAccess.metadata(conn, :mcp, credential),
                  http_request_id: conn.assigns[:http_request_id]
                }
              )

            {:error, :denied} ->
              CredentialAccess.deny(conn, :mcp, :channel_policy_denied, credential, action)
              reject(conn, 403, "MCP channel policy denied the request")

            {:error, {:limited, retry_after}} ->
              CredentialAccess.deny(conn, :mcp, :rate_limited, credential, action)

              conn
              |> put_resp_header("retry-after", Integer.to_string(retry_after))
              |> reject(429, "MCP quota exhausted")

            {:error, :unavailable} ->
              CredentialAccess.deny(conn, :mcp, :quota_unavailable, credential, action)
              reject(conn, 503, "MCP quota unavailable")
          end

        {:error, reason} when reason in [:batch, :malformed] ->
          CredentialAccess.deny(conn, :mcp, reason, credential)
          reject(conn, 400, "Invalid MCP GraphQL request")

        {:error, {:community_mismatch, action}} ->
          CredentialAccess.deny(conn, :mcp, :community_mismatch, credential, action)
          reject(conn, 403, "MCP operation is outside the authorization scope")

        {:error, reason} ->
          CredentialAccess.deny(conn, :mcp, reason, credential)
          reject(conn, 403, "MCP operation is outside the authorization scope")
      end
    else
      false ->
        reject(conn, 503, "MCP unavailable")

      {:error, :method} ->
        CredentialAccess.deny(conn, :mcp, :method)
        reject(conn, 405, "MCP GraphQL requires POST")

      _ ->
        CredentialAccess.deny(conn, :mcp, :invalid_secret)
        reject(conn, 401, "Invalid MCP authorization")
    end
  end

  defp admit_operation(%{"_json" => _}, _), do: {:error, :batch}
  defp admit_operation(%{"operations" => _}, _), do: {:error, :batch}

  defp admit_operation(%{"query" => query} = params, credential)
       when is_binary(query) and byte_size(query) > 0 do
    variables = params["variables"] || %{}

    with true <- is_map(variables),
         {:ok, %{input: %{definitions: definitions}}} <-
           Absinthe.Phase.Parse.run(query, token_limit: 2048),
         [%{operation: root, selection_set: %{selections: [%Absinthe.Language.Field{} = field]}}] <-
           Enum.filter(definitions, &match?(%Absinthe.Language.OperationDefinition{}, &1)) do
      name = Absinthe.Adapter.LanguageConventions.to_internal_name(field.name, :field)

      case Enum.find(PublicContract.operations(GroupherServerWeb.Schema), fn {{kind, id}, _} ->
             kind == root and Atom.to_string(id) == name
           end) do
        {_, entry} ->
          declared =
            Enum.flat_map(definitions, fn
              %Absinthe.Language.OperationDefinition{variable_definitions: defs} ->
                Enum.map(defs, & &1.variable.name)

              _ ->
                []
            end)

          community = locate(field.arguments, entry.locator, variables)

          cond do
            Map.keys(variables) -- declared != [] ->
              {:error, :malformed}

            entry.profile == :experiment and (field.alias != nil or field.directives != []) ->
              {:error, :operation_not_allowed}

            not PublicContract.admitted?(entry, :mcp, credential.type) ->
              {:error, :operation_not_allowed}

            entry.scope != :identity and
                not Enum.any?(
                  credential.grants,
                  &(&1.community && &1.community.slug == community)
                ) ->
              {:error, {:community_mismatch, entry.action}}

            true ->
              {:ok, entry.action, community,
               if(entry.profile == :experiment, do: :discovery, else: :business)}
          end

        nil ->
          {:error, :operation_not_allowed}
      end
    else
      _ -> {:error, :operation_not_allowed}
    end
  end

  defp admit_operation(_, _), do: {:error, :malformed}

  defp locate(_, [], _), do: nil

  defp locate(arguments, [key | path], variables) do
    name = Absinthe.Adapter.LanguageConventions.to_external_name(to_string(key), :argument)

    case Enum.find(arguments, &(&1.name == name)) do
      %{value: value} -> value_at(value, path, variables)
      nil -> nil
    end
  end

  defp value_at(%Absinthe.Language.Variable{name: name}, path, variables) do
    Enum.reduce(path, variables[name], fn key, value ->
      if is_map(value), do: value[to_string(key)]
    end)
  end

  defp value_at(%{value: value}, [], _), do: value
  defp value_at(%{fields: fields}, path, variables), do: locate(fields, path, variables)
  defp value_at(_, _, _), do: nil

  defp verify_credential(token) do
    if Verifier.service_token?(token) do
      with {:ok, binding} <- Verifier.verify_mcp_delegation(token) do
        Accounts.verify_mcp_delegation(binding)
      end
    else
      Auth.verify_mcp_credential(token)
    end
  end

  defp post_method(%{method: "POST"}), do: {:ok, :post}
  defp post_method(_), do: {:error, :method}

  defp bearer_token([value]) do
    case :binary.split(value, " ") do
      [scheme, credential] ->
        if String.downcase(scheme, :ascii) == "bearer" do
          {:ok, String.trim_leading(credential, " ")}
        else
          {:error, :credential}
        end

      _ ->
        {:error, :credential}
    end
  end

  defp bearer_token(_headers), do: {:error, :credential}

  defp reject(conn, status, message) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{errors: [%{message: message}]}))
    |> halt()
  end
end
