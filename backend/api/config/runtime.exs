import Config

scenario_job? =
  System.get_env("GITHUB_ACTIONS") == "true" and System.get_env("GROUPHER_E2E_SEED") == "1" and
    System.get_env("CI") == "true" and System.get_env("DB_HOST") == "127.0.0.1" and
    System.get_env("DB_NAME") == "groupher_e2e_#{System.get_env("GITHUB_RUN_ID")}"

if config_env() == :dev and
     (System.get_env("DEV_HUB_MANAGED_ENVIRONMENT") == "true" or scenario_job?) do
  config :groupher_server, :managed_publish_throttle,
    interval_minutes: 0,
    hour_limit: 1_000,
    day_limit: 1_000
end

if config_env() == :dev and
     GroupherLinkedCheckoutGuard.resolve!(Path.expand("../../..", __DIR__), :dev) do
  config :groupher_server, :web_analysis, api_token: nil
end

oauth_state = fn key, default ->
  case System.get_env(key, default) do
    "open" -> :open
    "existing" -> :existing
    "closed" -> :closed
    value -> raise "Invalid #{key}: #{inspect(value)}"
  end
end

config :groupher_server,
       :community_api_enabled,
       System.get_env("COMMUNITY_API_ENABLED", "true") == "true"

production = config_env() in [:prod, :seed_prod]

mcp_enabled =
  case {config_env(), System.get_env("MCP_GRAPHQL_ENABLED", "false")} do
    {:seed_prod, value} when value in ["true", "false"] -> false
    {_, "false"} -> false
    {_, "true"} -> true
    _ -> raise "MCP_GRAPHQL_ENABLED must be true or false"
  end

config :groupher_server, :mcp_graphql_enabled, mcp_enabled

mcp_manual_commands =
  case {config_env(), System.get_env("MCP_MANUAL_COMMANDS_ENABLED", "false")} do
    {:seed_prod, value} when value in ["true", "false"] -> false
    {_, "false"} -> false
    {_, "true"} -> true
    _ -> raise "MCP_MANUAL_COMMANDS_ENABLED must be true or false"
  end

config :groupher_server, :mcp_manual_commands_enabled, mcp_manual_commands

if config_env() in [:dev, :prod] do
  if ids = System.get_env("EVENT_HUB_FOLLOW_RETRY_USER_IDS") do
    users =
      Enum.map(String.split(ids, ","), fn value ->
        case Integer.parse(value) do
          {id, ""} when id in 1..9_223_372_036_854_775_807 -> id
          _ -> raise "invalid EVENT_HUB_FOLLOW_RETRY_USER_IDS"
        end
      end)

    config :groupher_server, :event_hub_authority, GroupherServer.Accounts.Fans.Recovery
    config :groupher_server, :event_hub_recovery_grants, %{accounts_follow_retry: users}
  end
end

if value = System.get_env("INTERACTION_RETENTION_SECONDS") do
  case Integer.parse(value) do
    {seconds, ""} when seconds > 0 ->
      config :groupher_server, :interaction_retention_seconds, seconds

    _ ->
      raise "INTERACTION_RETENTION_SECONDS must be a positive integer"
  end
end

mcp_limit =
  case Integer.parse(System.get_env("MCP_REQUESTS_PER_MINUTE", "60")) do
    {limit, ""} when limit in 1..2_147_483_647 -> limit
    _ -> raise "MCP_REQUESTS_PER_MINUTE must be a positive integer"
  end

mcp_policy =
  Enum.reduce(
    [
      allow_credentials: "MCP_ALLOW_CREDENTIALS",
      deny_credentials: "MCP_DENY_CREDENTIALS",
      allow_communities: "MCP_ALLOW_COMMUNITIES",
      deny_communities: "MCP_DENY_COMMUNITIES"
    ],
    %{requests_per_minute: mcp_limit},
    fn {field, key}, policy ->
      case System.get_env(key) do
        nil ->
          policy

        "" ->
          Map.put(policy, field, [])

        value ->
          ids =
            Enum.map(String.split(value, ","), fn item ->
              case Integer.parse(String.trim(item)) do
                {id, ""} when id > 0 -> id
                _ -> raise "#{key} must contain comma-separated positive IDs"
              end
            end)

          Map.put(policy, field, ids)
      end
    end
  )

config :groupher_server, :mcp_channel_policy, mcp_policy

if config_env() == :prod and mcp_enabled do
  for key <- ~w(SERVICE_AUTH_ISSUER SERVICE_AUTH_JWKS_URL) do
    case URI.parse(System.fetch_env!(key)) do
      %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil}
      when is_binary(host) and host != "" ->
        :ok

      _ ->
        raise "#{key} must be an HTTPS URL to enable MCP"
    end
  end
end

