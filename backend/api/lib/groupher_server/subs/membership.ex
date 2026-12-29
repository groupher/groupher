defmodule GroupherServer.Subs.Membership do
  @moduledoc """
  依据原发生判定私有成员是否仍连续有效。

      原发生边界 -> Match 成员凭据 -> 连续实例核验
  """

  alias GroupherServer.CMS

  @doc "公开范围仅允许无私有凭据的 Match，私有范围必须保留原实例。"
  def verify(%{member_id: nil, private_boundary: nil}, fact) do
    if is_nil(Map.get(fact, :private_boundary)) do
      {:ok, :eligible}
    else
      {:error, :private_membership_unverified}
    end
  end

  def verify(
        %{member_id: id, private_boundary: boundary, recipient_id: recipient},
        %{community_id: site_id, private_boundary: boundary}
      )
      when is_integer(id) and id > 0 and is_integer(boundary) and boundary > 0 do
    CMS.verify_private_membership(site_id, recipient, boundary, id)
  end

  def verify(_, _), do: {:error, :private_membership_unverified}
end
