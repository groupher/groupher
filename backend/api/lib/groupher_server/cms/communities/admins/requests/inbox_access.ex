defmodule GroupherServer.CMS.Communities.Admins.Requests.InboxAccess do
  @moduledoc "Uses the request's original recipient proof independently of Outbox retention."

  alias GroupherServer.{Messaging, Repo}
  alias GroupherServer.CMS.Model.CommunityAdminRequest

  @doc "Returns account IDs to add to the Community-first lock plan."
  def lock_ids(%CommunityAdminRequest{original_recipient_ids: ids}), do: ids || []
  def lock_ids(nil), do: []

  @doc "Advances the original recipients' revisions under their existing account locks."
  def invalidate(%CommunityAdminRequest{original_recipient_ids: ids}, now)
      when is_list(ids) and ids != [] do
    Messaging.invalidate_inbox_access_in_transaction(ids, now)
  end

  def invalidate(%CommunityAdminRequest{}, _now),
    do: {:error, :admin_request_recipient_proof_missing}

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