config :groupher_server, GroupherServer.Analysis.Config,
  hourly_upvotes_enabled:
    System.get_env("ARTICLE_HOURLY_UPVOTES_ENABLED", if(production, do: "false", else: "true")) ==
      "true"

config :groupher_server,
       :api_token_origin_secret,
       if(production, do: System.get_env("API_TOKEN_ORIGIN_SECRET"), else: :local)

widget_site_origin =
  if config_env() == :dev do
    "https://community." <> System.get_env("DEV_HUB_PUBLIC_ROOT", "groupher.localhost")
  else
    "https://groupher.com"
  end

config :groupher_server, :widget_site_origin, widget_site_origin

if production do
  for key <- ~w(SERVICE_AUTH_ISSUER SERVICE_AUTH_JWKS_URL SERVICE_AUTH_TOKEN_ENDPOINT),
      value = System.get_env(key),
      is_binary(value),
      host = URI.parse(value).host,
      is_binary(host) do
    host = String.downcase(host)

    if host == "localhost" or String.ends_with?(host, ".localhost") or
         String.starts_with?(host, "127.") or host == "::1" do
      raise "#{key} must not target a local development service in production"
    end
  end
end

config :groupher_server, :oauth_provider_states, %{
  "github" => oauth_state.("OAUTH_GITHUB_STATE", "open"),
  "linuxdo" => oauth_state.("OAUTH_LINUXDO_STATE", if(production, do: "closed", else: "open")),
  "e2e" => if(production, do: :closed, else: :open)
}

service_auth_origin =
  if config_env() in [:prod, :seed_prod],
    do: "https://auth.groupher.com",
    else: "http://127.0.0.1:3004"

if System.get_env("WEB_ANALYSIS_API_TOKEN") do
  if config_env() != :dev or
       is_nil(GroupherLinkedCheckoutGuard.resolve!(Path.expand("../../..", __DIR__), :dev)) do
    config :groupher_server, :web_analysis, api_token: System.get_env("WEB_ANALYSIS_API_TOKEN")
  end
end

config :groupher_server, :ai,
  profiles: GroupherServer.AI.Config.profiles_from_env(System.get_env()),
  review_profile_id: System.get_env("REVIEW_BOT_PROFILE_ID")

monitor_environment = System.get_env("MONITOR_ENVIRONMENT")

if config_env() == :prod and
     (is_nil(monitor_environment) or String.trim(monitor_environment) == "") do
  raise "MONITOR_ENVIRONMENT is required in production"
end

if is_binary(monitor_environment) and String.trim(monitor_environment) != "" do
  config :groupher_server, :monitor_environment, monitor_environment
end

# 数量声明只核验当前已连接且同环境的全部 Collector；缺节点时监控返回未知。
case System.get_env("MONITOR_COLLECTION_EXPECTED_COUNT") do
  nil ->
    :ok

  value ->
    case Integer.parse(value) do
      {count, ""} when count in 1..64 ->
        config :groupher_server, :monitor_collection_expected_count, count

      _ ->
        raise "MONITOR_COLLECTION_EXPECTED_COUNT must be an integer from 1 to 64"
    end
end

config :groupher_server, GroupherServerWeb.ServiceAuth.Verifier,
  issuer: System.get_env("SERVICE_AUTH_ISSUER") || service_auth_origin,
  jwks_url:
    System.get_env("SERVICE_AUTH_JWKS_URL") ||
      "#{service_auth_origin}/.well-known/jwks.json",
  audiences: [
    "phoenix:assets-api",
    "phoenix:auth-api",
    "phoenix:import-api",
    "phoenix:content-publisher-api",
    "phoenix:press-api",
    "phoenix:view-api"
  ]

config :groupher_server, GroupherServer.CMS.Import.Dispatch,
  origin: System.get_env("IMPORT_APP_ENDPOINT") || "https://import.groupher.com"

config :groupher_server, GroupherServer.ServiceAuth.Client,
  token_endpoint:
    System.get_env("SERVICE_AUTH_TOKEN_ENDPOINT") || "#{service_auth_origin}/oauth2/token",
  client_id: System.get_env("SERVICE_AUTH_CLIENT_ID"),
  client_secret: System.get_env("SERVICE_AUTH_CLIENT_SECRET")

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/groupher_server start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :groupher_server, GroupherServerWeb.Endpoint, server: true
end

