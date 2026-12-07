defmodule GroupherServer.CMS.Tickets.SourceVisibility do
  @moduledoc """
  在来源或社区的公开资格改变后，更新关联 Ticket 的发布状态、人数投影和缓存。
  调用方在写入可见性事实的同一事务内执行此步骤。

      Article / Comment / Community
        -> 查询受影响的 Ticket 来源
        -> 检查发布资格、更新 Ticket 和缓存
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, Comment, Community}
  alias CMS.Tickets.{Model.Source, Persist}

  @doc "来源文章及其下已关联的评论在该社区改变公开资格后，刷新受影响的 Ticket。"
  def update_in_transaction(article_id, %Community{} = community, actor, cause, operation_ref)
      when is_binary(article_id) do
    refresh(Source.for_parent(article_id), community, actor, cause, operation_ref)
  end

  @doc "按 Ticket 自己的社区重新判断文章和评论的公开资格。"
  def update_all_in_transaction(article_id, actor, cause, operation_ref) do
    refresh_communities(Source.for_parent(article_id), actor, cause, operation_ref)
  end

  @doc "只有直接关联此评论的 Ticket 需要更新评论的可见性。"
  def update_comment_in_transaction(%Comment{id: comment_id}, operation_ref) do
    from(s in Source, where: s.comment_id == ^comment_id)
    |> refresh_communities(nil, :comment_visibility, operation_ref)
  end

  @doc "社区公开资格改变时刷新该社区有来源的 Ticket。"
  def update_community_in_transaction(%Community{} = community, actor, operation_ref) do
    refresh(Source, community, actor, :community_visibility, operation_ref)
  end

  @doc "新公开版本会改变 Ticket 的发布预览及来源缓存。"
  def revalidate_cache_in_transaction(article_id, operation_ref) do
    update_all_in_transaction(article_id, nil, :source_publication, operation_ref)
  end

  defp refresh_communities(links, actor, cause, ref) do
    communities =
      from(s in links,
        join: b in ArticleBinding,
        on: b.article_id == s.ticket_id,
        join: c in Community,
        on: c.id == b.community_id,
        distinct: true,
        select: c,
        order_by: c.id
      )
      |> Repo.all()

    Enum.reduce_while(communities, {:ok, :pass}, fn community, _ ->
      case refresh(links, community, actor, cause, ref) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        error -> {:halt, error}
      end
    end)
  end

  defp refresh(links, community, actor, cause, ref) do
    if Repo.in_transaction?() do
      from(s in links,
        join: b in ArticleBinding,
        on: b.article_id == s.ticket_id and b.community_id == ^community.id,
        distinct: s.ticket_id,
        order_by: [s.ticket_id, s.id]
      )
      |> Repo.all()
      |> Enum.reduce_while({:ok, :pass}, fn link, _ ->
        case Persist.refresh_source_visibility(
               community,
               link,
               actor,
               CMS.Tickets.Const.cause_value(cause),
               ref
             ) do
          {:ok, _} -> {:cont, {:ok, :pass}}
          error -> {:halt, error}
        end
      end)
    else
      {:error, CMS.ErrorCat.review_transition_requires_transaction()}
    end
  end

  @doc "在同一事务刷新公开树发布所影响的文档及其评论关联的 Ticket。"
  def update_docs_in_transaction(_community, [], _actor, _operation_ref), do: {:ok, :pass}

  def update_docs_in_transaction(community, ids, actor, operation_ref) do
    from(s in Source,
      left_join: c in Comment,
      on: c.id == s.comment_id,
      where: s.post_id in ^ids or c.article_id in ^ids
    )
    |> refresh(community, actor, :doc_tree_visibility, operation_ref)
  end
end
