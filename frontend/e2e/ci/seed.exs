# Invoked offline by the Actions job on its own PostgreSQL container.
alias GroupherServer.{CMS, Repo, Seed}
alias GroupherServer.Accounts.Profiles.BrowserSessions
config = Application.fetch_env!(:groupher_server, Repo)
expected = "groupher_e2e_" <> System.fetch_env!("GITHUB_RUN_ID")
true = System.get_env("GITHUB_ACTIONS") == "true"
true = config[:database] == expected and config[:hostname] == "127.0.0.1"
endpoint = GroupherServerWeb.Endpoint

Application.put_env(
  :groupher_server,
  endpoint,
  Keyword.put(Application.fetch_env!(:groupher_server, endpoint), :server, false)
)

Application.put_env(
  :groupher_server,
  Oban,
  Keyword.merge(Application.fetch_env!(:groupher_server, Oban),
    testing: :manual,
    queues: false,
    plugins: false
  )
)

{:ok, _} = Application.ensure_all_started(:groupher_server)
%{rows: [[^expected]]} = Repo.query!("select current_database()")

case System.argv() do
  ["home"] ->
    {:ok, _} =
      CMS.Seeds.LiteHome.seed(command_id_factory: &Ecto.UUID.generate/0, wallpaper: false)

  ["users", run, destination] ->
    true = Seed.Run.valid_name?(run)

    {:ok, _} =
      Repo.transact_result(fn ->
        Seed.Cases.ThemeEditPermission.run(run, %{"community" => run})
      end)

    tokens =
      Map.new(~w(owner editor limited), fn name ->
        {:ok, user, _} = Seed.Run.user(run, name)

        {:ok, session} =
          BrowserSessions.create_until(
            user,
            %{user_agent_summary: "Playwright"},
            DateTime.add(DateTime.utc_now(:second), 3600)
          )

        {name, session.access_token}
      end)

    File.write!(destination, Jason.encode!(tokens))
end
