defmodule GroupherServer.CMS.Articles.CoAuthors.ReviewAccess do
  @moduledoc """
  审核事实修改前后复用共同作者请求 Gate，仅撤销读资格实际改变的收件人引用。

      审核事实变更 -> 现有请求 Gate -> 收件人修订
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Messaging, Passport, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.CoAuthors.Query

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleCoAuthorRequest,
    ArticleReviewBlock,
    Community,
    DocsTrashedArticle
  }

  alias Passport.GateAction

  @doc "站点准入和文章 Lifecycle 锁之后，锁定受影响账号再写审核限制。"
  def change_restriction(%{article_id: article_id, thread: thread}, community_id, change)
      when thread in [:post, :blog, :changelog, :doc] do
    subject_ids =
      Repo.all(
        from(request in subject_requests(),
          where: request.article_id == ^article_id,
          distinct: true,
          select: request.subject_user_id
        )
      )

    case subject_ids do
      [] ->
        change.()

      ids ->
        lock_communities(article_id, community_id)
        users = lock_users(ids)
        compare(users, [article_id], change)
    end
  end

  def change_restriction(_, _, change), do: change.()

  @doc "仅审核读取权限位改变时，复核此账号在相关受限文章中的请求。"
  def change_permission(user_id, scope, before, after_permissions, change) do
    action =
      if scope == :global, do: GateAction.review_platform_read(), else: GateAction.review_read()

    if Map.get(before, action, false) == Map.get(after_permissions, action, false) do
      change.()
    else
      users = lock_users([user_id])
      ids = restricted_articles(user_id, scope)
      compare(users, ids, change)
    end
  end

  defp restricted_articles(user_id, scope) do
    blocks =
      from(request in subject_requests(),
        join: block in ArticleReviewBlock,
        on: block.article_id == request.article_id,
        where: request.subject_user_id == ^user_id and is_nil(block.resolved_at),
        distinct: true,
        select: request.article_id
      )

    query =
      case scope do
        :global -> blocks
        community_id -> where(blocks, [_, block], block.community_id == ^community_id)
      end

    Repo.all(query)
  end

  defp subject_requests do
    now = DateTime.utc_now()

    from(request in ArticleCoAuthorRequest,
      where:
        request.status != :pending or
          (request.type == :invite and request.expires_at > ^now)
    )
  end

  defp lock_communities(article_id, community_id) do
    bindings =
      from(b in ArticleBinding, where: b.article_id == ^article_id, select: b.community_id)

    bindings =
      if community_id, do: where(bindings, [b], b.community_id == ^community_id), else: bindings

    Repo.all(
      from(community in Community,
        where: community.id in subquery(bindings),
        order_by: community.id,
        lock: "FOR NO KEY UPDATE",
        select: community.id
      )
    )
  end

  defp lock_users(ids) do
    Repo.all(
      from(user in User, where: user.id in ^ids, order_by: user.id, lock: "FOR NO KEY UPDATE")
    )
  end

  defp compare(_, [], change), do: change.()

  defp compare(users, ids, change) do
    trashed_docs = from(doc in DocsTrashedArticle, select: doc.article_id)
    bound_articles = from(binding in ArticleBinding, select: binding.article_id)

    articles =
      Repo.all(
        from(article in Article,
          join: author in assoc(article, :author),
          where: article.id in ^ids and article.thread in [:post, :blog, :changelog, :doc],
          where:
            article.id in subquery(bound_articles) and article.id not in subquery(trashed_docs),
          preload: [author: author]
        )
      )

    before = visibility(users, articles)

    with {:ok, value} <- change.(),
         changed <- visibility(users, articles) |> changed_accounts(before),
         {:ok, _} <- invalidate(changed) do
      {:ok, value}
    end
  end

  defp visibility(users, articles) do
    Map.new(users, fn user ->
      visible =
        for article <- articles,
            match?({:ok, _}, Query.permissions(article, user)),
            do: article.id

      {user.id, visible}
    end)
  end

  defp changed_accounts(after_visibility, before) do
    for {id, visible} <- after_visibility, before[id] != visible, do: id
  end

  defp invalidate([]), do: {:ok, :unchanged}

  defp invalidate(ids) do
    Messaging.invalidate_inbox_access_in_transaction(Enum.sort(ids), DateTime.utc_now())
  end
end
