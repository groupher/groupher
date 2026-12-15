defmodule GroupherServerWeb.Middleware.CredentialFieldAudit do
  @moduledoc """
  关联 API/MCP 根字段准入时的凭据、action 与 grant，记录该字段的最终授权结果。

      Channel admission -> captured grant -> Passport / resolver -> record
  """
  @behaviour Absinthe.Middleware

  alias GroupherServer.{Auth, Observer}
  alias Auth.Actor

  @impl true
  def call(%{context: %{mcp_request: true, mcp_action: action}} = resolution, :capture_mcp) do
    community = resolution.arguments[:community] || resolution.arguments[:community_ref]
    grant = Auth.grant_for_community(resolution.context[:actor], community)
    capture(resolution, action, grant)
  end

  def call(%{private: %{__MODULE__ => field}} = resolution, :record) do
    if field.denial do
      record(resolution, field, "deny", field.denial)
    else
      reason = if field.action == "identity.read", do: "identity", else: "ok"
      record(resolution, field, "allow", reason)
    end

    %{resolution | private: Map.delete(resolution.private, __MODULE__)}
  end

  def call(resolution, _), do: resolution

  @doc "Marks a tracked field with the reason supplied by its authorization middleware."
  def deny(%{private: %{__MODULE__ => _}} = resolution, reason) do
    put_in(resolution.private[__MODULE__].denial, reason)
  end

  def deny(resolution, _reason), do: resolution

  @doc "Keeps the channel's matched grant and trusted action for the final field event."
  def capture(
        %{context: %{actor: %Actor{credential: %{id: id, type: type}}}} = resolution,
        action,
        grant
      ) do
    if match?(%{community_id: id} when is_integer(id), grant) do
      Logger.metadata(community_id: grant.community_id)
    end

    field = %{credential_id: id, type: type, grant: grant, action: action, denial: nil}
    put_in(resolution.private[__MODULE__], field)
  end

  def capture(resolution, _action, _grant), do: resolution

  defp record(resolution, field, result, reason) do
    context = resolution.context

    Observer.record_credential_access(
      Map.merge(context[:credential_access] || %{}, %{
        mode: if(context[:api_request], do: :api, else: :mcp),
        type: field.type,
        credential_id: field.credential_id,
        grant_id: field.grant && field.grant.id,
        community_id: field.grant && field.grant.community_id,
        action: field.action,
        result: result,
        reason: reason,
        request_id: context[:http_request_id]
      })
    )
  end
end
