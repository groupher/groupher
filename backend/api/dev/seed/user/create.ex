defmodule GroupherServer.Seed.User.Create do
  @moduledoc """
  Creates or reuses one run-owned development user.

      run and alias -> local OAuth registration -> fixture identity binding
  """
  alias GroupherServer.Repo
  alias GroupherServer.Seed.Run
  alias GroupherServer.Accounts.Model.OauthProvider
  alias GroupherServer.Accounts.Profiles.Oauth

  @doc "Creates a user inside the caller's run-locked transaction."
  def run(run, %{"alias" => name}) do
    cond do
      not GroupherServer.Seed.Run.valid_name?(name) ->
        {:error, :invalid_local_test_name}

      Enum.any?(GroupherServer.Seed.Run.bindings(run), &(&1.raw["status"] != "active")) ->
        {:error, :local_test_run_closed}

      true ->
        case GroupherServer.Seed.Run.user(run, name) do
          {:ok, user, binding} -> {:ok, present(user, binding, System.get_env())}
          _ -> register(run, name)
        end
    end
  end

  def run(_, _), do: {:error, :invalid_local_test_command}

  @doc false
  def present(user, binding, variables) do
    summary = Run.present(user, binding)
    run = binding.raw["run"]

    if variables["SCENARIO_INBOX"] == "1" and variables["CI"] == "true" and
         variables["GITHUB_ACTIONS"] == "true" and variables["GROUPHER_E2E_SEED"] == "1" and
         variables["RUNNER_ENVIRONMENT"] == "github-hosted" and
         variables["GITHUB_JOB"] == "scenarios" and
         is_binary(run) and Regex.match?(~r/\Ae2e-[0-9a-f]{8}-[0-9a-f]{3}\z/, run) and
         binding.raw["tool"] == Run.provider() and binding.raw["alias"] == "member" and
         binding.raw["status"] == "active" and binding.provider == Run.provider() and
         binding.provider_id == "#{run}/member" and binding.user_id == user.id do
      Map.put(summary, :id, to_string(user.id))
    else
      summary
    end
  end

  defp register(run, name) do
    provider = GroupherServer.Seed.Run.provider()

    login =
      "lt-#{String.slice(run, 0, 12)}-#{name}-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"

    with {:ok, user} <-
           Oauth.register_in_transaction(%{
             provider: provider,
             provider_id: "#{run}/#{name}",
             login: login,
             nickname: "#{name} (#{run})"
           }),
         %OauthProvider{} = binding <-
           Repo.get_by(OauthProvider, provider: provider, user_id: user.id),
         {:ok, binding} <-
           binding
           |> Ecto.Changeset.change(
             raw: %{
               "tool" => provider,
               "run" => run,
               "alias" => name,
               "status" => "active",
               "communities" => []
             }
           )
           |> Repo.update() do
      {:ok, present(user, binding, System.get_env())}
    else
      {:error, _} = error -> error
      _ -> {:error, :local_test_registration_failed}
    end
  end
end
