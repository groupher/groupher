import Config

Code.require_file("linked_checkout_guard.exs", __DIR__)
managed_database = GroupherLinkedCheckoutGuard.resolve!(Path.expand("../../..", __DIR__), :test)

config :groupher_server, :event_hub_live_scopes, [:follow, :doc_import]
config :groupher_server, :allow_test_service_auth, true
config :groupher_server, :mentions_graph_key, "test-mentions-graph-key-with-32-bytes"

config :groupher_server, :pagination_cursor_keyring,
  current_version: 1,
  current_key: "test-pagination-cursor-key",
  previous_keys: %{}

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :groupher_server, GroupherServerWeb.Endpoint,
  secret_key_base: "shared-comments-test-endpoint-signing-key-0000000000000000000000000000",
  http: [port: 4001],
  server: false

config :groupher_server, :assets_hub, capability_secret: "test-assets-hub-capability-secret"

config :groupher_server, :web_analysis_policy, provision_on_community_create: false

# Print only warnings and errors during test
config :logger, level: :warning

config :groupher_server, Helper.Guardian,
  issuer: "groupher_server",
  secret_key: "kSTPDbCUSRhiEmv86eYMUplL7xI5fDa/+6MWKzK2VYGxjwL0XGHHVJiSPNPe9hJe"

config :groupher_server, Helper.Guardian.BrowserAccess,
  issuer: "groupher:phoenix",
  secret_key: "kSTPDbCUSRhiEmv86eYMUplL7xI5fDa/+6MWKzK2VYGxjwL0XGHHVJiSPNPe9hJe"

# Configure your database
config :groupher_server, GroupherServer.Repo,
  adapter: Ecto.Adapters.Postgres,
  username: "postgres",
  password: "postgres",
  database: System.get_env("TEST_DB_NAME") || "groupher_server_test",
  hostname: "localhost",
  port: String.to_integer(System.get_env("TEST_DB_PORT") || "5432"),
  pool_size:
    if(System.get_env("INTERACTION_A8") == "1",
      do: String.to_integer(System.get_env("INTERACTION_A8_TEST_POOL_SIZE", "2")),
      else: 20
    ),
  # 设置查询超时时间为 60 秒
  timeout: 60_000,
  # 设置从连接池获取连接的超时时间为 10 秒
  pool_timeout: 10_000,
  # 设置连接所有权超时时间为 60 秒
  ownership_timeout: 60_000,
  # 设置队列目标为 5000
  queue_target: 5_000,
  queue_interval: 1_000,
  pool: Ecto.Adapters.SQL.Sandbox

if managed_database do
  config :groupher_server, :managed_database_target, managed_database
  config :groupher_server, GroupherServer.Repo, managed_database
end

config :groupher_server, :github_oauth,
  client_id: "3b4281c5e54ffd801f85",
  client_secret: "51f04dd8239b27f00a39a647ef3704de4c5ddc26"

#  config email services
config :groupher_server, GroupherServer.Mailer, adapter: Bamboo.TestAdapter

config :groupher_server, :site_favicon_adapter, Helper.TestFakes.SiteFavicon

config :groupher_server, :search_artiments,
  platform: Helper.TestFakes.SearchArtiments,
  queue: Helper.TestFakes.SearchArtimentsQueue,
  algolia: [
    application_id: nil,
    search_api_key: nil,
    admin_api_key: nil,
    index_name: "groupher_artiments_test",
    max_plain_text_bytes: 7_000
  ]
