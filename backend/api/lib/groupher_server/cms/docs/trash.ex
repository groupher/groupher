defmodule GroupherServer.CMS.Docs.Trash do
  @moduledoc """
  一处页面进入回收站后，其他集合的工作目录仍能使用同一篇文章。

      集合回收记录 -> 排除仍有工作页面的文章 -> Article 权限与协作检查
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, BindingInstance, DocsTrashedArticle, DocsTreeNode}

  @doc "恢复和清理必须在 Article 锁内核对全部原实例，关闭后的回收记录仅用于历史读取。"
  def verify_instances(community, members) do
    ids = Enum.map(members, & &1.article_id)

    bindings =
      Repo.all(
        from(b in ArticleBinding,
          where: b.community_id == ^community.id and b.article_id in ^ids and b.thread == :doc,
          order_by: b.id
        )
      )

    with {:ok, instances} <-
           CMS.Articles.BindingInstances.resolve_active_scopes_in_transaction(bindings) do
      current = Map.new(instances, &{&1.article_id, &1.id})

      if Enum.all?(members, &(current[&1.article_id] == &1.binding_instance_id)) do
        {:ok, :verified}
      else
        {:error, :binding_scope_mismatch}
      end
    end
  end

  defp active do
    from(t in DocsTrashedArticle,
      join: i in BindingInstance,
      on: i.id == t.binding_instance_id and is_nil(i.closed_at)
    )
  end

  @doc "指定集合时只检查该集合的回收记录，通用 Article 入口检查所有工作位置。"
  def memberships(%{id: community_id, docs_collection_id: id}) when is_binary(id) do
    from(t in active(),
      where: t.community_id == ^community_id and t.collection_id == ^id
    )
  end

  def memberships(_), do: unplaced()

  @doc "返回已经没有工作页面的回收记录，供不区分集合的 Article 查询使用。"
  def unplaced do
    from(t in active(),
      as: :trashed_doc,
      where:
        not exists(
          from(n in DocsTreeNode,
            where:
              n.doc_id == parent_as(:trashed_doc).article_id and n.stage == :draft and
                n.type == :page,
            select: 1
          )
        )
    )
  end
end
