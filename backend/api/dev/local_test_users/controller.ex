defmodule GroupherServer.LocalTestUsers.Controller do
  @moduledoc """
  Loopback-only, shared-key development transport for local test fixtures.

      Hub CLI / development Auth -> local checks -> fixture command -> JSON
  """
  use GroupherServerWeb, :controller
  alias GroupherServer.LocalTestUsers

  def execute(conn, input) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    if allowed?(conn) do
      case LocalTestUsers.execute(input) do
        {:ok, result} ->
          json(conn, %{data: result})

        {:error, {:slug_retained, state}} ->
          conn
          |> put_status(400)
          |> json(%{
            error: "slug_retained",
            details: %{slug: input["slug"], lifecycle: state, action: "choose_a_new_slug"}
          })

        {:error, reason} ->
          conn |> put_status(400) |> json(%{error: safe_error(reason)})
      end
    else
      conn |> put_status(403) |> json(%{error: "local_test_access_denied"})
    end
  end

  def graphql(conn, %{"query" => query, "variables" => vars} = params)
      when is_binary(query) and is_map(vars) and
             not is_map_key(params, "_json") and not is_map_key(params, "operations") do
    conn = put_resp_header(conn, "cache-control", "no-store")

    if allowed?(conn) do
      case Absinthe.run(query, GroupherServer.Seed.LocalSchema, variables: vars) do
        {:ok, result} -> json(conn, result)
        _ -> conn |> put_status(400) |> json(%{error: "invalid_local_document"})
      end
    else
      conn |> put_status(403) |> json(%{error: "local_test_access_denied"})
    end
  end

  def graphql(conn, _), do: conn |> put_status(400) |> json(%{error: "invalid_local_document"})

  defp allowed?(conn) do
    secret = System.get_env("LOCAL_TEST_USERS_SECRET", "")
    supplied = get_req_header(conn, "x-groupher-local-test") |> List.first()

    conn.remote_ip in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}] and
      conn.host in ["127.0.0.1", "localhost", "api.groupher.localhost"] and
      byte_size(secret) >= 32 and is_binary(supplied) and
      Plug.Crypto.secure_compare(secret, supplied)
  end

  defp safe_error(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp safe_error(%GroupherServer.ErrorCat.Error{reason: reason}) when is_atom(reason),
    do: Atom.to_string(reason)

  defp safe_error(_), do: "local_test_command_failed"
end
