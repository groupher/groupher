defmodule GroupherServerWeb.Resolvers.Widgets do
  @moduledoc """
  Maps verified Dash sessions to CMS installation management.

      Dash GraphQL session -> Widget resolver -> CMS installation management
  """
  alias GroupherServer.CMS

  def settings(_root, args, %{context: %{browser_session_user: user}}) do
    CMS.widget_installation(args.community, user)
  end

  def settings(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def save(_root, args, %{context: %{browser_session_user: user}}) do
    CMS.save_widget_installation(args.community, user, args)
  end

  def save(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def rotate(_root, args, %{context: %{browser_session_user: user}}) do
    CMS.rotate_widget_installation(args.community, user, args.public_id)
  end

  def rotate(_root, _args, _info), do: {:error, CMS.permission_denied_error()}
end
