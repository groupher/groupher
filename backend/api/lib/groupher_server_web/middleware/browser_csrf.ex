defmodule GroupherServerWeb.Middleware.BrowserCsrf do
  @moduledoc """
  在普通 GraphQL 入口验证浏览器 Cookie 身份的 mutation 请求。

  复用 Absinthe.Plug 的请求归一化，检查同一批文档和 operationName。

      Cookie 请求 -> Absinthe 请求归一化 -> CSRF 决策 -> Context
  """

  alias Absinthe.Phase.Parse
  alias Absinthe.Plug.Request
  alias Absinthe.Plug.Request.Query
  import Plug.Conn

  @production_hosts MapSet.new([
                      "groupher.com",
                      "ws.groupher.com",
                      "apply.groupher.com"
                    ])
  @development_hosts MapSet.new([
                       "groupher.localhost",
                       "community.groupher.localhost",
                       "ws.groupher.localhost",
                       "apply.groupher.localhost",
                       "landing.groupher.localhost",
                       "mcp.groupher.localhost"
                     ])
  @development_http_ports %{
    "groupher.localhost" => MapSet.new([nil, 80]),
    "community.groupher.localhost" => MapSet.new([nil, 80, 3107]),
    "ws.groupher.localhost" => MapSet.new([nil, 80, 3103])
  }

  @doc "在执行前拒绝缺少 POST 或 CSRF 凭据的浏览器 mutation。"
  def call(conn, config) do
    conn = conn |> fetch_cookies() |> fetch_query_params()

    if browser_cookie?(conn) and not verified_post?(conn) do
      check_documents(conn, config)
    else
      conn
    end
  end

  defp browser_cookie?(conn), do: Map.has_key?(conn.req_cookies, "groupher-auth.token")

  @doc "供独立浏览器操作核对 POST、JSON、CSRF 证明和来源。"
  def verified_post?(conn), do: conn.method == "POST" and valid_browser_mutation?(conn)

  defp check_documents(conn, config) do
    case Request.parse(conn, config) do
      {:ok, conn, request} ->
        if Enum.any?(request.queries, &mutation_query?(&1, config.raw_options)) do
          reject_mutation(conn)
        else
          preserve_raw_document(conn, request)
        end

      {:input_error, _reason, message} ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(400, Jason.encode!(%{errors: [%{message: message}]}))
        |> halt()
    end
  end

  # Absinthe.Plug 会再次构建带身份的请求。仅在归一化消耗了原始 GraphQL 请求体时
  # 保存文档，供原生执行 Plug 读取。
  defp preserve_raw_document(conn, %Request{batch: false, queries: [%Query{document: document}]})
       when is_binary(document) do
    %{conn | params: Map.put_new(conn.params, "query", document)}
  end

  defp preserve_raw_document(conn, _request), do: conn

  defp reject_mutation(%{method: "POST"} = conn) do
    reject(conn, 400, "CSRF proof is required.", GroupherServer.Auth.contract_invalid_csrf())
  end

  defp reject_mutation(conn) do
    reject(conn, 405, "Mutations must use POST.", GroupherServer.Auth.contract_invalid_request())
  end

  defp mutation_query?(%Query{document: document, operation_name: operation_name}, options)
       when is_binary(document) do
    mutation_operation?(document, operation_name, options)
  end

  defp mutation_query?(_query, _options), do: false

  defp mutation_operation?(query, operation_name, options) do
    case Parse.run(query, options) do
      {:ok, %{input: %Absinthe.Language.Document{definitions: definitions}}} ->
        operations =
          Enum.filter(definitions, &match?(%Absinthe.Language.OperationDefinition{}, &1))

        case operation_name do
          name when is_binary(name) and name != "" ->
            Enum.any?(operations, &(&1.name == name and &1.operation == :mutation))

          _ ->
            Enum.any?(operations, &(&1.operation == :mutation))
        end

      _ ->
        false
    end
  end

  defp valid_browser_mutation?(conn) do
    json_request?(conn) and csrf_header?(conn) and allowed_origin?(get_req_header(conn, "origin"))
  end

  defp json_request?(conn) do
    conn
    |> get_req_header("content-type")
    |> Enum.any?(&String.starts_with?(&1, "application/json"))
  end

  defp csrf_header?(conn), do: get_req_header(conn, "x-groupher-csrf") == ["1"]

  @doc "验证 GraphQL 浏览器跨域入口，仅允许当前应用的规范主机。"
  def cors_origin?(_conn, "https://community.groupher.com"), do: true
  def cors_origin?(_conn, origin), do: allowed_origin?([origin])

  defp allowed_origin?([origin]) do
    with {:ok, uri} <- URI.new(origin),
         true <- uri.scheme in ["http", "https"],
         true <- no_path_or_query?(uri),
         true <- host_allowed?(uri) do
      true
    else
      _ -> false
    end
  end

  defp allowed_origin?(_), do: false

  defp no_path_or_query?(uri) do
    uri.path in [nil, "/"] and is_nil(uri.query) and is_nil(uri.fragment) and
      is_nil(uri.userinfo)
  end

  defp host_allowed?(%URI{scheme: "https", port: port, host: host}) when port in [nil, 443] do
    MapSet.member?(@production_hosts, host) or development_host?(host)
  end

  defp host_allowed?(%URI{scheme: "http", port: port, host: host}) do
    development_host?(host) and
      MapSet.member?(Map.get(@development_http_ports, host, MapSet.new()), port)
  end

  defp host_allowed?(_), do: false

  defp development_host?(host) do
    environment = Application.get_env(:groupher_server, :env)
    managed_root = System.get_env("DEV_HUB_PUBLIC_ROOT", "")

    cond do
      environment == :prod ->
        false

      environment == :dev and System.get_env("DEV_HUB_MANAGED_ENVIRONMENT") == "true" and
          managed_root != "" ->
        managed_development_host?(host)

      true ->
        MapSet.member?(@development_hosts, host)
    end
  end

  defp managed_development_host?(host) do
    root = System.get_env("DEV_HUB_PUBLIC_ROOT", "")

    System.get_env("DEV_HUB_MANAGED_ENVIRONMENT") == "true" and
      Regex.match?(~r/\Agroupher(?:-[a-z0-9]+(?:-[a-z0-9]+)*)?\.localhost\z/, root) and
      host in [
        root,
        "community.#{root}",
        "ws.#{root}",
        "apply.#{root}",
        "landing.#{root}",
        "mcp.#{root}"
      ]
  end

  defp reject(conn, status, message, code) do
    body = Jason.encode!(%{errors: [%{message: message, extensions: %{code: code}}]})

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, body)
    |> halt()
  end
end
