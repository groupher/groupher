alias GroupherServer.{EventHub, Messaging, Repo, Seed}

[run] = System.argv()
true = String.starts_with?(run, "e2e-") and Seed.Run.valid_name?(run)

true =
  System.get_env("CI") == "true" and
    System.get_env("RUNNER_ENVIRONMENT") == "github-hosted" and
    System.get_env("GITHUB_JOB") == "scenarios"

{:ok, :pass} = Seed.Target.check_environment(Mix.env(), System.get_env(), Repo.config())
{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Application.ensure_all_started(:postgrex)
{:ok, _} = Repo.start_link(pool_size: 1)
{:ok, :pass} = Seed.Target.admit()
{:ok, actor, _} = Seed.Run.user(run, "member")
EventHub.install_registry!()

{:ok, _} =
  Messaging.update_direct_preferences(actor, Ecto.UUID.generate(), %{enabled: true, generation: 0})
