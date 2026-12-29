defmodule GroupherServer.Accounts.Fans.MailboxAccess do
  @moduledoc """
  在收件人锁内以当前关注关系、原创建时间和双方身份核验消息候选。

      关注关系实例 -> 当前收件人及原跟随者 -> 可读实例集合
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Repo}
  alias Accounts.Model.{User, UserFollower}

  @doc """
  校验一批原关系实例。当前已删除的旧关系不能借同人新关系恢复。

  ## Examples

      MailboxAccess.visible(recipient_id, [
        %{notice_id: notice_id, relation_ref: relation_id, actor_id: actor_id, occurred_at: created}
      ])
  """
  def visible(recipient, candidates) when is_integer(recipient) and is_list(candidates) do
    refs = Enum.map(candidates, & &1.relation_ref)

    query =
      from(relation in UserFollower,
        join: actor in User,
        on: actor.id == relation.follower_id,
        where: relation.user_id == ^recipient and relation.id in ^refs,
        select: {relation.id, {actor.id, relation.inserted_at}}
      )

    current = Map.new(Repo.all(query))

    visible =
      for item <- candidates,
          {actor, created} <- [current[item.relation_ref]],
          actor == item.actor_id,
          DateTime.compare(created, item.occurred_at) == :eq,
          into: MapSet.new() do
        item.notice_id
      end

    {:ok, visible}
  end
end
