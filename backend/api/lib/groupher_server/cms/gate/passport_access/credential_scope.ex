defmodule GroupherServer.CMS.Gate.PassportAccess.CredentialScope do
  @moduledoc "凭据 -> Grant -> 社区范围。按已批准动作计算凭据与实时权限交集。"
  alias GroupherServer.{Auth, CMS, Passport}
  alias Auth.Actor
  alias CMS.Gate.PassportAccess.Store

  @doc "列出凭据 Grant 与当前用户权限交集非空的社区。"
  def authorized_communities(%Actor{grants: []}, _), do: {:ok, []}

  def authorized_communities(%Actor{user: user, grants: grants} = actor, actions) do
    eligible =
      Enum.filter(grants, fn grant ->
        grant.community && Enum.any?(actions, &(grant.permissions[&1] == true))
      end)

    if eligible == [] do
      {:ok, []}
    else
      with {:ok, scopes} <- Store.community_scopes(user, Enum.map(eligible, & &1.community_id)) do
        communities =
          for grant <- eligible,
              scope = scopes[grant.community_id],
              scope != nil,
              capabilities = allowed_actions(%{actor | grants: [grant]}, scope, actions),
              capabilities != [] do
            %{
              slug: grant.community.slug,
              title: grant.community.title,
              capabilities: capabilities
            }
          end

        {:ok, Enum.sort_by(communities, & &1.slug)}
      end
    end
  end

  defp allowed_actions(actor, scope, actions) do
    Enum.filter(actions, &(Passport.allowed?(actor, scope, &1) == {:ok, true}))
  end
end
