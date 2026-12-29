defmodule GroupherServerWeb.Resolvers.Credentials do
  @moduledoc """
  Resolves unified credential management against the verified browser session.

      Browser session -> credential workflow
  """
  alias GroupherServer.CMS
  alias GroupherServerWeb.Schema.ApiFields

  def communities(_root, _args, %{context: %{browser_session_user: user}}) do
    CMS.credential_communities(user)
  end

  def communities(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def options(_root, args, %{context: %{browser_session_user: user}, schema: schema}) do
    CMS.credential_grant_options(args.community, user, open_actions(args.mode, schema))
  end

  def options(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def page(_root, args, %{context: %{browser_session_user: user}}) do
    CMS.page_credentials(user, args)
  end

  def page(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def create(_root, args, %{context: %{browser_session_user: user}} = info) do
    with_request_id(info, fn ->
      CMS.create_credential(user, args, open_actions(args.mode, info.schema))
    end)
  end

  def create(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def add_grant(_root, args, %{context: %{browser_session_user: user}} = info) do
    with_request_id(info, fn ->
      CMS.add_credential_grant(user, args, actions_by_mode(info.schema))
    end)
  end

  def add_grant(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def update_grant(_root, args, %{context: %{browser_session_user: user}} = info) do
    with_request_id(info, fn ->
      CMS.update_credential_grant(user, args, actions_by_mode(info.schema))
    end)
  end

  def update_grant(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def rotate(_root, args, %{context: %{browser_session_user: user}} = info) do
    with_request_id(info, fn -> CMS.rotate_credential(user, args) end)
  end

  def rotate(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def revoke_grant(_root, args, %{context: %{browser_session_user: user}} = info) do
    with_request_id(info, fn -> CMS.revoke_credential_grant(user, args) end)
  end

  def revoke_grant(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def revoke(_root, args, %{context: %{browser_session_user: user}} = info) do
    with_request_id(info, fn -> CMS.revoke_credential(user, args) end)
  end

  def revoke(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  defp open_actions(:api, schema), do: ApiFields.grant_options(schema)
  defp open_actions(:mcp, _schema), do: CMS.mcp_open_actions()

  defp actions_by_mode(schema) do
    %{api: open_actions(:api, schema), mcp: open_actions(:mcp, schema)}
  end

  defp with_request_id(%{context: %{http_request_id: id}}, fun) when is_binary(id) do
    Process.put(:credential_request_id, id)

    try do
      fun.()
    after
      Process.delete(:credential_request_id)
    end
  end

  defp with_request_id(_info, fun), do: fun.()
end
