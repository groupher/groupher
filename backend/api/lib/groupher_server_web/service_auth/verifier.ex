defmodule GroupherServerWeb.ServiceAuth.Verifier do
  @moduledoc """
  Verifies Auth-issued service access JWTs locally from a bounded JWKS cache.

  Business position:

      HTTP / WebSocket client
        -> Phoenix endpoint
        -> Verifier
        -> web or domain boundary
  """

  require GroupherServerWeb.ErrorCat

  alias GroupherServerWeb.ErrorCat

  @cache_table :groupher_service_auth_jwks
  @cache_ttl_ms :timer.minutes(5)
  @clock_skew_seconds 30
  @max_token_ttl_seconds 15 * 60

  @spec service_token?(String.t()) :: boolean()
  def service_token?(token) when is_binary(token) do
    with [protected, _payload, _signature] <- String.split(token, "."),
         {:ok, json} <- Base.url_decode64(protected, padding: false),
         {:ok, %{"typ" => "service_access+jwt"}} <- Jason.decode(json) do
      true
    else
      _ -> false
    end
  end

  @spec verify(String.t()) :: {:ok, map()} | {:error, atom()}
  def verify(token) when is_binary(token) do
    audiences = Keyword.get(Application.get_env(:groupher_server, __MODULE__, []), :audiences, [])

    with {:ok, claims} <- verified_claims(token, audiences) do
      {:ok,
       %{
         audience: claims["aud"],
         scopes: claims["scope"] |> String.split(" ", trim: true) |> MapSet.new(),
         subject: claims["sub"],
         token_id: claims["jti"]
       }}
    end
  end

  @doc "Verifies an Auth-issued, short-lived service token bound to a single MCP credential."
  def verify_mcp_delegation(token) when is_binary(token) do
    verify_bound_mcp_token(token, "mcp:query")
  end

  @doc "Verifies a bound MCP token issued for authorization checks."
  def verify_mcp_lifecycle(token) when is_binary(token) do
    verify_bound_mcp_token(token, "mcp:lifecycle")
  end

  @doc "Verifies consent before the credential exists."
  def verify_mcp_issue(token), do: verify_bound_mcp_token(token, "mcp:issue")

  @doc "Verifies the separate MCP Worker service identity for diagnostic ingestion."
  def verify_mcp_observer(token) when is_binary(token) do
    with {:ok, claims} <- verified_claims(token, ["phoenix:mcp-observer"]),
         %{"sub" => "service:mcp", "scope" => "mcp:observe"} <- claims,
         false <- Map.has_key?(claims, "mcp_delegation") do
      {:ok, :mcp_observer}
    else
      _ -> {:error, ErrorCat.invalid_service_token()}
    end
  end

  defp verify_bound_mcp_token(token, scope) do
    with {:ok, claims} <- verified_claims(token, ["phoenix:mcp-graphql"]),
         %{
           "aud" => "phoenix:mcp-graphql",
           "sub" => "service:mcp",
           "scope" => ^scope,
           "exp" => expiry,
           "iat" => issued_at,
           "mcp_delegation" =>
             %{
               "user_subject" => user_subject,
               "authorization_id" => authorization_id,
               "client_id" => client_id
             } = delegation
         } <- claims,
         true <- is_integer(expiry) and is_integer(issued_at),
         true <- expiry > DateTime.to_unix(DateTime.utc_now()) and (expiry - issued_at) in 1..20,
         true <- is_binary(user_subject) and Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, user_subject),
         {:ok, uuid} <- Ecto.UUID.cast(authorization_id),
         true <- is_binary(client_id) and client_id != "" do
      binding = %{user_subject: user_subject, authorization_id: uuid, client_id: client_id}

      case {scope, delegation} do
        {"mcp:issue", %{"client_name" => name, "communities" => []}} when is_binary(name) ->
          {:ok, Map.merge(binding, %{client_name: name, community: nil})}

        {"mcp:issue", %{"client_name" => name, "communities" => [slug]}}
        when is_binary(name) and is_binary(slug) and slug != "" ->
          {:ok, Map.merge(binding, %{client_name: name, community: slug})}

        {purpose, %{"credential_id" => id}}
        when purpose in ["mcp:query", "mcp:lifecycle"] and is_integer(id) and id > 0 ->
          {:ok, Map.put(binding, :credential_id, id)}

        _ ->
          {:error, ErrorCat.invalid_service_token()}
      end
    else
      _ -> {:error, ErrorCat.invalid_service_token()}
    end
  end

  defp verified_claims(token, audiences) do
    with {:ok, header} <- protected_header(token),
         "service_access+jwt" <- header["typ"],
         "RS256" <- header["alg"],
         kid when is_binary(kid) <- header["kid"],
         {:ok, jwk} <- signing_key(kid),
         {true, %JOSE.JWT{fields: claims}, _jws} <- JOSE.JWT.verify_strict(jwk, ["RS256"], token),
         {:ok, :pass} <- validate_claims(claims, audiences) do
      {:ok, claims}
    else
      {:error, ErrorCat.error_pattern() = error} -> {:error, error}
      _ -> {:error, ErrorCat.invalid_service_token()}
    end
  end

  defp protected_header(token) do
    with [protected, _payload, _signature] <- String.split(token, "."),
         {:ok, json} <- Base.url_decode64(protected, padding: false),
         {:ok, header} <- Jason.decode(json) do
      {:ok, header}
    else
      _ -> {:error, ErrorCat.malformed_token()}
    end
  end

  defp signing_key(kid) do
    with {:ok, keys} <- jwks(false) do
      case Enum.find(keys, &(&1["kid"] == kid)) do
        key when is_map(key) -> {:ok, JOSE.JWK.from_map(key)}
        nil -> refresh_signing_key(kid)
      end
    end
  end

  defp refresh_signing_key(kid) do
    with {:ok, keys} <- jwks(true) do
      case Enum.find(keys, &(&1["kid"] == kid)) do
        key when is_map(key) -> {:ok, JOSE.JWK.from_map(key)}
        nil -> {:error, ErrorCat.unknown_kid()}
      end
    end
  end

  defp jwks(force_refresh) do
    config = Application.get_env(:groupher_server, __MODULE__, [])

    case Keyword.get(config, :jwks) do
      %{"keys" => keys} when is_list(keys) -> {:ok, keys}
      _ -> cached_remote_jwks(Keyword.get(config, :jwks_url), force_refresh)
    end
  end

  defp cached_remote_jwks(url, force_refresh) when is_binary(url) and url != "" do
    now = System.monotonic_time(:millisecond)

    case :ets.lookup(@cache_table, :keys) do
      [{:keys, keys, expires_at}] when not force_refresh and expires_at > now -> {:ok, keys}
      _ -> fetch_jwks(url, now)
    end
  end

  defp cached_remote_jwks(_, _), do: {:error, ErrorCat.jwks_unavailable()}

  defp fetch_jwks(url, now) do
    case Req.get(url, receive_timeout: 3_000, retry: false) do
      {:ok, %{status: 200, body: %{"keys" => keys}}} when is_list(keys) ->
        :ets.insert(@cache_table, {:keys, keys, now + @cache_ttl_ms})
        {:ok, keys}

      _ ->
        {:error, ErrorCat.jwks_unavailable()}
    end
  end

  defp validate_claims(claims, audiences) do
    config = Application.get_env(:groupher_server, __MODULE__, [])
    now = DateTime.utc_now() |> DateTime.to_unix()
    issuer = Keyword.get(config, :issuer)

    valid =
      Enum.all?([
        claims["iss"] == issuer,
        claims["aud"] in audiences,
        valid_subject?(claims["sub"]),
        is_binary(claims["scope"]),
        is_binary(claims["jti"]),
        valid_time_claims?(claims, now),
        valid_token_ttl?(claims)
      ])

    if valid, do: {:ok, :pass}, else: {:error, ErrorCat.invalid_claims()}
  end

  defp valid_subject?(subject) do
    is_binary(subject) and String.starts_with?(subject, "service:")
  end

  defp valid_time_claims?(claims, now) do
    is_integer(claims["iat"]) and is_integer(claims["nbf"]) and is_integer(claims["exp"]) and
      claims["iat"] <= now + @clock_skew_seconds and
      claims["nbf"] <= now + @clock_skew_seconds and
      claims["exp"] >= now - @clock_skew_seconds
  end

  defp valid_token_ttl?(claims) do
    is_integer(claims["iat"]) and is_integer(claims["exp"]) and
      claims["exp"] - claims["iat"] <= @max_token_ttl_seconds
  end
end
