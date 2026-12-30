defmodule GroupherServer.CMS.Docs.Impact do
  @moduledoc """
  从已选集合的候选和有效位置计算共享正文的受众。确认只绑定事实，不授予权限。

      Queue + 公开树 + 绑定实例 -> 受众摘要 -> Affected 锁后复核

  预览校验队列权限，正文提示逐篇检查集合归属与草稿权限。
  发布时先锁定所有受影响文章及其绑定社区，再用同一套计算复核。
  对操作者不可见的位置参与摘要，但不返回名称。
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.DocTree.Publish.{Queue, TargetTree, TreeCodec}
  alias CMS.Gate.{Context.Scope, Scope.DocsContent}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    ArticleReviewBlock,
    ArticleWorkingCopy,
    BindingInstance,
    Community,
    DocsCollection,
    DocsPublishQueue,
    DocsQueueArticle,
    DocsQueueTreeChange,
    DocsTreeNode
  }

  @empty %{
    token: nil,
    public: false,
    will_be_public: false,
    article_ids: [],
    public_article_ids: [],
    locations: []
  }
  @fields ~w(node_id type parent_node_id index title href doc_id marker badge hidden unlisted)a

  @doc "读取当前集合的发布候选，不初始化队列。"
  def preview(%Community{} = community, %User{} = actor) do
    with {:ok, canonical} <- CMS.Gate.access_check(actor, :docs_queue_preview, community),
         {:ok, site} <- CMS.Docs.Collections.target(canonical, community.docs_collection_id),
         {:ok, queue} <- Queue.read(site),
         {:ok, summary} <- impact(site, queue, actor),
         {:ok, :pass} <- authorize_preview(site, actor, summary.article_ids) do
      {:ok, summary}
    end
  end

  def preview(_, _), do: {:error, :invalid_docs_collection}

  @doc "发布事务在 Affected.lock 后重新计算，任何候选或受众变化都要求重新确认。"
  def verify(
        %Community{id: site_id, docs_collection_id: collection_id} = community,
        %DocsPublishQueue{community_id: site_id, collection_id: collection_id} = queue,
        %User{} = actor,
        token
      )
      when is_binary(collection_id) do
    case impact(community, queue, actor) do
      {:ok, %{token: ^token}} -> {:ok, :pass}
      {:ok, _} -> {:error, :docs_impact_confirmation_required}
      {:error, _} = error -> error
    end
  end

  def verify(_, _, _, _), do: {:error, :docs_impact_confirmation_required}

  @doc "展示已授权文章的现有镜像，编辑器提示不签发发布确认。"
  def for_articles(%Community{} = community, article_ids, %User{} = actor)
      when is_list(article_ids) do
    with {:ok, site} <- CMS.Docs.Collections.target(community, community.docs_collection_id),
         {:ok, ids} <- authorized_articles(site, actor, article_ids) do
      summarize(site, actor, positions(ids), [], nil)
    end
  end

  def for_articles(_, _, _), do: {:error, :invalid_doc_identity}

  defp authorize_preview(_, _, []), do: {:ok, :pass}

  defp authorize_preview(site, actor, ids) do
    with {:ok, context} <- CMS.Gate.Access.Load.community(actor, site) do
      visible =
        Repo.all(
          from(a in DocsContent.query(actor, context, :preview),
            where: a.id in ^ids,
            select: a.id
          )
        )

      if Enum.sort(visible) == ids do
        {:ok, :pass}
      else
        {:error, CMS.Gate.ErrorCat.permission_denied()}
      end
    end
  end

  defp authorized_articles(site, actor, ids) do
    with {:ok, ids} <- Ecto.Type.cast({:array, Ecto.UUID}, ids),
         true <- Enum.all?(ids, &is_binary/1) do
      ids = Enum.sort(Enum.uniq(ids))

      articles =
        Repo.all(
          from(a in Article,
            join: b in ArticleBinding,
            on: b.article_id == a.id and b.community_id == ^site.id,
            where: a.thread == :doc and a.id in ^ids,
            where:
              a.id in subquery(
                from(n in DocsTreeNode,
                  where:
                    n.community_id == ^site.id and n.collection_id == ^site.docs_collection_id and
                      n.type == :page,
                  select: n.doc_id
                )
              ),
            order_by: a.id
          )
        )

      allowed =
        for article <- articles,
            match?(
              {:ok, _},
              CMS.Gate.Access.Check.with_authorized_article_binding(
                actor,
                :read_draft,
                {site, article},
                fn _ -> {:ok, :pass} end,
                :snapshot
              )
            ),
            do: article.id

      {:ok, allowed}
    else
      _ -> {:error, :invalid_doc_identity}
    end
  end

  defp impact(_, %{id: nil}, _), do: {:ok, @empty}

  defp impact(site, queue, actor) do
    members = candidates(queue.id)

    changes =
      Repo.all(
        from(c in DocsQueueTreeChange,
          where: c.queue_id == ^queue.id and c.collection_id == ^site.docs_collection_id,
          order_by: c.node_id
        )
      )

    with {:ok, added} <- added_pages(site, changes) do
      ids = Enum.uniq(Enum.map(members, &elem(&1, 0)) ++ Map.keys(added))
      current = positions(ids)
      pending = pending_positions(site, added)

      tree = Enum.map(changes, &{&1.node_id, &1.change_type, &1.target})

      candidate =
        {queue.id, queue.queue_revision, queue.public_release_id, queue.approval_policy_revision,
         queue.latest_approval_id, members, tree}

      summarize(site, actor, current, pending, candidate)
    end
  end

  defp candidates(queue_id) do
    Repo.all(
      from(m in DocsQueueArticle,
        join: w in ArticleWorkingCopy,
        on: w.id == m.working_copy_id and w.article_id == m.article_id,
        join: a in Article,
        on: a.id == m.article_id,
        left_join: p in ArticlePublic,
        on: p.article_id == a.id,
        where: m.queue_id == ^queue_id,
        order_by: m.article_id,
        select:
          {m.article_id, w.id, w.revision, m.source_snapshot_id, m.base_publication_revision,
           a.doc_publication_revision, p.snapshot_id}
      )
    )
  end

  defp added_pages(_, []), do: {:ok, %{}}

  defp added_pages(site, changes) do
    current =
      Repo.all(
        from(n in DocsTreeNode,
          where:
            n.community_id == ^site.id and n.collection_id == ^site.docs_collection_id and
              n.stage == :public
        )
      )
      |> Enum.map(&Map.take(&1, @fields))

    with {:ok, decoded} <- TreeCodec.decode_changes(changes),
         {:ok, target} <- TargetTree.build(current, decoded) do
      previous = MapSet.new(current, & &1.doc_id)

      added =
        for %{type: :page, doc_id: id} = page <- target,
            not MapSet.member?(previous, id),
            into: %{},
            do: {id, Map.take(page, [:node_id, :hidden])}

      {:ok, added}
    end
  end

  defp positions([]), do: []

  defp positions(ids) do
    Repo.all(
      from(n in DocsTreeNode,
        join: c in DocsCollection,
        on: c.id == n.collection_id and c.community_id == n.community_id,
        join: b in ArticleBinding,
        on: b.article_id == n.doc_id and b.community_id == n.community_id,
        join: i in BindingInstance,
        on:
          i.physical_binding_id == b.id and i.article_id == b.article_id and
            i.community_id == b.community_id and is_nil(i.closed_at),
        join: p in ArticlePublic,
        on: p.article_id == n.doc_id,
        join: site in Community,
        on: site.id == n.community_id,
        where:
          n.doc_id in ^ids and n.stage == :public and n.type == :page and
            b.thread == :doc and is_nil(c.archived_at),
        order_by: [n.doc_id, c.id],
        select: %{
          article_id: n.doc_id,
          node_id: n.node_id,
          hidden: n.hidden,
          collection_id: c.id,
          community_id: site.id,
          binding_id: b.id,
          instance_id: i.id,
          snapshot_id: p.snapshot_id,
          name: {site.title, c.title}
        }
      )
    )
  end

  defp pending_positions(_, added) when map_size(added) == 0, do: []

  defp pending_positions(site, added) do
    ids = Map.keys(added)

    Repo.all(
      from(b in ArticleBinding,
        as: :target_binding,
        join: i in BindingInstance,
        on:
          i.physical_binding_id == b.id and i.article_id == b.article_id and
            i.community_id == b.community_id and is_nil(i.closed_at),
        join: c in DocsCollection,
        on: c.community_id == b.community_id and c.id == ^site.docs_collection_id,
        join: community in Community,
        on: community.id == b.community_id,
        where: b.article_id in ^ids and b.community_id == ^site.id and b.thread == :doc,
        order_by: b.article_id,
        select: %{
          article_id: b.article_id,
          collection_id: c.id,
          community_id: b.community_id,
          binding_id: b.id,
          instance_id: i.id,
          restricted:
            exists(
              from(block in ArticleReviewBlock,
                where:
                  block.article_id == parent_as(:target_binding).article_id and
                    is_nil(block.resolved_at) and
                    (is_nil(block.community_id) or
                       block.community_id == parent_as(:target_binding).community_id),
                select: 1
              )
            ),
          name: {community.title, c.title}
        }
      )
    )
    |> Enum.map(&Map.merge(&1, Map.fetch!(added, &1.article_id)))
  end

  defp summarize(site, actor, current, pending, candidate) do
    shared =
      (current ++ pending)
      |> Enum.reject(&(&1.collection_id == site.docs_collection_id))
      |> MapSet.new(& &1.article_id)

    if MapSet.size(shared) == 0 do
      {:ok, @empty}
    else
      ids = Enum.sort(shared)
      current = Enum.filter(current, &MapSet.member?(shared, &1.article_id))
      pending = Enum.filter(pending, &MapSet.member?(shared, &1.article_id))

      with {:ok, anonymous} <- visible_bindings(ids, nil),
           {:ok, readable} <- visible_bindings(ids, actor),
           {:ok, public_sites} <- visible_sites(pending, nil),
           {:ok, readable_sites} <- visible_sites(pending, actor) do
        existing = Enum.map(current, &audience(&1, anonymous, readable, :binding_id))

        added =
          Enum.map(pending, fn position ->
            entry = audience(position, public_sites, readable_sites, :community_id)
            %{entry | public: entry.public and not position.restricted}
          end)

        audience = existing ++ added

        public_ids =
          existing
          |> Enum.filter(&(&1.public and &1.collection_id != site.docs_collection_id))
          |> Enum.map(& &1.article_id)
          |> Enum.uniq()
          |> Enum.sort()

        locations =
          audience
          |> Enum.filter(& &1.readable)
          |> Enum.map(fn %{name: {community, collection}} -> "#{community} / #{collection}" end)
          |> Enum.uniq()
          |> Enum.sort()

        {:ok,
         %{
           token: confirmation(site, actor, candidate, audience),
           public: public_ids != [],
           public_article_ids: public_ids,
           will_be_public: Enum.any?(added, & &1.public),
           article_ids: ids,
           locations: locations
         }}
      end
    end
  end

  defp visible_bindings(ids, viewer) do
    case CMS.Gate.scope(Article, viewer, :read, Scope.Doc.public()) do
      %Ecto.Query{} = query ->
        visible =
          query
          |> where([a], a.id in ^ids)
          |> select([gate_article_binding: b], b.id)
          |> Repo.all()

        {:ok, MapSet.new(visible)}

      {:error, _} = error ->
        error
    end
  end

  defp visible_sites([], _), do: {:ok, MapSet.new()}

  defp visible_sites(positions, viewer) do
    ids = Enum.map(positions, & &1.community_id)

    case CMS.Gate.scope(Community, viewer, :read, Scope.Community.public()) do
      %Ecto.Query{} = query ->
        visible = Repo.all(from(c in query, where: c.id in ^ids, select: c.id))
        {:ok, MapSet.new(visible)}

      {:error, _} = error ->
        error
    end
  end

  defp audience(position, anonymous, readable, key) do
    id = Map.fetch!(position, key)

    Map.merge(position, %{
      # 隐藏只控制导航。公开 Page 的正文仍可经社区内编号读取。
      public: MapSet.member?(anonymous, id),
      readable: MapSet.member?(readable, id)
    })
  end

  defp confirmation(_, _, nil, _), do: nil

  defp confirmation(site, actor, candidate, audience) do
    facts = {:docs_impact_v1, actor.id, site.id, site.docs_collection_id, candidate, audience}

    :crypto.hash(:sha256, :erlang.term_to_binary(facts, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
