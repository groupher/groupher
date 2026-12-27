defmodule GroupherServer.CMS.Communities.Admins.Requests.InboxAccess do
  @moduledoc """
  独立于 Outbox 保留期，核验管理员请求的原收件人和当前权限。

      原请求 -> 收件人名单与社区版本 -> 当前管理资格
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.CoAuthors.Query, as: CommunityVersions
  alias CMS.Communities.Lifecycle
  alias CMS.Gate.PassportAccess.Store
  alias CMS.Model.{Community, CommunityAdminRequest, CommunityLifecycle}

  @doc "Checks a bounded batch of original occurrences under the recipient lock."
  def proofs(%User{id: recipient}, candidates) when length(candidates) <= 500 do
    ids = for {id, _, _, _} <- candidates, Ecto.UUID.cast(id) == {:ok, id}, do: id

    with true <- Repo.in_transaction?() and length(ids) == length(candidates),
         {:ok, manager} <-
           Store.action_predicate(recipient, {:community_binding, :community}, "admin.invite"),
         rows <- request_proofs(ids, recipient, manager),
         true <- length(rows) == length(Enum.uniq(ids)),
         versions =
           Map.new(rows, fn {_id, {community, version, _, _}} -> {community, version} end),
         {:ok, :current} <- CommunityVersions.verify_community_versions(versions) do
      rows = Map.new(rows)

      {:ok,
       Map.new(candidates, fn {id, community, revision, event} = candidate ->
         proof =
           case Map.get(rows, id) do
             {^community, version, visible, expires_at} ->
               {visible and revision == 1 and event == :created,
                %{Integer.to_string(community) => version}, expires_at}

             _ ->
               {false, %{}, nil}
           end

         {candidate, proof}
       end)}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp request_proofs(ids, recipient, manager) do
    states = Lifecycle.readable_states(:public)
    now = DateTime.utc_now()

    Repo.all(
      from(r in CommunityAdminRequest,
        join: c in Community,
        as: :community,
        on: c.id == r.community_id,
        join: l in CommunityLifecycle,
        on: l.community_id == c.id,
        where: r.id in ^ids and not is_nil(r.original_recipient_ids),
        select:
          {r.id,
           {c.id, l.version,
            l.state in ^states and r.status == :pending and r.revision == 1 and
              r.expires_at > ^now and
              fragment(
                "COALESCE(? = ANY(?), FALSE)",
                type(^recipient, :integer),
                r.original_recipient_ids
              ) and
              (r.created_by_id == ^recipient or r.subject_user_id == ^recipient or
                 exists(subquery(manager))), r.expires_at}}
      )
    )
  end

  @doc "Returns account IDs to add to the Community-first lock plan."
  def lock_ids(%CommunityAdminRequest{original_recipient_ids: ids}), do: ids || []
  def lock_ids(nil), do: []

  @doc "Advances the original recipients' revisions under their existing account locks."
  def invalidate(%CommunityAdminRequest{original_recipient_ids: ids}, now)
      when is_list(ids) and ids != [] do
    Messaging.invalidate_inbox_access_in_transaction(ids, now)
  end

  def invalidate(%CommunityAdminRequest{}, _now) do
    {:error, :admin_request_recipient_proof_missing}
  end

  @doc "Checks the original creation proof when delivering an invitation or application."
  def verify_creation(id, community_id, 1, recipient, action) do
    with true <- Repo.in_transaction?(),
         %CommunityAdminRequest{original_recipient_ids: ids, type: ^action} = request <-
           Repo.get_by(CommunityAdminRequest, id: id, community_id: community_id),
         true <- is_list(ids) and recipient in ids do
      if request.status == :pending and request.revision == 1 do
        {:ok, :current}
      else
        {:ok, :superseded}
      end
    else
      _ -> {:error, :invalid_snapshot}
    end
  end

  def verify_creation(_, _, _, _, _), do: {:error, :invalid_snapshot}
end
