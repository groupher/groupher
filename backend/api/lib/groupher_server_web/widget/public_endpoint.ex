defmodule GroupherServerWeb.Widget.PublicEndpoint do
  @moduledoc """
  Dispatches the Widget variant of /api/graphql before cookie authentication
  and platform CORS. Each published operation executes with an anonymous actor.

      Customer origin -> installation policy -> anonymous schema context
  """
  import Plug.Conn
  alias GroupherServer.{Accounts, CMS}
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

  def call(%{method: "POST", path_info: ["api", "widgets", id, "session", "account"]} = conn, _) do
    conn = conn |> prepare() |> fetch_cookies()

    with true <- CMS.valid_widget_public_id?(id),
         ["same-origin"] <- get_req_header(conn, "sec-fetch-site"),
         ["1"] <- get_req_header(conn, "x-groupher-csrf"),
         [] <- get_req_header(conn, "authorization"),
         ["application/json"] <- get_req_header(conn, "content-type"),
         {:ok, origin} <- request_origin(conn),
         {:ok, :pass} <- CMS.consume_widget_quota(:ip, client_ip(conn)),
         {:ok, installation} <- CMS.resolve_widget_installation(id, origin),
         {:ok, body, conn} <- read_body(conn, length: 256),
         {:ok, %{"issue" => issue?}} when is_boolean(issue?) <- Jason.decode(body) do
      case conn.cookies["groupher-auth.token"] do
        nil ->
          send_resp(conn, 204, "") |> halt()

        cookie ->
          case CMS.widget_posting_account(installation, origin, cookie, issue?) do
            {:ok, receipt} ->
              json(
                conn,
                200,
                Map.merge(receipt, %{
                  bodyLength: body_length_limits(),
                  captureEnvironment: installation.capture_environment,
                  urlQueryAllowlist: installation.url_query_allowlist
                })
              )

            _ ->
              reject(conn, 401, "INVALID_ACCOUNT_SESSION")
          end
      end
    else
      {:error, :rate_limited} -> limited(conn)
      _ -> reject(conn, 403, "WIDGET_ACCOUNT_UNAVAILABLE")
    end
  end

  def call(%{path_info: ["api", "widgets", id, "session", action]} = conn, _opts)
      when action in ["issue", "rotate", "revoke"] do
    conn |> prepare() |> assign(:credential_action, action) |> authorize(id)
  end

  def call(%{path_info: ["api", "widgets", id, "locator", "account"]} = conn, _) do
    conn = conn |> prepare() |> assign(:annotation_locator, :account)

    if same_origin_locator?(conn) do
      authorize(conn, id)
    else
      reject(conn, 403, "WIDGET_ACCOUNT_UNAVAILABLE")
    end
  end

  def call(%{path_info: ["api", "widgets", id, "locator"]} = conn, _) do
    conn |> prepare() |> assign(:annotation_locator, true) |> authorize(id)
  end

  def call(%{path_info: ["api", "widgets", id, "uploads"]} = conn, _) do
    conn |> prepare() |> assign(:upload_intent, true) |> authorize(id)
  end

  def call(%{method: "POST", path_info: ["api", "widgets", id, "publisher", resource]} = conn, _)
      when resource in ["posts", "comments"] do
    conn = prepare(conn)
    scope = if resource == "comments", do: "content:comment:write", else: "content:article:write"

    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, %{audience: "phoenix:content-publisher-api", scopes: scopes}} <-
           GroupherServerWeb.ServiceAuth.Verifier.verify(token),
         true <-
           MapSet.subset?(
             MapSet.new(
               if(resource == "comments", do: [scope], else: [scope, "content:history:browser"])
             ),
             scopes
           ),
         [] <- get_req_header(conn, "cookie"),
         [] <- get_req_header(conn, "x-groupher-user-authorization"),
         [posting_token] <- get_req_header(conn, "x-groupher-widget-submission"),
         [origin] <- get_req_header(conn, "origin") do
      publish(conn, id, origin, posting_token, resource)
    else
      _ -> reject(conn, 403, "WIDGET_PUBLISHER_REQUIRED")
    end
  end

  def call(conn, _opts), do: conn

  defp resolve_locator(conn, installation, origin) do
    with {:ok, body, conn} <- read_body(conn, length: 4096),
         {:ok, params} <- Jason.decode(body),
         {:ok, reader} <- locator_reader(conn) do
      locate_target(conn, installation, origin, reader, params)
    else
      _ -> reject(conn, 404, "WIDGET_ANNOTATION_UNAVAILABLE")
    end
  end

  defp locate_target(conn, installation, origin, reader, %{"postInnerId" => id})
       when is_integer(id) and id > 0 do
    path = %{community: installation.community.slug, inner_id: id, thread: :post}

    with {:ok, article} <- CMS.front_desk_article(path, reader),
         {:ok, discussion} <-
           CMS.widget_locator_items(
             {article.id, installation.community_id, nil},
             reader,
             installation.public_id,
             origin,
             path.community
           ) do
      json(conn, 200, discussion)
    else
      _ -> reject(conn, 404, "WIDGET_ANNOTATION_UNAVAILABLE")
    end
  end

  defp locate_target(conn, installation, origin, reader, %{"ref" => ref} = params)
       when is_binary(ref) do
    with {:ok, entry} <-
           CMS.resolve_widget_locator(ref, installation.public_id, origin, reader) do
      {reference, metadata} = Map.pop!(entry, :image_reference)

      case params["image"] do
        nil ->
          case CMS.widget_locator_items(
                 reference,
                 reader,
                 installation.public_id,
                 origin,
                 installation.community.slug
               ) do
            {:ok, discussion} -> json(conn, 200, Map.merge(metadata, discussion))
            _ -> reject(conn, 404, "WIDGET_ANNOTATION_UNAVAILABLE")
          end

        true ->
          {root, community, row} = reference

          GroupherServerWeb.Controller.SubmissionAsset.locator_image(
            conn,
            root,
            community,
            reader,
            row
          )

        _ ->
          reject(conn, 400, "WIDGET_INVALID_LOCATOR")
      end
    else
      _ -> reject(conn, 404, "WIDGET_ANNOTATION_UNAVAILABLE")
    end
  end

  defp locate_target(conn, _, _, _, _), do: reject(conn, 400, "WIDGET_INVALID_LOCATOR")

  defp same_origin_locator?(conn) do
    conn.assigns[:annotation_locator] == :account and conn.method == "POST" and
      get_req_header(conn, "sec-fetch-site") == ["same-origin"] and
      get_req_header(conn, "x-groupher-csrf") == ["1"]
  end

  defp locator_reader(conn) do
    case fetch_cookies(conn).cookies["groupher-auth.token"] do
      nil ->
        {:ok, nil}

      cookie ->
        with true <- same_origin_locator?(conn),
             {:ok, %{user: user}} <- CMS.widget_browser_reader(cookie) do
          {:ok, user}
        end
    end
  end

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

      forbidden =
        cond do
          conn.assigns[:upload_intent] -> @identity_headers -- ["authorization"]
          same_origin_locator?(conn) -> @identity_headers -- ["cookie"]
          true -> @identity_headers
        end

      cond do
        Enum.any?(forbidden, &(get_req_header(conn, &1) != [])) ->
          reject(conn, 400, "WIDGET_MIXED_CREDENTIALS")

        conn.method == "OPTIONS" ->
          preflight(conn)

        conn.assigns[:annotation_locator] ->
          if conn.method == "POST" do
            resolve_locator(conn, installation, origin)
          else
            reject(conn, 405, "WIDGET_METHOD_NOT_ALLOWED")
          end

        conn.assigns[:upload_intent] ->
          if conn.method == "POST" do
            upload_intent(conn, installation, origin)
          else
            reject(conn, 405, "WIDGET_METHOD_NOT_ALLOWED")
          end

        action = conn.assigns[:credential_action] ->
          if conn.method == "POST" do
            credential(conn, installation, action)
          else
            reject(conn, 405, "WIDGET_METHOD_NOT_ALLOWED")
          end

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

  defp publish(conn, id, origin, token, resource) do
    fields =
      if resource == "posts", do: ~w(category visibility), else: ~w(postInnerId commentInnerId)

    with [type] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _} <- Plug.Conn.Utils.media_type(type),
         {:ok, :pass} <- CMS.consume_widget_quota(:installation, id),
         {:ok, bytes, conn} <- read_body(conn, length: 6 * 1024 * 1024),
         {:ok, %{"commandId" => command, "path" => _, "bodyBag" => _} = params} <-
           Jason.decode(bytes),
         true <-
           Map.drop(
             params,
             fields ++ ~w(commandId path bodyBag annotations attachments environment)
           ) == %{},
         true <-
           is_list(Map.get(params, "attachments", [])) and
             is_list(Map.get(params, "annotations", [])),
         {:ok, command_id} <- Ecto.UUID.cast(command),
         {:ok, :pass} <- validate_body_length(params["bodyBag"]),
         {:ok, result} <-
           publish_resource(resource, id, origin, token, %{params | "commandId" => command_id}) do
      json(conn, 200, Map.put(result, :commandId, command_id))
    else
      {:error, :rate_limited} ->
        limited(conn)

      {:error, :quota_unavailable} ->
        reject(conn, 503, "WIDGET_UNAVAILABLE")

      {:error, :invalid_credential} ->
        reject(conn, 401, "INVALID_CREDENTIAL")

      {:error, :widget_unavailable} ->
        reject(conn, 403, "WIDGET_UNAVAILABLE")

      {:error, :body_length} ->
        json(conn, 422, %{error: "invalid_body_length", bodyLength: body_length_limits()})

      {:more, _, conn} ->
        reject(conn, 413, "WIDGET_REQUEST_TOO_LARGE")

      _ ->
        reject(conn, 400, "WIDGET_PUBLICATION_REJECTED")
    end
  end

  defp body_length_limits do
    CMS.widget_body_limits()
  end

  defp validate_body_length(%{"plainText" => text}) when is_binary(text) do
    %{min: min, max: max} = body_length_limits()

    if String.length(String.trim(text)) in min..max do
      {:ok, :pass}
    else
      {:error, :body_length}
    end
  end

  defp validate_body_length(_), do: {:error, :body_length}

  defp publish_resource("posts", id, origin, token, %{"category" => category} = params) do
    with {:ok, %{article: article}} <-
           CMS.publish_widget_post(
             id,
             origin,
             token,
             params["path"],
             category,
             params["bodyBag"],
             params["commandId"],
             Map.get(params, "annotations", []),
             Map.get(params, "attachments", []),
             params["environment"],
             Map.get(params, "visibility", "public")
           ) do
      {:ok, %{articleId: article.id}}
    end
  end

  defp publish_resource("comments", id, origin, token, %{"postInnerId" => _} = params) do
    with {:ok, %{comment: comment}} <-
           CMS.publish_widget_reply(id, origin, token, params) do
      {:ok, %{articleId: comment.article_id, commentInnerId: comment.inner_id}}
    end
  end

  defp publish_resource(_, _, _, _, _), do: {:error, :invalid_widget_submission}

  defp upload_intent(conn, installation, origin) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, :pass} <- CMS.consume_widget_quota(:installation, installation.public_id),
         [type] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _} <- Plug.Conn.Utils.media_type(type),
         {:ok, bytes, conn} <- read_body(conn, length: 4096),
         {:ok,
          %{
            "commandId" => command,
            "filename" => filename,
            "mimeType" => mime,
            "size" => size,
            "checksum" => checksum
          }}
         when is_integer(size) and size in 1..10_485_760 and is_binary(checksum) <-
           Jason.decode(bytes),
         {:ok, intent} <-
           CMS.create_widget_upload_intent(
             installation.public_id,
             origin,
             token,
             command,
             %{filename: filename, mime_type: mime, size_bytes: size, checksum_sha256: checksum}
           ) do
      json(conn, 200, %{
        uploadRef: intent.upload_ref,
        capability: intent.capability,
        endpoint: CMS.asset_capability_public_endpoint()
      })
    else
      {:error, :rate_limited} -> limited(conn)
      {:error, :quota_unavailable} -> reject(conn, 503, "WIDGET_UNAVAILABLE")
      {:error, :invalid_credential} -> reject(conn, 401, "INVALID_CREDENTIAL")
      _ -> reject(conn, 400, "WIDGET_INVALID_UPLOAD")
    end
  end

  defp credential(conn, installation, action) do
    with {:ok, :pass} <- CMS.consume_widget_quota(:installation, installation.public_id),
         [type] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _} <- Plug.Conn.Utils.media_type(type),
         {:ok, body, conn} <- read_body(conn, length: 2048),
         {:ok, params} when is_map(params) <- Jason.decode(body),
         {:ok, receipt} <- credential_action(action, installation, params) do
      response =
        if action in ["issue", "rotate"] do
          Map.merge(receipt, %{
            bodyLength: body_length_limits(),
            captureEnvironment: installation.capture_environment,
            urlQueryAllowlist: installation.url_query_allowlist
          })
        else
          receipt
        end

      json(conn, 200, response)
    else
      {:error, :rate_limited} -> limited(conn)
      {:error, :quota_unavailable} -> reject(conn, 503, "WIDGET_UNAVAILABLE")
      {:error, :credential_conflict} -> reject(conn, 409, "CREDENTIAL_CONFLICT")
      {:more, _, conn} -> reject(conn, 413, "WIDGET_REQUEST_TOO_LARGE")
      _ -> reject(conn, 400, "INVALID_CREDENTIAL")
    end
  end

  defp credential_action("issue", widget, params) do
    Accounts.issue_anonymous_session(widget, params)
  end

  defp credential_action("rotate", widget, params) do
    Accounts.rotate_anonymous_session(widget, params)
  end

  defp credential_action("revoke", widget, params) do
    Accounts.revoke_anonymous_session(widget, params)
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