if config_env() in [:prod, :seed_prod] do
  if Application.get_env(:groupher_server, :allow_test_service_auth, false) do
    raise "test service auth must never be enabled in production"
  end

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  pagination_cursor_current_key =
    System.get_env("PAGINATION_CURSOR_CURRENT_KEY") ||
      raise "environment variable PAGINATION_CURSOR_CURRENT_KEY is missing"

  pagination_cursor_current_version =
    case Integer.parse(System.get_env("PAGINATION_CURSOR_CURRENT_VERSION") || "1") do
      {version, ""} when version > 0 -> version
      _ -> raise "PAGINATION_CURSOR_CURRENT_VERSION must be a positive integer"
    end

  pagination_cursor_previous_keys =
    case System.get_env("PAGINATION_CURSOR_PREVIOUS_KEYS") do
      nil ->
        %{}

      json ->
        case Jason.decode(json) do
          {:ok, %{} = keys} ->
            Map.new(keys, fn {version, key} ->
              case Integer.parse(version) do
                {parsed, ""} when parsed > 0 and is_binary(key) and key != "" -> {parsed, key}
                _ -> raise "PAGINATION_CURSOR_PREVIOUS_KEYS must map positive versions to keys"
              end
            end)

          _ ->
            raise "PAGINATION_CURSOR_PREVIOUS_KEYS must be a JSON object"
        end
    end

  if Map.has_key?(pagination_cursor_previous_keys, pagination_cursor_current_version) do
    raise "PAGINATION_CURSOR_PREVIOUS_KEYS must not include the current version"
  end

  config :groupher_server, :pagination_cursor_keyring,
    current_version: pagination_cursor_current_version,
    current_key: pagination_cursor_current_key,
    previous_keys: pagination_cursor_previous_keys

  view_tracker_pepper =
    System.get_env("VIEW_TRACKER_PEPPER") ||
      raise """
      environment variable VIEW_TRACKER_PEPPER is missing.
      It is required to derive ViewTracker visitor tracking keys.
      """

  view_tracker_cookie_secret = System.get_env("VIEW_TRACKER_COOKIE_SECRET") || secret_key_base
  view_tracker_cookie_previous_secret = System.get_env("VIEW_TRACKER_COOKIE_PREVIOUS_SECRET")

  host =
    System.get_env("PHX_HOST") || "groupher-server.fly.dev"

  port = String.to_integer(System.get_env("PORT") || "4000")

  config :groupher_server, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :groupher_server, GroupherServerWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base

  # For production, we often load configuration from external
  # sources, such as your system environment. For this reason,
  # you won't find the :http configuration below, but set inside
  # GroupherServerWeb.Endpoint.init/2 when load_from_system_env is
  # true. Any dynamic configuration should be done there.
  #
  # Don't forget to configure the url host to something meaningful,
  # Phoenix uses this information when generating URLs.
  #
  # Finally, we also include the path to a cache manifest
  # containing the digested version of static files. This
  # manifest is generated by the mix phx.digest task
  # which you typically run after static files are built.
  config :groupher_server, GroupherServerWeb.Endpoint, load_from_system_env: true
  # url: [host: "groupher.com", port: 80]
  if config_env() == :prod do
    config :groupher_server, GroupherServerWeb.Endpoint, server: true
  end

  # cache_static_manifest: "priv/static/cache_manifest.json"

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to the previous section and set your `:url` port to 443:
  #
  #     config :groupher_server, GroupherServerWeb.Endpoint,
  #       ...
  #       url: [host: "example.com", port: 443],
  #       https: [:inet6,
  #               port: 443,
  #               keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #               certfile: System.get_env("SOME_APP_SSL_CERT_PATH")]
  #
  # Where those two env variables return an absolute path to
  # the key and cert in disk or a relative path inside priv,
  # for example "priv/ssl/server.key".
  #
  # We also recommend setting `force_ssl`, ensuring no data is
  # ever sent via http, always redirecting to https:
  #
  #     config :groupher_server, GroupherServerWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Using releases
  #
  # If you are doing OTP releases, you need to instruct Phoenix
  # to start the server for all endpoints:
  #
  #     config :phoenix, :serve_endpoints, true
  #
  # Alternatively, you can configure exactly which server to
  # start per endpoint:
  #
  #     config :groupher_server, GroupherServerWeb.Endpoint, server: true
  #

  # Finally import the config/prod.secret.exs
  # which should be versioned separately.
  # import_config "prod.secret.exs"

  config :groupher_server, GroupherServerWeb.Endpoint, secret_key_base: secret_key_base

  mentions_graph_key =
    System.get_env("MENTIONS_GRAPH_KEY") ||
      raise "MENTIONS_GRAPH_KEY is required for MentionsGraph pagination cursors"

  if byte_size(mentions_graph_key) < 32 do
    raise "MENTIONS_GRAPH_KEY must contain at least 32 bytes"
  end

  config :groupher_server, :mentions_graph_key, mentions_graph_key

  config :groupher_server, :view_tracker_pepper, view_tracker_pepper
  config :groupher_server, :view_tracker_cookie_secret, view_tracker_cookie_secret

  config :groupher_server,
         :view_tracker_cookie_previous_secret,
         view_tracker_cookie_previous_secret

  config :groupher_server, Helper.Guardian,
    issuer: "groupher_server",
    secret_key: System.get_env("PHX_JWT_SECRET")

  config :groupher_server, Helper.Guardian.BrowserAccess,
    issuer: "groupher:phoenix",
    secret_key: System.get_env("PHX_JWT_SECRET")

  database_url = System.fetch_env!("DATABASE_URL")

  database_options =
    case Helper.ORM.ConnectionConfig.from_url(database_url) do
      {:ok, options} -> options
      {:error, reason} -> raise "invalid DATABASE_URL connection options: #{reason}"
    end

  config :groupher_server,
         GroupherServer.Repo,
         Keyword.merge(database_options,
           adapter: Ecto.Adapters.Postgres,
           pool_size: String.to_integer(System.get_env("DB_POOL_SIZE") || "20"),
           ssl: true
         )

  config :groupher_server, :github_oauth,
    client_id: System.get_env("OAUTH_GITHUB_CLIENT_ID"),
    client_secret: System.get_env("OAUTH_GITHUB_CLIENT_SECRET"),
    redirect_uri: System.get_env("OAUTH_GITHUB_REDIRECT_URI")

  search_platform =
    if String.downcase(String.trim(System.get_env("SEARCH_ARTIMENTS_ENABLED", "true"))) in [
         "false",
         "0",
         "no",
         "off"
       ] do
      GroupherServer.CMS.SearchArtiments.Disabled
    else
      GroupherServer.CMS.SearchArtiments.Algolia
    end

  config :groupher_server, :search_artiments,
    platform: search_platform,
    queue: GroupherServer.CMS.SearchArtiments.ObanQueue,
    algolia: [
      application_id: System.get_env("ALGOLIA_APPLICATION_ID"),
      search_api_key: System.get_env("ALGOLIA_SEARCH_API_KEY"),
      admin_api_key: System.get_env("ALGOLIA_ADMIN_API_KEY"),
      index_name: System.get_env("ALGOLIA_INDEX_NAME", "groupher_artiments_v1"),
      max_plain_text_bytes: 7_000
    ]

  # config :sentry,
  #   dsn: System.get_env("SENTRY_DSN"),
  #   environment_name: :prod,
  #   enable_source_code_context: true,
  #   root_source_code_path: File.cwd!(),
  #   tags: %{
  #     env: "production"
  #   },
  #   included_environments: [:prod]
