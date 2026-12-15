defmodule GroupherServer.Seed.Admin.Invite do
  @moduledoc """
  Creates one run-owned invitation through the Community Admin Context.

      run bindings + stable key -> Context invitation -> recorded request
  """
  alias GroupherServer.{CMS, Repo}

  def run(run, %{
        "by" => by,
        "to" => to,
        "community" => slug,
        "key" => key,
        "permissions" => permissions
      })
      when is_binary(key) and byte_size(key) > 0 and byte_size(key) <= 40 and is_map(permissions) do
    with {:ok, user, binding} <- GroupherServer.Seed.Run.user(run, by),
         {:ok, subject, _} <- GroupherServer.Seed.Run.user(run, to),
         {:ok, community} <-
           CMS.fetch_community(slug, user, inc_views: false, policy_mode: :admin),
         {:ok, normalized} <-
           GroupherServer.Passport.validate_permissions(:community, permissions),
         {:ok, entry} <- entry(run, key, community, user, subject, normalized),
         {:ok, request} <-
           CMS.create_community_admin_request(
             community.ref,
             subject.login,
             :invite,
             normalized,
             user,
             entry["command_id"]
           ),
         saved <-
           entry
           |> Map.put_new("request_id", request.id)
           |> Map.put_new("request_revision", request.revision),
         {:ok, _} <- store(binding, key, saved) do
      {:ok, %{requestId: request.id, revision: request.revision, status: request.status}}
    else
      {:error, _} = error -> error
    end
  end

  def run(_, _), do: {:error, :invalid_local_test_invitation}

  @doc "Resolves the stored command identity and rejects conflicting fixture inputs."
  def entry(run, key, community, user, subject, permissions) do
    input = %{
      "community_ref" => community.ref,
      "user_id" => user.id,
      "subject_id" => subject.id,
      "permissions" => permissions
    }

    entries =
      GroupherServer.Seed.Run.bindings(run)
      |> Enum.map(&(&1.raw["seed_invitations"] || %{})[key])
      |> Enum.reject(&is_nil/1)

    case entries do
      [] ->
        {:ok, Map.put(input, "command_id", Ecto.UUID.generate())}

      [existing] when is_map(existing) ->
        if Map.take(existing, Map.keys(input)) == input do
          {:ok, existing}
        else
          {:error, :local_test_key_conflict}
        end

      _ ->
        {:error, :local_test_key_conflict}
    end
  end

  defp store(binding, key, entry) do
    invitations = Map.put(binding.raw["seed_invitations"] || %{}, key, entry)

    binding
    |> Ecto.Changeset.change(raw: Map.put(binding.raw, "seed_invitations", invitations))
    |> Repo.update()
  end
end
