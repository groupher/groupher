alias GroupherServer.{Accounts, Repo}
alias GroupherServer.CMS.Model.Community
alias GroupherServer.Support.Factory

# The Playwright runner starts Phoenix only after this disposable CI fixture exists.
unless Mix.env() == :test and System.get_env("CI") == "true" and
         Repo.query!("SELECT current_database()").rows == [["groupher_api_token_e2e_test"]] do
  raise "Expected the isolated API token browser test database"
end

user =
  case Repo.get_by(Community, slug: "home") do
    nil ->
      {:ok, user} = Factory.db_insert(:user)
      {:ok, _home} = Factory.mock_community(user, %{slug: "home"})
      user

    home ->
      Repo.preload(home, :author).author
  end

unless Repo.get_by(Community, slug: "another-community") do
  {:ok, _other} = Factory.mock_community(user, %{slug: "another-community"})
end

{:ok, session} = Accounts.Profiles.BrowserSessions.create(user)
path = Path.expand("../../../.playwright/api-token-session", __DIR__)
File.mkdir_p!(Path.dirname(path))

temp = path <> "." <> Ecto.UUID.generate()

File.open!(temp, [:write, :exclusive], fn file ->
  File.chmod!(temp, 0o600)
  IO.binwrite(file, session.access_token)
end)

File.rename!(temp, path)
