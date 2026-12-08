defmodule GroupherServerWeb.Resolvers.Widgets do
  @moduledoc """
  Maps verified Dash sessions to CMS installation management.

      Dash GraphQL session -> Widget resolver -> CMS installation management
  """
  alias GroupherServer.CMS

  def settings(_root, args, %{context: %{browser_session_user: user}}) do
    with_appearance(CMS.widget_installation(args.community, user), args.community)
  end

  def settings(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def save(_root, args, %{context: %{browser_session_user: user}}) do
    with_appearance(CMS.save_widget_installation(args.community, user, args), args.community)
  end

  def save(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def rotate(_root, args, %{context: %{browser_session_user: user}}) do
    with_appearance(
      CMS.rotate_widget_installation(args.community, user, args.public_id),
      args.community
    )
  end

  def rotate(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  defp with_appearance({:ok, %{} = installation}, community) do
    {:ok, Map.put(installation, :appearance, CMS.widget_appearance(installation, community))}
  end

  defp with_appearance(result, _community), do: result
end
