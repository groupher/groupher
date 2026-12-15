defmodule GroupherServer.ReviewBot.Authorization do
  @moduledoc """
  Checks the existing Passport capabilities for community policy changes.

      typed ReviewBot scope -> configured review permission -> allow or deny
  """

  alias GroupherServer.CMS
  alias CMS.Model.Community

  @doc "Authorizes a ReviewBot policy action in a typed scope."
  @spec authorize(map(), :read | :configure, struct()) :: {:ok, :pass} | {:error, term()}
  def authorize(%{type: :community, community: %Community{} = community}, action, actor)
      when action in [:read, :configure] do
    check_permission(actor, "review.#{action}", %{community: community})
  end

  def authorize(_scope, _action, _actor), do: {:error, CMS.permission_denied_error()}

  defp check_permission(actor, action, params) do
    with %Community{} = community <- Map.get(params, :community),
         {:ok, scope} <- load_scope(actor, community),
         {:ok, true} <- GroupherServer.Passport.allowed?(actor, scope, action) do
      {:ok, :pass}
    else
      {:ok, false} -> {:error, CMS.permission_denied_error()}
      {:error, reason} -> {:error, reason}
      _ -> {:error, CMS.permission_denied_error()}
    end
  end

  # A scope that cannot be built belongs to the same denial boundary as a
  # missing capability. Other scope errors are surfaced unchanged.
  defp load_scope(actor, community) do
    case CMS.community_passport_scope(actor, community) do
      {:error, :invalid_scope} -> {:error, CMS.permission_denied_error()}
      other -> other
    end
  end
end
