defmodule GroupherServer.CMS.Articles.MentionAudience do
  @moduledoc """
  文章提及原发生时确定私有社区收件人实例。发布事务持有社区锁，
  消费与读侧以同一实例复核，撤销后重新加入只对新发生生效。

      发布与编辑 -> 原成员实例 -> 提及收件人 -> 当前授权复核
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Communities.PrivateMembers
  alias CMS.Model.BindingInstance

  @doc "原范围的已授权成员。未授权者不登记编辑事件。"
  def capture(site_id, rows) do
    ids = Enum.map(rows, & &1.target_user_id)

    with {:ok, boundary} <- PrivateMembers.boundary_in_transaction(site_id) do
      capture_rows(site_id, boundary, rows, ids)
    end
  end

  defp capture_rows(site_id, boundary, rows, ids) do
    case publication(site_id, boundary, ids) do
      {:ok, %{}} when rows == [] ->
        {:ok, :public}

      {:ok, proofs} ->
        if Enum.all?(proofs, fn {_, proof} -> is_nil(proof.private_boundary) end) do
          {:ok, :public}
        else
          permitted = Enum.filter(rows, &is_integer(proofs[&1.target_user_id].private_member_id))
          {:ok, {permitted, proofs}}
        end

      {:error, _} = error ->
        error
    end
  end

  @doc "原发生事务冻结成员实例，拒绝的收件人只保留边界。"
  def publication(site_id, boundary, recipients) do
    with {:ok, current} <- PrivateMembers.boundary_in_transaction(site_id),
         true <- is_nil(boundary) == is_nil(current) and (is_nil(boundary) or boundary <= current) do
      members =
        if boundary do
          from(m in subquery(PrivateMembers.candidates(site_id, boundary)),
            where: m.recipient_id in ^recipients,
            select: {m.recipient_id, m.member_id}
          )
          |> Repo.all()
          |> Map.new()
        else
          %{}
        end

      {:ok,
       Map.new(recipients, fn id ->
         {id, %{private_boundary: boundary, private_member_id: members[id]}}
       end)}
    else
      false -> {:error, :private_membership_unverified}
      {:error, _} = error -> error
    end
  end

  @doc "持久提及凭据只接受同一原成员实例。"
  def verify(%{private_boundary: nil}, %{private_boundary: nil, private_member_id: nil}) do
    {:ok, :eligible}
  end

  def verify(%{private_boundary: boundary, community_id: site_id}, %{
        private_boundary: boundary,
        private_member_id: member,
        recipient_id: recipient
      })
      when is_integer(boundary) and is_integer(member) and member > 0 do
    PrivateMembers.verify(site_id, recipient, boundary, member)
  end

  def verify(_, _), do: {:error, :private_membership_unverified}

  defp verify_edit(site_id, proof) do
    with {:ok, current} <- PrivateMembers.boundary(site_id) do
      case {current, Map.get(proof, :private_boundary), Map.get(proof, :private_member_id)} do
        {0, nil, nil} ->
          {:ok, :eligible}

        {current, original, member}
        when is_integer(original) and original > 0 and original <= current and
               is_integer(member) and member > 0 ->
          PrivateMembers.verify(site_id, proof.recipient_id, original, member)

        _ ->
          {:error, :private_membership_unverified}
      end
    end
  end

  @doc "原私有边界和收件人实例必须仍能证明同一授权区间。"
  def current?(data) do
    with %BindingInstance{community_id: site} <- Repo.get(BindingInstance, data.scope_ref) do
      verify_edit(site, data) == {:ok, :eligible}
    else
      _ -> false
    end
  end
end
