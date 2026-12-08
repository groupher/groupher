defmodule GroupherServerWeb.Widget.PublicEndpoint do
  @moduledoc """
  Dispatches the Widget variant of /api/graphql before cookie authentication
  and platform CORS. Each published operation executes with an anonymous actor.

      Customer origin -> installation policy -> anonymous schema context
  """
  import Plug.Conn
  alias GroupherServer.CMS
  alias GroupherServerWeb.{Schema, Widget.Operations}

  @identity_headers ~w(authorization cookie x-groupher-user-authorization x-groupher-test-service-auth x-groupher-expected-account)
  @preflight_headers ~w(content-type authorization)

  def init(opts), do: opts

  def call(%{request_path: "/api/graphql"} = conn, _opts) do
    ids = for {"widgetId", id} <- URI.query_decoder(conn.query_string), do: id

    case ids do
      [] -> conn
      [id] -> authorize(prepare(conn), id)
      _ -> reject(prepare(conn), 400, "WIDGET_INVALID_ID")
    end
  end

  def call(conn, _opts), do: conn

  defp prepare(conn) do
    conn
    |> put_resp_header("vary", "Origin")
    |> put_resp_header("cache-control", "no-store")
  end

  defp authorize(conn, id) do
    with {:ok, :pass} <- CMS.consume_widget_quota(:ip, client_ip(conn)),
         true <- CMS.valid_widget_public_id?(id),
         {:ok, origin} <- request_origin(conn),
         {:ok, installation} <- CMS.resolve_widget_installation(id, origin) do
      conn = put_resp_header(conn, "access-control-allow-origin", origin)

      cond do
        Enum.any?(@identity_headers, &(get_req_header(conn, &1) != [])) ->
          reject(conn, 400, "WIDGET_MIXED_CREDENTIALS")

        conn.method == "OPTIONS" ->
          preflight(conn)

        conn.method == "GET" ->
          appearance(conn, installation)

        conn.method == "POST" ->
          execute(conn, installation)

        true ->
          reject(conn, 405, "WIDGET_METHOD_NOT_ALLOWED")
      end
    else
      false -> reject(conn, 400, "WIDGET_INVALID_ID")
      {:error, :rate_limited} -> limited(conn)
      {:error, :quota_unavailable} -> reject(conn, 503, "WIDGET_UNAVAILABLE")
      _ -> reject(conn, 403, "WIDGET_UNAVAILABLE")
    end
  end

  defp appearance(conn, installation) do
    body = installation |> CMS.widget_appearance(installation.community) |> Jason.encode!()
    etag = ~s("#{Base.url_encode64(:crypto.hash(:sha256, body), padding: false)}")

    conn =
      conn
      |> put_resp_header("cache-control", "private, no-cache")
      |> put_resp_header("etag", etag)

    if get_req_header(conn, "if-none-match") == [etag] do
      conn |> send_resp(304, "") |> halt()
    else
      conn |> put_resp_content_type("application/json") |> send_resp(200, body) |> halt()
    end
  end

  defp request_origin(conn) do
    case get_req_header(conn, "origin") do
      [origin] ->
        {:ok, origin}

      [] when conn.method == "GET" ->
        with ["same-origin"] <- get_req_header(conn, "sec-fetch-site"),
             [referer] <- get_req_header(conn, "referer"),
             %URI{scheme: "https", host: host} = uri when is_binary(host) <- URI.parse(referer) do
          {:ok, URI.to_string(%{uri | path: nil, query: nil, fragment: nil, userinfo: nil})}
        else
          _ -> {:error, :missing_origin}
        end

      _ ->
        {:error, :missing_origin}
    end
  end

  defp client_ip(conn) do
    peer = conn.remote_ip |> :inet.ntoa() |> to_string()

    with secret when is_binary(secret) and byte_size(secret) > 0 <-
           Application.get_env(:groupher_server, :api_token_origin_secret),
         [proof] <- get_req_header(conn, "x-groupher-api-origin"),
         true <- Plug.Crypto.secure_compare(secret, proof),
         [address] <- get_req_header(conn, "x-forwarded-for"),
         {:ok, ip} <- :inet.parse_address(String.to_charlist(address)) do
      ip |> :inet.ntoa() |> to_string()
    else
      _ -> peer
    end
  end

  defp preflight(conn) do
    headers =
      conn
      |> get_req_header("access-control-request-headers")
      |> Enum.flat_map(&String.split(&1, ",", trim: true))
      |> Enum.map(&(String.trim(&1) |> String.downcase()))

    if get_req_header(conn, "access-control-request-method") == ["POST"] and
         Enum.all?(headers, &(&1 in @preflight_headers)) do
      conn
      |> put_resp_header("access-control-max-age", "600")
      |> put_resp_header("access-control-allow-methods", "POST")
      |> put_resp_header("access-control-allow-headers", "Content-Type, Authorization")
      |> send_resp(204, "")
      |> halt()
    else
      reject(conn, 403, "WIDGET_PREFLIGHT_DENIED")
    end
  end

  defp execute(conn, installation) do
    with {:ok, :pass} <- CMS.consume_widget_quota(:installation, installation.public_id),
         [type] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _params} <- Plug.Conn.Utils.media_type(type),
         {:ok, body, conn} <- read_body(conn, length: 2048),
         {:ok, payload} <- Jason.decode(body),
         {:ok, document} <- Operations.fetch(payload),
         {:ok, result} <- Absinthe.run(document, Schema, context: %{widget_public: installation}) do
      json(conn, 200, result)
    else
      {:error, :rate_limited} -> limited(conn)
      {:error, :quota_unavailable} -> reject(conn, 503, "WIDGET_UNAVAILABLE")
      {:more, _, conn} -> reject(conn, 413, "WIDGET_REQUEST_TOO_LARGE")
      _ -> reject(conn, 400, "WIDGET_INVALID_OPERATION")
    end
  end

  defp limited(conn) do
    conn |> put_resp_header("retry-after", "60") |> reject(429, "WIDGET_RATE_LIMITED")
  end

  defp reject(conn, status, code) do
    json(conn, status, %{errors: [%{message: code, extensions: %{code: code}}]})
  end

  defp json(conn, status, value) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(value))
    |> halt()
  end
end