end

# 接管的写权身份须与持久代次共同核对。
scopes =
  System.get_env("EVENT_HUB_LIVE_SCOPES", "") |> String.split(",") |> Enum.map(&String.trim/1)

if config_env() in [:prod, :dev] and "search" in scopes do
  enabled =
    System.get_env("SEARCH_ARTIMENTS_ENABLED", "true") |> String.trim() |> String.downcase()

  unless enabled in ["false", "0", "no", "off"] do
    raise "搜索接管前必须关闭旧供应商入口"
  end

  generation = System.fetch_env!("SEARCH_WRITER_GENERATION")

  case Integer.parse(generation) do
    {value, ""} when value > 0 ->
      target = %{
        provider: "algolia",
        account: System.fetch_env!("ALGOLIA_APPLICATION_ID"),
        environment: System.fetch_env!("SEARCH_WRITER_ENVIRONMENT"),
        index: System.fetch_env!("ALGOLIA_INDEX_NAME"),
        generation: value
      }

      unless Enum.all?(
               [target.account, target.environment, target.index],
               &(String.trim(&1) != "")
             ) do
        raise "搜索写权身份不能为空"
      end

      config :groupher_server, :search_writer_target, target

      config :groupher_server, :search_artiments,
        platform: GroupherServer.CMS.SearchArtiments.Disabled

    _ ->
      raise "SEARCH_WRITER_GENERATION 必须为正整数"
  end
end

# 仅 Dev Hub 托管的单 Worker 可以声明本机完整覆盖；生产 isolate 不作此推断。
if endpoint = System.get_env("MCP_PRODUCER_HEALTH_ENDPOINT") do
  uri = URI.parse(endpoint)

  unless is_binary(uri.host) and is_nil(uri.userinfo) and is_nil(uri.query) and
           is_nil(uri.fragment) and
           uri.scheme in if(production, do: ["https"], else: ["http", "https"]) do
    raise "MCP_PRODUCER_HEALTH_ENDPOINT must be a valid service URL"
  end

  topology =
    if config_env() == :dev and System.get_env("DEV_HUB_MANAGED_ENVIRONMENT") == "true" do
      :single_managed_worker
    else
      :unverified
    end

  config :groupher_server, GroupherServer.Monitor.Mcp.ProducerHealth,
    endpoint: endpoint,
    topology: topology
end
