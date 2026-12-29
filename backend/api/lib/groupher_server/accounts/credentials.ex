defmodule GroupherServer.Accounts.Credentials do
  @moduledoc """
  Unified API/MCP credential lifecycle.

      Bearer secret -> credential digest -> grants + user
  """
  require Logger
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.{Credential, CredentialGrant, CredentialManagementAudit}

  @doc "Verifies a credential for one transport and loads its user and grants."
  def verify(raw_secret, mode) when mode in [:api, :mcp] do
    digest = :crypto.hash(:sha256, raw_secret)

    query =
      from(c in Credential,
        where:
          c.type == :manual and c.mode == ^mode and c.secret_digest == ^digest and
            is_nil(c.revoked_at) and
            c.expires_at > ^DateTime.utc_now(),
        preload: [:user, grants: :community]
      )

    case Repo.one(query, log: false) do
      %Credential{} = credential ->
        if Plug.Crypto.secure_compare(credential.secret_digest, digest) do
          touch_last_used(credential.id)
          {:ok, credential}
        else
          {:error, :invalid_token}
        end

      nil ->
        {:error, :invalid_token}
    end
  end

  def verify(_, _), do: {:error, :invalid_token}

  @doc "Verifies an API credential."
  def verify_api(raw), do: verify(raw, :api)

  @doc "Verifies an MCP credential."
  def verify_mcp(raw), do: verify(raw, :mcp)

  @doc "Checks the credential backing OAuth issuance using the signed MCP binding."
  def check_mcp_authorization(binding) do
    with {:ok, _credential} <- bound_mcp_credential(binding) do
      {:ok, :active}
    end
  end

  @doc "Revokes only the OAuth credential identified by the verified lifecycle binding."
  def cancel_mcp_authorization(binding, request_id) do
    case bound_mcp_credential(binding) do
      {:ok, credential} -> revoke(credential, credential.user_id, request_id)
      {:error, _} = error -> error
    end
  end

  defp bound_mcp_credential(%{credential_id: id, user_subject: subject} = binding) do
    query =
      from(c in Credential,
        join: u in assoc(c, :user),
        where:
          c.id == ^id and c.mode == :mcp and c.type == :oauth and
            c.authorization_id == ^binding.authorization_id and c.client_id == ^binding.client_id and
            is_nil(c.revoked_at) and c.expires_at > ^DateTime.utc_now(),
        preload: [user: u]
      )

    case Repo.one(query, log: false) do
      %Credential{} = credential ->
        if Accounts.Profiles.delegation_subject(credential.user) == "user:" <> subject do
          {:ok, credential}
        else
          {:error, :invalid_token}
        end

      nil ->
        {:error, :invalid_token}
    end
  end

  @doc "Loads current grants only for business requests with a verified binding."
  def verify_mcp_delegation(binding) do
    with {:ok, credential} <- bound_mcp_credential(binding) do
      credential = Repo.preload(credential, grants: :community)
      touch_last_used(credential.id)
      {:ok, credential}
    end
  end

  @doc "Records credential use at most once per five-minute window after successful authentication."
  def touch_last_used(id, sample \\ System.monotonic_time(:second), repo \\ Repo) do
    key = {__MODULE__, :last_used, id}
    previous = :persistent_term.get(key, nil)

    if is_nil(previous) or sample - previous >= 300 do
      now = DateTime.truncate(DateTime.utc_now(), :second)

      repo.update_all(
        from(c in Credential,
          where:
            c.id == ^id and
              (is_nil(c.last_used_at) or c.last_used_at <= ^DateTime.add(now, -300))
        ),
        set: [last_used_at: now]
      )

      :persistent_term.put(key, sample)
      maybe_cleanup_last_used(sample)
    end

    {:ok, nil}
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] ->
      Logger.warning("credential last_used_at update failed", credential_id: id)
      {:error, error.__struct__}
  end

  defp maybe_cleanup_last_used(now) do
    counter_key = {__MODULE__, :last_used_counter}
    count = :persistent_term.get(counter_key, 0) + 1
    :persistent_term.put(counter_key, count)

    if rem(count, 1000) == 0 do
      for {{__MODULE__, :last_used, _id} = key, timestamp} <- :persistent_term.get(),
          now - timestamp > 600 do
        :persistent_term.erase(key)
      end
    end

    {:ok, nil}
  end

  @doc "Creates a credential and its grants in one transaction."
  def create(mode, user, name, grants, expires_at, request_id) when mode in [:api, :mcp] do
    secret = secret_for(mode)

    credential = %Credential{
      mode: mode,
      type: :manual,
      name: String.trim(name),
      secret_prefix: String.slice(secret, 0, 10),
      secret_digest: :crypto.hash(:sha256, secret),
      expires_at: DateTime.truncate(expires_at, :second)
    }

    with {:ok, saved} <- insert_credential(credential, user, grants, request_id) do
      {:ok, %{credential: saved, token: secret}}
    end
  end

  @doc "Persists the consent once, without generating a bearer secret."
  def issue_mcp_credential(user, binding, grants, request_id) do
    credential = %Credential{
      mode: :mcp,
      type: :oauth,
      name: String.trim(binding.client_name),
      authorization_id: binding.authorization_id,
      client_id: binding.client_id,
      expires_at: DateTime.utc_now() |> DateTime.add(30, :day) |> DateTime.truncate(:second)
    }

    insert_credential(credential, user, grants, request_id)
  end

  defp insert_credential(credential, user, grants, request_id) do
    changeset =
      Ecto.Changeset.change(credential, user_id: user.id, issuer_id: user.id)
      |> Ecto.Changeset.unique_constraint(:authorization_id)

    Repo.transaction(fn ->
      with {:ok, _} <- lock_lord_memberships(user.id, grants),
           {:ok, credential} <- Repo.insert(changeset, log: false),
           {:ok, credential} <- insert_grants(credential, grants) do
        audit_credential(credential, %{
          credential_id: credential.id,
          actor_id: user.id,
          event_type: "credential.create",
          permissions_after: %{},
          result: "ok",
          request_id: request_id
        })

        for grant <- credential.grants do
          audit_credential(credential, %{
            credential_id: credential.id,
            grant_id: grant.id,
            actor_id: user.id,
            community_id: grant.community_id,
            event_type: "grant.create",
            permissions_after: grant.permissions,
            result: "ok",
            request_id: request_id
          })
        end

        credential
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp insert_grants(credential, grants) do
    Enum.reduce_while(grants, {:ok, credential}, fn %{
                                                      community_id: community_id,
                                                      permissions: permissions
                                                    },
                                                    {:ok, credential} ->
      case Repo.insert(
             %CredentialGrant{
               credential_id: credential.id,
               community_id: community_id,
               permissions: permissions
             },
             log: false
           ) do
        {:ok, _grant} -> {:cont, {:ok, credential}}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
    |> case do
      {:ok, credential} ->
        {:ok, Repo.preload(credential, [:issuer, grants: :community], force: true)}

      error ->
        error
    end
  end

  @doc "Adds one community grant under a locked credential."
  def add_grant(credential, community, prepare_permissions, actor_id, request_id) do
    Repo.transaction(fn ->
      with {:ok, credential} <- lock_active(credential.id),
           {:ok, _} <- lock_grant_authority(credential, community.id, actor_id, :edit),
           false <- grant?(credential.id, community.id),
           {:ok, permissions} <- prepare_permissions.(credential.mode),
           {:ok, grant} <-
             Repo.insert(
               %CredentialGrant{
                 credential_id: credential.id,
                 community_id: community.id,
                 permissions: permissions
               },
               log: false
             ) do
        audit_credential(credential, %{
          credential_id: credential.id,
          grant_id: grant.id,
          actor_id: actor_id,
          community_id: community.id,
          event_type: "grant.create",
          permissions_after: permissions,
          result: "ok",
          request_id: request_id
        })

        Repo.preload(credential, [:issuer, grants: :community], force: true)
      else
        true -> Repo.rollback(:grant_exists)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc "Replaces one grant's permissions under a locked credential."
  def update_grant(credential, community, prepare_permissions, actor_id, request_id) do
    Repo.transaction(fn ->
      with {:ok, credential} <- lock_active(credential.id),
           {:ok, _} <- lock_grant_authority(credential, community.id, actor_id, :edit),
           %CredentialGrant{} = grant <- lock_grant(credential.id, community.id),
           {:ok, permissions} <- prepare_permissions.(credential.mode, grant.permissions) do
        before = grant.permissions

        case Repo.update(Ecto.Changeset.change(grant, permissions: permissions), log: false) do
          {:ok, _grant} ->
            audit_credential(credential, %{
              credential_id: credential.id,
              grant_id: grant.id,
              actor_id: actor_id,
              community_id: community.id,
              event_type: "grant.update",
              permissions_before: before,
              permissions_after: permissions,
              result: "ok",
              request_id: request_id
            })

            Repo.preload(credential, [:issuer, grants: :community], force: true)

          {:error, reason} ->
            Repo.rollback(reason)
        end
      else
        nil -> Repo.rollback(:grant_not_found)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc "Deletes one grant under a locked active credential."
  def revoke_grant(credential, community, actor_id, request_id) do
    Repo.transaction(fn ->
      with {:ok, credential} <- lock_active(credential.id),
           {:ok, _} <- lock_grant_authority(credential, community.id, actor_id, :revoke),
           %CredentialGrant{} = grant <- lock_grant(credential.id, community.id) do
        before = grant.permissions
        {:ok, _} = Repo.delete(grant, log: false)

        audit_credential(credential, %{
          credential_id: credential.id,
          grant_id: grant.id,
          actor_id: actor_id,
          community_id: community.id,
          event_type: "grant.revoke",
          permissions_before: before,
          result: "ok",
          request_id: request_id
        })

        Repo.preload(credential, [:issuer, grants: :community], force: true)
      else
        nil -> Repo.rollback(:grant_not_found)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc "Rotates a secret without changing grants."
  def rotate(credential, actor_id, request_id) do
    secret = secret_for(credential.mode)

    Repo.transaction(fn ->
      with {:ok, credential} <- lock_active(credential.id),
           :manual <- credential.type do
        {:ok, credential} =
          Repo.update(
            Ecto.Changeset.change(credential,
              secret_digest: :crypto.hash(:sha256, secret),
              secret_prefix: String.slice(secret, 0, 10)
            ),
            log: false
          )

        audit_credential(credential, %{
          credential_id: credential.id,
          actor_id: actor_id,
          event_type: "credential.rotate",
          result: "ok",
          request_id: request_id
        })

        %{
          credential: Repo.preload(credential, [:issuer, grants: :community], force: true),
          token: secret
        }
      else
        :oauth -> Repo.rollback(:permission_denied)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc "Revokes the credential and keeps grant rows as history."
  def revoke(credential, actor_id, request_id) do
    Repo.transaction(fn ->
      with {:ok, credential} <- lock(credential.id),
           {:ok, grants} <- revocable_grants(credential, actor_id) do
        already_revoked? = not is_nil(credential.revoked_at)

        credential =
          if already_revoked? do
            credential
          else
            {:ok, credential} =
              Repo.update(
                Ecto.Changeset.change(credential,
                  revoked_at: DateTime.truncate(DateTime.utc_now(), :second)
                ),
                log: false
              )

            credential
          end

        if not already_revoked? do
          audit_credential(credential, %{
            credential_id: credential.id,
            actor_id: actor_id,
            event_type: "credential.revoke",
            result: "ok",
            request_id: request_id
          })

          for grant <- grants do
            audit_credential(credential, %{
              credential_id: credential.id,
              grant_id: grant.id,
              actor_id: actor_id,
              community_id: grant.community_id,
              event_type: "grant.revoke",
              permissions_before: grant.permissions,
              result: "ok",
              request_id: request_id
            })
          end
        end

        Repo.preload(credential, [:issuer, grants: :community], force: true)
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc "Loads a credential with grants for management checks."
  def get(id) do
    case Repo.one(
           from(c in Credential,
             where: c.id == ^id,
             preload: [:user, :issuer, grants: :community]
           )
         ) do
      nil -> {:error, :not_found}
      credential -> {:ok, credential}
    end
  end

  @doc "Pages visible credentials for one browser user."
  def page(user_id, lord_ids, filters, pagi) do
    query = visible_query(user_id, filters, lord_ids)

    total = Repo.aggregate(query, :count, :id)

    entries =
      query
      |> order_by([c], desc: c.inserted_at, desc: c.id)
      |> limit(^pagi.limit)
      |> offset(^pagi.offset)
      |> preload([:issuer, grants: :community])
      |> Repo.all()

    %{entries: entries, total_count: total}
  end

  defp visible_query(user_id, filters, lord_ids) do
    query =
      from(c in Credential,
        where:
          c.user_id == ^user_id or
            c.id in subquery(
              from(g in CredentialGrant,
                where: g.community_id in ^lord_ids,
                select: g.credential_id
              )
            )
      )

    query =
      case filters[:mode] do
        nil -> query
        mode -> where(query, [c], c.mode == ^mode)
      end

    query =
      case filters[:community_id] do
        nil ->
          query

        community_id ->
          if community_id in lord_ids do
            where(
              query,
              [c],
              c.id in subquery(
                from(g in CredentialGrant,
                  where: g.community_id == ^community_id,
                  select: g.credential_id
                )
              )
            )
          else
            where(
              query,
              [c],
              c.user_id == ^user_id and
                c.id in subquery(
                  from(g in CredentialGrant,
                    where: g.community_id == ^community_id,
                    select: g.credential_id
                  )
                )
            )
          end
      end

    now = DateTime.utc_now()

    case filters[:status] do
      :revoked -> where(query, [c], not is_nil(c.revoked_at))
      :active -> where(query, [c], is_nil(c.revoked_at) and c.expires_at > ^now)
      :expired -> where(query, [c], is_nil(c.revoked_at) and c.expires_at <= ^now)
      _ -> query
    end
  end

  defp lock_lord_memberships(actor_id, grants) do
    CMS.lock_community_lord_memberships(actor_id, Enum.map(grants, & &1.community_id))
  end

  defp revocable_grants(credential, actor_id) do
    grants = Repo.all(from(g in CredentialGrant, where: g.credential_id == ^credential.id))

    cond do
      credential.user_id == actor_id ->
        {:ok, grants}

      grants != [] ->
        with {:ok, _} <- lock_lord_memberships(actor_id, grants) do
          {:ok, grants}
        end

      true ->
        {:error, :permission_denied}
    end
  end

  @doc "Returns whether the credential is currently active."
  def active?(%Credential{revoked_at: nil, expires_at: expires_at}) do
    DateTime.compare(expires_at, DateTime.utc_now()) == :gt
  end

  def active?(_), do: false

  @doc "Returns whether the credential has a grant for the community."
  def grant?(credential_id, community_id) do
    Repo.exists?(
      from(g in CredentialGrant,
        where: g.credential_id == ^credential_id and g.community_id == ^community_id
      )
    )
  end

  defp lock_active(id) do
    with {:ok, credential} <- lock(id) do
      if active?(credential), do: {:ok, credential}, else: {:error, :inactive}
    end
  end

  defp lock(id) do
    case Repo.one(from(c in Credential, where: c.id == ^id, lock: "FOR UPDATE")) do
      nil -> {:error, :not_found}
      credential -> {:ok, credential}
    end
  end

  defp lock_grant(credential_id, community_id) do
    Repo.one(
      from(g in CredentialGrant,
        where: g.credential_id == ^credential_id and g.community_id == ^community_id,
        lock: "FOR UPDATE"
      )
    )
  end

  # Single-grant writers lock the credential first, then the acting Lord's
  # membership, then the grant (or insert it under the parent lock).
  defp lock_grant_authority(%{user_id: owner}, _, owner, :revoke), do: {:ok, :owner}

  defp lock_grant_authority(%{user_id: owner}, _, actor, :edit) when owner != actor do
    {:error, :permission_denied}
  end

  defp lock_grant_authority(_, community_id, actor_id, _) do
    CMS.lock_community_lord_memberships(actor_id, [community_id])
  end

  defp secret_for(:api) do
    "grp_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  end

  defp secret_for(:mcp) do
    "mcp_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  end

  @doc "Records a credential management failure after the operation rolls back."
  def record_management_audit(attrs) do
    opts = if Repo.in_transaction?(), do: [log: false, mode: :savepoint], else: [log: false]

    case Repo.insert(audit_row(attrs), opts) do
      {:ok, event} -> {:ok, event}
      {:error, _} -> management_audit_failed(attrs)
    end
  rescue
    _ -> management_audit_failed(attrs)
  end

  defp audit_credential(credential, attrs) do
    audit(Map.merge(attrs, %{mode: credential.mode, type: credential.type}))
  end

  defp audit(attrs) do
    Repo.insert!(audit_row(attrs), log: false)
  end

  defp audit_row(attrs) do
    struct(CredentialManagementAudit, Map.put(attrs, :inserted_at, DateTime.utc_now(:second)))
  end

  defp management_audit_failed(attrs) do
    Logger.warning("credential management audit could not be recorded",
      request_id: attrs[:request_id]
    )

    {:error, :credential_management_audit_not_recorded}
  end
end
