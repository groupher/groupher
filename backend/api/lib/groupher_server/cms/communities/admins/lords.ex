defmodule GroupherServer.CMS.Communities.Admins.Lords do
  @moduledoc """
  提供社区 Lord 成员事实，并在调用方事务内保护凭据管理所依赖的成员行。

      Accounts 凭据事务 -> CMS 成员共享锁 -> Grant 变更和审计 -> 提交
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Community, CommunityAdmin}

  @doc "列出用户当前担任 Lord 的社区，按社区 ID 排序。"
  def communities(user_id) do
    Repo.all(
      from(c in Community,
        join: m in CommunityAdmin,
        on: m.community_id == c.id and m.user_id == ^user_id and m.is_lord,
        order_by: [asc: c.id]
      )
    )
  end

  @doc "返回用户当前担任 Lord 的社区 ID。"
  def community_ids(user_id) do
    user_memberships(user_id)
    |> select([m], m.community_id)
    |> Repo.all()
  end

  @doc "读取用户是否为目标社区当前的 Lord。"
  def member?(user_id, community_id) do
    user_memberships(user_id)
    |> where([m], m.community_id == ^community_id)
    |> Repo.exists?()
  end

  @doc "按社区 ID 顺序锁定所需成员行。空列表要求至少一处有效的 Lord 成员关系。"
  def lock_memberships(user_id, community_ids) do
    if Repo.in_transaction?() do
      ids = community_ids |> Enum.uniq() |> Enum.sort()

      with {:ok, :pass} <- lock_communities(ids) do
        lock_current_memberships(user_id, ids)
      end
    else
      {:error, :permission_denied}
    end
  end

  defp lock_communities([]), do: {:ok, :pass}

  defp lock_communities(ids) do
    locked =
      Repo.all(
        from(c in Community,
          where: c.id in ^ids,
          order_by: c.id,
          select: c.id,
          lock: "FOR KEY SHARE"
        )
      )

    if locked == ids, do: {:ok, :pass}, else: {:error, :permission_denied}
  end

  defp lock_current_memberships(user_id, community_ids) do
    query =
      user_memberships(user_id)
      |> order_by([m], m.community_id)
      |> select([m], m.community_id)
      |> lock("FOR SHARE")

    query =
      case community_ids do
        [] -> limit(query, 1)
        ids -> where(query, [m], m.community_id in ^ids)
      end

    required = max(1, length(community_ids))

    case Repo.all(query) do
      rows when length(rows) == required -> {:ok, rows}
      _ -> {:error, :permission_denied}
    end
  end

  defp user_memberships(user_id) do
    from(m in CommunityAdmin, where: m.user_id == ^user_id and m.is_lord)
  end
end
