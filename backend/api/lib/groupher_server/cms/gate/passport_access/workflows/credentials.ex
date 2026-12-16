defmodule GroupherServer.CMS.Gate.PassportAccess.Workflows.Credentials do
  @moduledoc """
  Unified API/MCP credential management under community Lord authority.

      Browser session -> Credential workflow -> Credential + Grant
  """

  alias GroupherServer.{Accounts, CMS, ErrorCat, Passport}
  alias CMS.Communities.Admins.Lords
  alias CMS.Gate.PassportAccess
  alias PassportAccess.ErrorCat, as: PassportErrorCat
  alias PassportAccess.Mcp

  @default_page 1
  @default_size 20
  @max_size 100

  def communities(user) do
    {:ok, Lords.communities(user.id)}
  end

  def options(community_ref, user, open_actions) do
    with {:ok, community} <- resolve_community(community_ref),
         true <- Lords.member?(user.id, community.id),
         {:ok, scope} <- PassportAccess.community_scope(user, community) do
      options =
        for action <- editable_actions(open_actions, user, scope) do
          %{action: action, requires: requirements(action)}
        end

      {:ok, options}
    else
      _ -> {:error, permission_denied()}
    end
  end

  def page(user, args) do
    with {:ok, filters} <- filters(args),
         {:ok, page, size} <- pagination(args[:pagi]) do
      filters = Map.put(filters, :limit, size) |> Map.put(:offset, (page - 1) * size)
      ids = Lords.community_ids(user.id)

      result =
        Accounts.page_credentials(user.id, ids, filters, %{limit: size, offset: filters.offset})

      lord_ids = MapSet.new(ids)

      {:ok,
       %{
         entries: Enum.map(result.entries, &decorate(&1, user, lord_ids)),
         total_count: result.total_count
       }}
    end
  end

  def issue_mcp_credential(user, binding, request_id) do
    grants =
      case binding.community do
        nil -> []
        slug -> [%{community: slug, permissions: %{"analysis.web.read" => true}}]
      end

    with true <- Accounts.delegation_subject(user) == "user:" <> binding.user_subject,
         {:ok, _} <- validate_name(binding.client_name),
         {:ok, prepared} <- prepare_grants(grants, user, :mcp, Mcp.open_actions()) do
      Accounts.issue_mcp_credential(user, binding, prepared, request_id)
    else
      false -> {:error, permission_denied()}
      {:error, _} = error -> error
    end
  end

  def create(user, args, open_actions) do
    with {:ok, _} <- validate_mode(args.mode),
         {:ok, _} <- validate_name(args.name),
         {:ok, expires_at} <- future_expiry(args.expires_at),
         {:ok, grants} <- prepare_grants(args.grants, user, args.mode, open_actions),
         {:ok, _} <- require_lord_for_empty(grants, user),
         {:ok, result} <-
           Accounts.create_credential(
             args.mode,
             user,
             String.trim(args.name),
             grants,
             expires_at,
             request_id()
           ) do
      {:ok, %{credential: decorate_credential(result.credential, user), token: result.token}}
    else
      {:error, _} = error ->
        Accounts.record_credential_management_audit(%{
          actor_id: user.id,
          mode: if(args.mode in [:api, :mcp], do: args.mode),
          type: :manual,
          event_type: "credential.create_failed",
          result: "error",
          request_id: request_id()
        })

        if error == {:error, :permission_denied} do
          {:error, permission_denied()}
        else
          error
        end

      other ->
        other
    end
  end

  def add_grant(user, args, actions_by_mode) do
    with {:ok, credential} <- load(args.id),
         {:ok, _} <- owner_only(credential, user),
         {:ok, _} <- active(credential),
         {:ok, community} <- resolve_community(args.community) do
      prepare = fn mode ->
        validate_permissions(
          mode,
          args.permissions,
          user,
          community,
          Map.fetch!(actions_by_mode, mode)
        )
      end

      case Accounts.add_credential_grant(
             credential,
             community,
             prepare,
             user.id,
             request_id()
           ) do
        {:ok, updated} ->
          {:ok, decorate_credential(updated, user)}

        {:error, reason} ->
          audit_grant_failure(credential, community, user, "grant.create_failed")
          {:error, grant_error(reason)}
      end
    end
  end

  def update_grant(user, args, actions_by_mode) do
    with {:ok, credential} <- load(args.id),
         {:ok, _} <- owner_only(credential, user),
         {:ok, _} <- active(credential),
         {:ok, community} <- resolve_community(args.community) do
      prepare = fn mode, current ->
        update_permissions(
          mode,
          current,
          args.permissions,
          user,
          community,
          Map.fetch!(actions_by_mode, mode)
        )
      end

      case Accounts.update_credential_grant(
             credential,
             community,
             prepare,
             user.id,
             request_id()
           ) do
        {:ok, updated} ->
          {:ok, decorate_credential(updated, user)}

        {:error, reason} ->
          audit_grant_failure(credential, community, user, "grant.update_failed")
          {:error, grant_error(reason)}
      end
    end
  end

  def revoke_grant(user, args) do
    with {:ok, credential} <- load(args.id),
         {:ok, _} <- active(credential),
         {:ok, community} <- resolve_community(args.community) do
      case Accounts.revoke_credential_grant(
             credential,
             community,
             user.id,
             request_id()
           ) do
        {:ok, updated} ->
          {:ok, decorate_credential(updated, user)}

        {:error, reason} ->
          audit_grant_failure(credential, community, user, "grant.revoke_failed")
          {:error, grant_error(reason)}
      end
    end
  end

  def rotate(user, args) do
    with {:ok, credential} <- load(args.id),
         {:ok, _} <- owner_only(credential, user),
         {:ok, _} <- active(credential),
         :manual <- credential.type,
         {:ok, result} <- Accounts.rotate_credential(credential, user.id, request_id()) do
      {:ok, %{credential: decorate_credential(result.credential, user), token: result.token}}
    else
      :oauth -> {:error, permission_denied()}
      {:error, _} = error -> error
    end
  end

  def revoke(user, args) do
    with {:ok, credential} <- load(args.id),
         {:ok, _} <- revoke_authority(credential, user) do
      case Accounts.revoke_credential(credential, user.id, request_id()) do
        {:ok, _} -> {:ok, decorated(credential.id, user)}
        {:error, :permission_denied} -> {:error, permission_denied()}
        {:error, _} = error -> error
      end
    end
  end

  defp decorated(id, user) do
    with {:ok, credential} <- Accounts.get_credential(id) do
      lord_ids = MapSet.new(Lords.community_ids(user.id))
      decorate(credential, user, lord_ids)
    end
  end

  defp decorate_credential(credential, user) do
    lord_ids = MapSet.new(Lords.community_ids(user.id))
    decorate(credential, user, lord_ids)
  end

  defp decorate(credential, user, lord_ids) do
    owner? = credential.user_id == user.id
    grants = visible_grants(credential, user, owner?, lord_ids)
    active? = active?(credential)

    %{
      id: credential.id,
      user_id: credential.user_id,
      is_owner: owner?,
      issuer: credential.issuer,
      mode: credential.mode,
      type: credential.type,
      name: credential.name,
      prefix: credential.secret_prefix,
      issued_at: credential.inserted_at,
      expires_at: credential.expires_at,
      revoked_at: credential.revoked_at,
      status: credential_status(credential, active?),
      last_used_at: credential.last_used_at,
      grants: Enum.map(grants, &decorate_grant(&1, credential, lord_ids, owner?, active?)),
      can_revoke_credential: can_revoke_credential?(credential, lord_ids, owner?, active?),
      can_rotate: credential.type == :manual and owner? and active?,
      can_update: owner? and active?,
      unmanaged_grant_count:
        if(owner?, do: 0, else: Enum.count(credential.grants, &(not lord_grant?(lord_ids, &1))))
    }
  end

  defp decorate_grant(grant, _credential, lord_ids, owner?, active?) do
    lord? = lord_grant?(lord_ids, grant)

    %{
      id: grant.id,
      community: grant.community,
      permissions: grant.permissions,
      can_update: active? and owner? and lord?,
      can_revoke: active? and (owner? or lord?)
    }
  end

  defp visible_grants(credential, _user, true, _lord_ids), do: credential.grants

  defp visible_grants(credential, _user, false, lord_ids) do
    Enum.filter(credential.grants, &lord_grant?(lord_ids, &1))
  end

  defp lord_grant?(lord_ids, grant), do: MapSet.member?(lord_ids, grant.community_id)

  defp can_revoke_credential?(credential, _lord_ids, true, _active?) do
    is_nil(credential.revoked_at)
  end

  defp can_revoke_credential?(credential, lord_ids, false, active?) do
    active? and credential.grants != [] and
      Enum.all?(credential.grants, &lord_grant?(lord_ids, &1))
  end

  defp credential_status(%{revoked_at: revoked_at}, _active?) when not is_nil(revoked_at) do
    :revoked
  end

  defp credential_status(_credential, true), do: :active
  defp credential_status(_credential, false), do: :expired

  defp request_id do
    Process.get(:credential_request_id) || Ecto.UUID.generate()
  end

  defp require_lord_for_empty([], user) do
    case Lords.communities(user.id) do
      [] -> {:error, permission_denied()}
      _ -> {:ok, nil}
    end
  end

  defp require_lord_for_empty(_grants, _user), do: {:ok, nil}

  defp prepare_grants([], _user, :api, _open_actions) do
    {:error, invalid_request("API credentials require at least one grant")}
  end

  defp prepare_grants(grants, user, mode, open_actions) do
    Enum.reduce_while(grants, {:ok, []}, fn grant, {:ok, acc} ->
      with {:ok, community} <- resolve_community(grant.community),
           true <- Lords.member?(user.id, community.id),
           false <- Enum.any?(acc, &(&1.community_id == community.id)),
           {:ok, permissions} <-
             validate_permissions(mode, grant.permissions, user, community, open_actions) do
        {:cont, {:ok, acc ++ [%{community_id: community.id, permissions: permissions}]}}
      else
        false -> {:halt, {:error, permission_denied()}}
        true -> {:halt, {:error, conflict("duplicate community grant")}}
        {:error, _} = error -> {:halt, error}
        _ -> {:halt, {:error, invalid_request("invalid grant")}}
      end
    end)
  end

  defp update_permissions(mode, current, submitted, user, community, open_actions)
       when is_map(submitted) do
    with {:ok, scope} <- PassportAccess.community_scope(user, community) do
      editable = editable_actions(open_actions, user, scope)
      locked = Map.drop(current, editable)
      selected = Map.take(submitted, editable)
      final = Map.merge(locked, selected)

      cond do
        not Enum.all?(submitted, fn {key, value} ->
          value == true and (key in editable or Map.get(locked, key) == true)
        end) ->
          {:error, invalid_request("invalid permissions")}

        mode == :api and map_size(final) == 0 ->
          {:error, invalid_request("API grants require at least one permission")}

        Enum.all?(Map.keys(final), fn action ->
          Enum.all?(requirements(action), &(Map.get(final, &1) == true))
        end) ->
          {:ok, final}

        true ->
          {:error, invalid_request("invalid permissions")}
      end
    end
  end

  defp update_permissions(_, _, _, _, _, _), do: {:error, invalid_request("invalid permissions")}

  defp validate_permissions(:api, permissions, _user, _community, _open_actions)
       when is_map(permissions) and map_size(permissions) == 0 do
    {:error, invalid_request("API grants require at least one permission")}
  end

  defp validate_permissions(_type, permissions, user, community, open_actions)
       when is_map(permissions) do
    with {:ok, normalized} <- Passport.validate_permissions(:community, permissions),
         true <- Enum.all?(Map.keys(permissions), &(&1 in open_actions)),
         true <- Enum.all?(Map.keys(permissions), &(Map.get(permissions, &1) == true)),
         {:ok, scope} <- PassportAccess.community_scope(user, community),
         true <- Enum.all?(Map.keys(normalized), &allowed?(user, scope, &1)) do
      {:ok, normalized}
    else
      _ -> {:error, invalid_request("invalid permissions")}
    end
  end

  defp validate_permissions(_type, _permissions, _user, _community, _) do
    {:error, invalid_request("invalid permissions")}
  end

  defp editable_actions(open_actions, user, scope) do
    Enum.filter(open_actions, fn action ->
      match?({:ok, %{scope: :community, grantable: true}}, Passport.action(action)) and
        allowed?(user, scope, action)
    end)
  end

  defp allowed?(user, scope, action) do
    case Passport.allowed?(user, scope, action) do
      true -> true
      {:ok, true} -> true
      _ -> false
    end
  end

  defp requirements(action) do
    case Passport.requirements(action) do
      {:ok, direct} -> Enum.uniq(direct ++ Enum.flat_map(direct, &transitive_requirements/1))
      _ -> []
    end
  end

  defp transitive_requirements(action) do
    case Passport.requirements(action) do
      {:ok, direct} -> direct ++ Enum.flat_map(direct, &transitive_requirements/1)
      _ -> []
    end
  end

  defp filters(args) do
    with {:ok, mode} <- optional_mode(args[:mode]),
         {:ok, status} <- optional_status(args[:status]),
         {:ok, community} <- optional_community(args[:community]) do
      {:ok,
       %{
         mode: mode,
         status: status,
         community_id: community && community.id
       }}
    end
  end

  @doc "按照凭据列表的实际默认值和范围规范化 Offset 页大小。"
  @spec page_size(map() | nil) :: pos_integer()
  def page_size(pagi), do: min(max(pagi[:size] || @default_size, 1), @max_size)

  defp pagination(pagi) do
    page = max(pagi[:page] || @default_page, 1)
    {:ok, page, page_size(pagi)}
  end

  defp load(id) do
    with {:ok, id} <- cast_id(id),
         {:ok, credential} <- Accounts.get_credential(id) do
      {:ok, credential}
    else
      _ -> {:error, not_found("credential not found")}
    end
  end

  defp cast_id(id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, value} when is_integer(value) and value > 0 -> {:ok, value}
      _ -> {:error, :invalid_id}
    end
  end

  defp resolve_community(ref) do
    case GroupherServer.CMS.FrontDesk.community(ref) do
      {:ok, community} -> {:ok, community}
      _ -> {:error, not_found("community not found")}
    end
  end

  defp owner_only(credential, user) do
    if credential.user_id == user.id, do: {:ok, nil}, else: {:error, permission_denied()}
  end

  defp lord_of_all?(user, grants) do
    lord_ids = MapSet.new(Lords.community_ids(user.id))
    Enum.all?(grants, &MapSet.member?(lord_ids, &1.community_id))
  end

  defp revoke_authority(credential, user) do
    cond do
      credential.user_id == user.id ->
        {:ok, nil}

      credential.grants != [] and lord_of_all?(user, credential.grants) ->
        active(credential)

      true ->
        {:error, permission_denied()}
    end
  end

  defp active(credential) do
    if active?(credential) do
      {:ok, nil}
    else
      {:error, invalid_request("credential is not active")}
    end
  end

  defp active?(credential) do
    is_nil(credential.revoked_at) and
      DateTime.compare(credential.expires_at, DateTime.utc_now()) == :gt
  end

  defp future_expiry(%DateTime{} = expires_at) do
    if DateTime.compare(expires_at, DateTime.utc_now()) == :gt do
      {:ok, DateTime.truncate(expires_at, :second)}
    else
      {:error, invalid_request("expiresAt must be in the future")}
    end
  end

  defp future_expiry(_), do: {:error, invalid_request("invalid expiresAt")}

  defp validate_name(name) when is_binary(name) do
    trimmed = String.trim(name)

    if byte_size(trimmed) > 0 and String.length(trimmed) <= 80 do
      {:ok, nil}
    else
      {:error, invalid_request("name must be between 1 and 80 characters")}
    end
  end

  defp validate_name(_), do: {:error, invalid_request("name is required")}

  defp validate_mode(mode) when mode in [:api, :mcp], do: {:ok, nil}
  defp validate_mode(_), do: {:error, invalid_request("invalid credential mode")}

  defp optional_mode(nil), do: {:ok, nil}
  defp optional_mode(mode) when mode in [:api, :mcp], do: {:ok, mode}
  defp optional_mode(_), do: {:error, invalid_request("invalid credential mode")}

  defp optional_status(nil), do: {:ok, nil}
  defp optional_status(status) when status in [:active, :revoked, :expired], do: {:ok, status}
  defp optional_status(_), do: {:error, invalid_request("invalid credential status")}

  defp optional_community(nil), do: {:ok, nil}
  defp optional_community(ref), do: resolve_community(ref)

  defp audit_grant_failure(credential, community, user, event_type) do
    Accounts.record_credential_management_audit(%{
      credential_id: credential.id,
      community_id: community.id,
      actor_id: user.id,
      mode: credential.mode,
      type: credential.type,
      event_type: event_type,
      result: "error",
      request_id: request_id()
    })
  end

  defp grant_error(%ErrorCat.Error{} = reason), do: reason
  defp grant_error(:inactive), do: conflict("credential is not active")
  defp grant_error(:grant_exists), do: conflict("grant already exists")
  defp grant_error(:grant_not_found), do: not_found("grant not found")
  defp grant_error(:not_found), do: not_found("credential not found")
  defp grant_error(:permission_denied), do: permission_denied()
  defp grant_error(_), do: invalid_request("invalid grant")

  defp permission_denied, do: PassportErrorCat.permission_denied()
  defp not_found(message), do: PassportErrorCat.credential_not_found(message)
  defp conflict(message), do: PassportErrorCat.credential_conflict(message)
  defp invalid_request(message), do: PassportErrorCat.credential_invalid(message)
end
