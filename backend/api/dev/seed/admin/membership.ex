defmodule GroupherServer.Seed.Admin.Membership do
  @moduledoc """
  Resolves the current member and revision for a Seed GraphQL operation.

      run aliases -> CMS membership -> GraphQL variables
  """
  alias GroupherServer.CMS

  @doc "Resolve the member, revision and permissions for a run-scoped operation."
  def prepare(action, input, subject, community) do
    with {:ok, permissions} <- permissions(action, input),
         {:ok, member} when is_map(member) <-
           CMS.current_community_admin_membership(community.ref, subject),
         {:ok, revision} <- revision(input["revision"], member.revision) do
      {:ok, %{member_id: member.member_id, revision: revision, permissions: permissions}}
    else
      {:ok, nil} -> {:error, :local_test_member_not_found}
      {:error, _} = error -> error
    end
  end

  defp permissions(:remove, _), do: {:ok, nil}

  defp permissions(:set_permissions, %{"permissions" => permissions}) when is_map(permissions),
    do: GroupherServer.Passport.validate_permissions(:community, permissions)

  defp permissions(_, _), do: {:error, :invalid_permissions}

  defp revision(nil, current), do: {:ok, current}
  defp revision(value, _) when is_integer(value) and value > 0, do: {:ok, value}
  defp revision(_, _), do: {:error, :invalid_revision}
end
