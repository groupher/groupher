defmodule GroupherServer.Seed.GraphQLOperations do
  @moduledoc """
  Prepares public GraphQL variables for local seed aliases. The real resolver authenticates
  and authorizes the user. In development its successful write and run ownership commit together.
  """
  alias GroupherServer.{CMS, Repo}
  alias GroupherServer.Accounts.Model.OauthProvider
  alias GroupherServer.CMS.Model.Community
  alias GroupherServer.LocalTestUsers.Communities
  alias GroupherServer.Seed.{Admin, Run}
  alias Helper.ORM.AdvisoryLock

  @fields %{
    "community.create" => :create_community,
    "community.request-destroy" => :request_destroy_community,
    "admin.invite" => :create_community_admin_request,
    "admin.accept" => :decide_community_admin_request,
    "admin.set-permissions" => :update_community_admin_permissions,
    "admin.remove" => :remove_community_admin
  }

  def fields, do: Map.values(@fields)

  def prepare(run, %{"operation" => op, "alias" => name} = input) when is_map_key(@fields, op) do
    with {:ok, user, binding} <- Run.user(run, name),
         true <- user.login == input["login"],
         key when is_binary(key) <- input["key"] || input["invite"] || input["slug"],
         identity = Map.drop(input, ["run", "command", "login"]),
         slot = op <> ":" <> key do
      case get_in(binding.raw, ["sdk_operations", slot]) do
        %{"input" => ^identity} = entry -> {:ok, prepared(entry)}
        nil -> reserve(run, user, binding, slot, identity)
        _ -> {:error, :local_test_key_conflict}
      end
    else
      {:error, _} = error -> error
      false -> {:error, :local_test_token_user_mismatch}
      _ -> {:error, :invalid_local_test_command}
    end
  end

  defp reserve(run, user, binding, slot, input) do
    with {:ok, :available} <- unique_key(run, binding, input),
         {:ok, vars} <- variables(input["operation"], run, user, binding, input) do
      entry = %{
        "input" => input,
        "variables" => Map.put_new_lazy(vars, "commandId", &Ecto.UUID.generate/0)
      }

      with {:ok, _} <- store(binding, slot, entry), do: {:ok, prepared(entry)}
    else
      {:existing, result} -> {:ok, %{existing: result}}
      {:error, _} = error -> error
    end
  end

  # Invitation keys and membership-operation keys have run-wide meaning.
  defp unique_key(run, binding, %{"operation" => op, "key" => key})
       when op in ["admin.invite", "admin.set-permissions", "admin.remove"] do
    group = if op == "admin.invite", do: [op], else: ["admin.set-permissions", "admin.remove"]

    taken? =
      Enum.any?(Run.bindings(run), fn other ->
        Enum.any?(group, fn action ->
          (other.id != binding.id or action != op) and
            Map.has_key?(other.raw["sdk_operations"] || %{}, action <> ":" <> key)
        end)
      end)

    if taken?, do: {:error, :local_test_key_conflict}, else: {:ok, :available}
  end

  defp unique_key(_, _, _), do: {:ok, :available}

  defp prepared(entry), do: %{variables: entry["variables"]}

  defp variables("community.create", run, user, binding, %{"slug" => slug} = input) do
    case Repo.get_by(Community, slug: slug) do
      nil ->
        {:ok,
         %{
           "slug" => slug,
           "title" => input["title"] || String.slice("Local #{slug}", 0, 30),
           "desc" => "Local test community for #{run}",
           "logo" => "https://static.groupher.com/icons/cmd/alien_user3.svg"
         }}

      community ->
        if community.user_id == user.id and community.id in binding.raw["communities"] do
          title = get_in(binding.raw, ["community_creation_inputs", slug])

          if title && title != (input["title"] || String.slice("Local #{slug}", 0, 30)) do
            {:error, :local_test_key_conflict}
          else
            with {:ok, _, admin} <- Communities.require_admin(user, slug),
                 do:
                   {:existing,
                    %{communityRef: community.ref, slug: slug, owner: user.login, admin: admin}}
          end
        else
          case Repo.preload(community, :lifecycle).lifecycle do
            %{state: state} when state in [:archived, :pending_destroy, :destroy] ->
              {:error, {:slug_retained, state}}

            _ ->
              {:error, :local_test_community_collision}
          end
        end
    end
  end

  defp variables("community.request-destroy", _, user, binding, %{"slug" => slug}) do
    with {:ok, c} <- CMS.fetch_community(slug, user, inc_views: false, policy_mode: :owner),
         true <- c.user_id == user.id and c.id in binding.raw["communities"],
         {:ok, entry} <- GroupherServer.Seed.Community.RequestDestroy.entry(binding, c) do
      {:ok, %{"community" => slug, "commandId" => entry["command_id"]}}
    else
      _ -> {:error, :local_test_community_not_owned}
    end
  end

  defp variables("admin.invite", run, user, _, input) do
    with {:ok, c} <-
           CMS.fetch_community(input["community"], user, inc_views: false, policy_mode: :admin),
         {:ok, subject, _} <- Run.user(run, input["to"]),
         {:ok, permissions} <- CMS.passport_validate_permissions(:community, input["permissions"]),
         {:ok, entry} <- Admin.Invite.entry(run, input["key"], c, user, subject, permissions) do
      {:ok,
       %{
         "communityRef" => c.ref,
         "type" => "invite",
         "subjectLogin" => subject.login,
         "commandId" => entry["command_id"],
         "permissions" => Jason.encode!(permissions)
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :local_test_key_conflict}
    end
  end

  defp variables("admin.accept", run, user, _, input) do
    case invitation(run, input["invite"]) do
      %{"subject_id" => id, "request_id" => request, "request_revision" => rev} = invitation
      when id == user.id ->
        {:ok,
         %{
           "requestId" => to_string(request),
           "revision" => rev,
           "decision" => "accept",
           "commandId" => invitation["accept_command_id"] || Ecto.UUID.generate()
         }}

      _ ->
        {:error, :local_test_invitation_not_found}
    end
  end

  defp variables(op, run, user, _, input) when op in ["admin.remove", "admin.set-permissions"] do
    with {:ok, c} <-
           CMS.fetch_community(input["community"], user, inc_views: false, policy_mode: :admin),
         {:ok, subject, _} <- Run.user(run, input["member"]),
         action = if(op == "admin.remove", do: :remove, else: :set_permissions),
         {:ok, entry} <- Admin.Membership.prepare(action, run, input, user, subject, c) do
      vars = %{
        "communityRef" => c.ref,
        "memberId" => to_string(entry["member_id"]),
        "revision" => entry["revision"],
        "commandId" => entry["command_id"]
      }

      if action == :remove,
        do: {:ok, vars},
        else: {:ok, Map.put(vars, "permissions", Jason.encode!(entry["permissions"]))}
    end
  end

  defp invitation(run, key) do
    Enum.find_value(Run.bindings(run), &get_in(&1.raw, ["seed_invitations", key]))
  end

  def result(run, %{"alias" => name, "commandId" => id}) do
    with {:ok, _, binding} <- Run.user(run, name),
         {_, %{"result" => result}} <- find(binding, id) do
      {:ok, result}
    else
      _ -> {:error, :local_test_result_unavailable}
    end
  end

  # Only a command ID reserved for the authenticated synthetic user opts into tracking.
  def call(
        %{
          state: :unresolved,
          context: %{cur_user: %{id: user_id} = user},
          arguments: %{command_id: id}
        } = res,
        resolver
      ) do
    binding = Repo.get_by(OauthProvider, user_id: user_id, provider: Run.provider())

    if binding && find(binding, id) do
      run = binding.raw["run"]

      result =
        Repo.transact_result(fn ->
          with {:ok, :pass} <- GroupherServer.Seed.Target.admit(),
               {:ok, :acquired} <- AdvisoryLock.acquire!("local-test-users:#{run}"),
               {:ok, _, current} <- Run.user(run, binding.raw["alias"]),
               {slot, entry} <- find(current, id),
               true <- matches?(entry, res),
               actual = Absinthe.Resolution.call(res, resolver),
               [] <- actual.errors,
               {:ok, raw, summary} <-
                 capture(entry["input"]["operation"], actual.value, current, entry, user),
               {:ok, _} <- store(%{current | raw: raw}, slot, Map.put(entry, "result", summary)) do
            {:ok, actual}
          else
            errors when is_list(errors) -> {:error, errors}
            {:error, _} = error -> error
            _ -> {:error, "Seed operation does not match its reserved input."}
          end
        end)

      case result do
        {:ok, actual} ->
          actual

        {:error, errors} when is_list(errors) ->
          Absinthe.Resolution.put_result(res, {:error, errors})

        {:error, _} ->
          Absinthe.Resolution.put_result(res, {:error, "Seed ownership could not be recorded."})
      end
    else
      Absinthe.Resolution.call(res, resolver)
    end
  end

  def call(res, resolver), do: Absinthe.Resolution.call(res, resolver)

  defp matches?(entry, res) do
    expected =
      Map.new(entry["variables"], fn {key, value} ->
        value = if key == "permissions", do: Jason.decode!(value), else: value
        {Macro.underscore(key), value}
      end)

    args =
      Map.new(res.definition.argument_data, fn {key, value} -> {Atom.to_string(key), value} end)

    @fields[entry["input"]["operation"]] == res.definition.schema_node.identifier and
      args == expected
  end

  defp find(binding, id) do
    Enum.find(binding.raw["sdk_operations"] || %{}, fn {_, entry} ->
      entry["variables"]["commandId"] == id
    end)
  end

  defp store(binding, slot, entry) do
    raw = Map.update(binding.raw, "sdk_operations", %{slot => entry}, &Map.put(&1, slot, entry))
    binding |> Ecto.Changeset.change(raw: raw) |> Repo.update()
  end

  defp capture("community.create", community, binding, entry, user) do
    with {:ok, _, facts} <- Communities.require_admin(user, community.slug),
         true <- facts.isLord and community.user_id == user.id do
      raw =
        binding.raw
        |> Map.update!("communities", &Enum.uniq([community.id | &1]))
        |> Map.update(
          "community_lords",
          %{to_string(community.id) => facts.memberId},
          &Map.put(&1, to_string(community.id), facts.memberId)
        )
        |> Map.update(
          "community_creation_inputs",
          %{community.slug => entry["variables"]["title"]},
          &Map.put(&1, community.slug, entry["variables"]["title"])
        )

      {:ok, raw,
       %{slug: community.slug, communityRef: community.ref, owner: user.login, admin: facts}}
    else
      _ -> {:error, :local_test_lord_unavailable}
    end
  end

  defp capture("community.request-destroy", c, binding, _, _) do
    {:ok, binding.raw,
     %{
       communityRef: c.ref,
       slug: c.slug,
       lifecycle: Repo.preload(c, :lifecycle, force: true).lifecycle.state
     }}
  end

  defp capture("admin.invite", r, binding, entry, user) do
    key = entry["input"]["key"]

    invite = %{
      "community_ref" => entry["variables"]["communityRef"],
      "user_id" => user.id,
      "permissions" => Jason.decode!(entry["variables"]["permissions"]),
      "command_id" => entry["variables"]["commandId"],
      "request_id" => r.id,
      "request_revision" => r.revision,
      "subject_id" => r.subject_user_id
    }

    raw =
      Map.update(binding.raw, "seed_invitations", %{key => invite}, &Map.put_new(&1, key, invite))

    {:ok, raw, %{requestId: r.id, revision: r.revision, status: r.status}}
  end

  defp capture("admin.accept", r, binding, _, _),
    do: {:ok, binding.raw, %{requestId: r.id, revision: r.revision, status: r.status}}

  defp capture("admin.remove", removed, binding, _, _), do: {:ok, binding.raw, removed}

  defp capture("admin.set-permissions", member, binding, entry, _) do
    result =
      Map.take(member, [:member_id, :user_id, :is_lord, :permissions, :revision])
      |> Map.merge(%{
        command_status: "completed",
        subsequent_update: member.revision > entry["variables"]["revision"] + 1
      })

    {:ok, binding.raw, result}
  end
end
