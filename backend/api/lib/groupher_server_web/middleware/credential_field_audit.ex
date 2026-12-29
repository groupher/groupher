defmodule GroupherServerWeb.Middleware.CredentialFieldAudit do
  @moduledoc """
  关联 API/MCP 根字段准入时的凭据、action 与 grant，记录该字段的最终授权结果。

      Channel admission -> captured grant -> Passport / resolver -> record
  """
  @behaviour Absinthe.Middleware

  alias GroupherServer.{Auth, Monitor}
  alias Auth.Actor

  @impl true
  def call(%{context: %{actor: %Actor{credential: credential}}} = resolution, {:begin, action})
      when not is_nil(credential) do
    case GroupherServerWeb.GraphQL.PublicAdmission.operation(resolution) do
      %{action: ^action} -> capture(resolution, action, nil)
      _ -> reject(resolution)
    end
  end

  def call(%{context: %{api_request: true}} = resolution, {:begin, _}), do: reject(resolution)
  def call(%{context: %{mcp_request: true}} = resolution, {:begin, _}), do: reject(resolution)

  def call(%{private: %{__MODULE__ => field}} = resolution, :record) do
    result = if field.denial, do: "deny", else: "allow"
    reason = field.denial || if(field.action == "identity.read", do: "identity", else: "ok")
    recorded = record(resolution, field, result, reason)

    resolution =
      GroupherServerWeb.GraphQL.ApiObservation.decision(resolution, match?({:ok, _}, recorded))

    %{resolution | private: Map.delete(resolution.private, __MODULE__)}
  end

  def call(resolution, _), do: resolution

  defp reject(resolution) do
    resolution
    |> capture(nil, nil)
    |> deny("field_not_allowed")
    |> GroupherServerWeb.ErrorResponse.put_error(GroupherServer.CMS.permission_denied_error())
  end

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

    community =
      if context[:api_request], do: GroupherServerWeb.GraphQL.ApiObservation.community(resolution)

    [key] = Absinthe.Resolution.path(resolution)

    Monitor.record_credential_access(
      Map.merge(context[:credential_access] || %{}, %{
        mode: if(context[:api_request], do: :api, else: :mcp),
        type: field.type,
        credential_id: field.credential_id,
        grant_id: field.grant && field.grant.id,
        community_id:
          if(context[:api_request],
            do: community && community.id,
            else: field.grant && field.grant.community_id
          ),
        stage: "field_authorization",
        response_key: :crypto.hash(:sha256, key) |> Base.encode16(case: :lower),
        action: field.action,
        result: result,
        reason: reason,
        request_id: context[:http_request_id]
      })
    )
  end
end
