defmodule GroupherServer.CMS.Communities.PrivateMembers do
  @moduledoc """
  私有社区的成员实例。初次启用及成员变更共用社区锁和单调边界。
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, CommandPipeline, Repo}
  alias CMS.Model.Community

  @doc "在当前所有者权限下读取本人社区的授权边界。"
  def current(site, actor) do
    with {:ok, canonical} <- CMS.Gate.access_check(actor, :read, site),
         true <- canonical.user_id == actor.id do
      query =
        from(d in "private_communities",
          prefix: "cms",
          where: d.community_id == ^site.id,
          select: d.boundary
        )

      {:ok, Repo.one(query) || 0}
    else
      false -> {:error, :private_members_owner_required}
      {:error, _} = error -> error
    end
  end

  @doc "在命令事务中核对社区所有者，锁定当前社区及生命周期。"
  def authorize(%Community{id: id} = community, actor) do
    with {:ok, _} <- CMS.Articles.MutationLock.lock_community_plan([], [id]),
         {:ok, canonical} <- CMS.Gate.check_in_transaction(actor, :update, community),
         true <- canonical.user_id == actor.id do
      {:ok, canonical}
    else
      false -> {:error, :private_members_owner_required}
      {:error, _} = error -> error
    end
  end

  @doc "变更必须携带当前边界和撤销目标实例。"
  def change(community, params, operation_ref) do
    if Repo.in_transaction?() and CommandPipeline.StageContext.current() == :change do
      apply_change(community, params, Ecto.UUID.dump!(operation_ref))
    else
      {:error, :subscription_command_required}
    end
  end

  defp apply_change(site, %{action: :private, boundary: 0, user_id: 0, member_id: 0}, ref) do
    if Repo.exists?(from(b in CMS.Model.ArticleBinding, where: b.community_id == ^site.id)) do
      {:error, :private_requires_empty_community}
    else
      case Repo.insert_all(
             "private_communities",
             [%{community_id: site.id, boundary: 1, operation_ref: ref}],
             prefix: "cms",
             on_conflict: :nothing
           ) do
        {1, _} -> {:ok, %{member_id: 0, boundary: 1}}
        _ -> {:error, :private_boundary_conflict}
      end
    end
  end

  defp apply_change(site, %{boundary: boundary, user_id: user_id} = params, ref)
       when boundary > 0 and user_id > 0 and user_id != site.user_id do
    domain =
      from(d in "private_communities",
        prefix: "cms",
        where: d.community_id == ^site.id and d.boundary == ^boundary
      )

    with {1, _} <- Repo.update_all(domain, set: [boundary: boundary + 1]),
         {:ok, member_id} <- change_member(site.id, params, ref) do
      {:ok, %{member_id: member_id, boundary: boundary + 1}}
    else
      {0, _} -> {:error, :private_boundary_conflict}
      {:error, _} = error -> error
    end
  end

  defp apply_change(_, _, _), do: {:error, :invalid_private_membership}

  defp change_member(
         site_id,
         %{action: :grant, member_id: 0, user_id: user_id, boundary: boundary},
         ref
       ) do
    row = %{
      community_id: site_id,
      user_id: user_id,
      opened_boundary: boundary + 1,
      opened_operation_ref: ref
    }

    with true <- Repo.exists?(from(u in Accounts.Model.User, where: u.id == ^user_id)),
         {1, [%{id: id}]} <-
           Repo.insert_all("private_community_members", [row],
             prefix: "cms",
             on_conflict: :nothing,
             returning: [:id]
           ) do
      {:ok, id}
    else
      _ -> {:error, :private_member_conflict}
    end
  end

  defp change_member(
         site_id,
         %{action: :revoke, member_id: id, user_id: user_id, boundary: boundary},
         ref
       ) do
    query =
      from(m in "private_community_members",
        prefix: "cms",
        where: m.id == ^id and m.community_id == ^site_id and m.user_id == ^user_id,
        where: is_nil(m.closed_boundary)
      )

    case Repo.update_all(query, set: [closed_boundary: boundary + 1, closed_operation_ref: ref]) do
      {1, _} -> {:ok, id}
      _ -> {:error, :private_member_conflict}
    end
  end

  defp change_member(_, _, _), do: {:error, :invalid_private_membership}

  @doc "核对发生时有效且当前仍连续的同一成员实例。"
  def verify(site_id, user_id, boundary, member_id) do
    query =
      from(m in "private_community_members",
        prefix: "cms",
        join: d in "private_communities",
        prefix: "cms",
        on: d.community_id == m.community_id,
        where: m.community_id == ^site_id and m.user_id == ^user_id and m.id == ^member_id,
        where:
          m.opened_boundary <= ^boundary and ^boundary <= d.boundary and is_nil(m.closed_boundary)
      )

    if Repo.exists?(query) do
      {:ok, :eligible}
    else
      {:error, :private_membership_unverified}
    end
  end
end
