defmodule GroupherServer.Passport.Scope do
  @moduledoc """
  将已验证的全局和领域事实绑定到操作者及操作目标。

      领域查询 -> Passport.Scope -> 已绑定的权限事实
  """

  alias __MODULE__.{Article, Community}

  @doc "构造当前操作者在目标社区的权限范围。"
  def community_scope(actor_id, community_id, global, membership)
      when is_integer(actor_id) and is_integer(community_id) do
    %Community{
      actor_id: actor_id,
      community_id: community_id,
      global: global,
      community: membership
    }
  end

  @doc "构造当前操作者在目标文章的权限范围。"
  def article_scope(actor_id, article_id, owner_id, global, membership)
      when is_integer(actor_id) and is_binary(article_id) and is_integer(owner_id) do
    %Article{
      actor_id: actor_id,
      article_id: article_id,
      owner_user_id: owner_id,
      global: global,
      membership: membership
    }
  end
end
