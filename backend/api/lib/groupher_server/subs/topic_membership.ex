defmodule GroupherServer.Subs.TopicMembership do
  @moduledoc """
  话题候选与原 Match 使用同一个私有成员实例。公共来源没有成员凭据。

      原选版边界 -> 话题候选 -> Match 成员实例 -> 当前授权复核
  """

  alias GroupherServer.CMS
  alias GroupherServer.Subs.Model.Match

  @doc "原边界之后加入或重建实例都不能承接旧发生。"
  def status(%Match{} = row, fact) do
    if Map.get(row, :private_boundary) == Map.get(fact, :private_boundary) do
      verify(row, fact)
    else
      :revoked
    end
  end

  def status(row, fact), do: verify(row, fact)

  defp verify(row, fact) do
    case {Map.get(row, :member_id), Map.get(fact, :private_boundary)} do
      {nil, nil} ->
        :eligible

      {id, boundary} when is_integer(id) and id > 0 and is_integer(boundary) and boundary > 0 ->
        if CMS.verify_private_membership(fact.community_id, row.recipient_id, boundary, id) ==
             {:ok, :eligible} do
          :eligible
        else
          :revoked
        end

      _ ->
        :revoked
    end
  end

  @doc "只将经核验的实例与原发生边界交给 Match 持久化。"
  def attach(attrs, row, fact) do
    case Map.get(fact, :private_boundary) do
      nil -> attrs
      boundary -> Map.merge(attrs, %{member_id: row.member_id, private_boundary: boundary})
    end
  end
end
