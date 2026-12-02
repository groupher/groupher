defmodule GroupherServerWeb.Middleware.AuthorizeApiField do
  @moduledoc """
  Restricts token requests to root fields explicitly exposed by the schema.

      Schema field metadata -> grant check -> resolver
  """
  @behaviour Absinthe.Middleware

  require Logger
  alias GroupherServer.Auth
  alias Auth.Actor

  def call(%{context: %{api_request: true, actor: %Actor{api_token: token}}} = resolution, :audit) do
    Logger.info(
      "community_api_field field=#{resolution.definition.schema_node.identifier} token=#{token.id} user=#{token.user_id} community=#{token.community_id} result=#{if resolution.errors == [], do: :ok, else: :error}"
    )

    resolution
  end

  def call(resolution, :audit), do: resolution

  def call(
        %{context: %{api_request: true, actor: %Actor{api_token: token}}} = resolution,
        action
      )
      when is_binary(action) do
    if token && Map.get(token.permissions, action) == true do
      resolution
    else
      denied(resolution)
    end
  end

  def call(%{context: %{api_request: true}} = resolution, _), do: denied(resolution)
  def call(resolution, _), do: resolution

  defp denied(resolution) do
    GroupherServerWeb.ErrorResponse.put_error(
      resolution,
      GroupherServer.CMS.permission_denied_error()
    )
  end
end
