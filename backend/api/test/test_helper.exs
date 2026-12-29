formatters =
  case {System.get_env("CI"), :os.type()} do
    {"true", _} -> [ExUnit.CLIFormatter]
    {_, {:unix, :darwin}} -> [ExUnit.CLIFormatter, ExUnitNotifier]
    _ -> [ExUnit.CLIFormatter]
  end

ExUnit.configure(
  exclude: [:later, :performance, :search_cutover],
  trace: false,
  formatters: formatters
)

ExUnit.start()

if System.get_env("SCENARIO_SQL_REPORT") do
  config = GroupherServer.Repo.config()
  database = Keyword.fetch!(config, :database)
  managed = Application.get_env(:groupher_server, :managed_database_target, [])

  local? =
    managed[:database] == database and config[:hostname] == "127.0.0.1" and
      String.ends_with?(database, "_test")

  ci? =
    System.get_env("GITHUB_ACTIONS") == "true" and
      database in ["groupher_scenario_sql_baseline", "groupher_scenario_sql_candidate"]

  unless local? or ci?, do: raise("Performance sampling requires an isolated test database")
end

# Upload capability tests must name their public URL explicitly; production code
# intentionally has no network fallback.
System.put_env("ASSETS_PUBLIC_ENDPOINT", "https://assets.test")

Ecto.Adapters.SQL.Sandbox.mode(GroupherServer.Repo, :manual)
