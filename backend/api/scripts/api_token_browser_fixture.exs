alias GroupherServer.{Accounts, Repo}
alias GroupherServer.Support.Factory

# The Playwright runner starts Phoenix only after this disposable CI fixture exists.
unless Mix.env() == :test and System.get_env("CI") == "true" and
         Repo.query!("SELECT current_database()").rows == [["groupher_api_token_e2e_test"]] do
  raise "Expected the isolated API token browser test database"
end

{:ok, user} = Factory.db_insert(:user)
{:ok, _home} = Factory.mock_community(user, %{slug: "home"})
{:ok, _other} = Factory.mock_community(user, %{slug: "another-community"})
{:ok, session} = Accounts.Profiles.BrowserSessions.create(user)
path = Path.expand("../../../.playwright/api-token-session", __DIR__)
File.mkdir_p!(Path.dirname(path))

File.open!(path, [:write, :exclusive], fn file ->
  File.chmod!(path, 0o600)
  IO.binwrite(file, session.access_token)
end)
