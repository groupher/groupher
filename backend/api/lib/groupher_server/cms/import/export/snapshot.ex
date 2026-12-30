defmodule GroupherServer.CMS.Import.Export.Snapshot do
  @moduledoc """
  在一致读事务中冻结已选集合的树、当前正文和授权原图引用。

      范围授权 -> 一致读事务 -> 目录、正文及原图引用
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.DocTree.{DefaultCopy, Publish.SiteLock, Publish.TargetTree}
  alias CMS.Import.Export.Images

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublicBody,
    Community,
    DocsCollection,
    DocsPublishQueue,
    DocsTreeNode
  }

  def capture(community, actor, input) do
    if Repo.in_transaction?() do
      {:error, :export_unavailable}
    else
      Repo.transact_result(fn ->
        Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")

        with {:ok, site} <- community(community, actor),
             {:ok, trees} <- trees(site, input),
             {:ok, :pass} <- admit(site, actor, input, trees),
             {:ok, documents} <- documents(site, actor, trees, input.scope),
             {:ok, images} <- Images.references(site, documents) do
          {:ok, %{site: site, trees: trees, documents: documents, images: images}}
        end
      end)
    end
  rescue
    error in Postgrex.Error ->
      case error.postgres do
        %{code: :serialization_failure} -> {:error, :export_stale}
        _ -> reraise error, __STACKTRACE__
      end
  end

  defp community(community, actor) do
    with %Ecto.Query{} = query <-
           CMS.Gate.scope(Community, actor, :read, CMS.Gate.Context.Scope.Community.public()),
         %Community{} = site <- Repo.one(from(c in query, where: c.id == ^community.id)) do
      {:ok, site}
    else
      _ -> {:error, :export_forbidden}
    end
  end

  defp trees(site, input) do
    ids = input.collection_ids
    stage = if input.scope == "public", do: :public, else: :draft

    collections =
      Repo.all(
        from(c in DocsCollection,
          where: c.community_id == ^site.id and c.id in ^ids and is_nil(c.archived_at),
          order_by: c.id,
          select: %{id: c.id, title: c.title, slug: c.slug}
        )
      )

    if length(collections) == length(ids) do
      nodes =
        Repo.all(
          from(n in DocsTreeNode,
            where: n.community_id == ^site.id and n.collection_id in ^ids and n.stage == ^stage,
            order_by: [n.index, n.node_id],
            limit: 6_001
          )
        )

      versions =
        Repo.all(
          from(q in DocsPublishQueue,
            where: q.community_id == ^site.id and q.collection_id in ^ids,
            select:
              {q.collection_id, q.tree_lock_version, q.public_release_id,
               q.public_presentation_revision}
          )
        )
        |> Map.new(fn {id, draft, release, public} ->
          {id, if(stage == :draft, do: draft, else: {release, public})}
        end)

      normalize(collections, nodes, versions)
    else
      {:error, :export_forbidden}
    end
  end

  defp normalize(_, nodes, _) when length(nodes) > 6_000, do: {:error, :export_blocked}

  defp normalize(collections, nodes, versions) do
    grouped = Enum.group_by(nodes, & &1.collection_id)

    Enum.reduce_while(collections, {:ok, []}, fn collection, {:ok, acc} ->
      case TargetTree.build(Map.get(grouped, collection.id, []), []) do
        {:ok, valid} ->
          tree = %{
            collection: collection,
            nodes: Enum.sort_by(valid, &{&1.index, &1.node_id}),
            version: versions[collection.id]
          }

          {:cont, {:ok, [tree | acc]}}

        _ ->
          {:halt, {:error, :export_blocked}}
      end
    end)
  end

  defp admit(_, _, %{scope: "public"}, _), do: {:ok, :pass}

  defp admit(site, actor, _, trees) do
    Enum.reduce_while(Enum.reverse(trees), {:ok, :pass}, fn tree, _ ->
      selected = %{site | docs_collection_id: tree.collection.id}

      with {:ok, :acquired} <- SiteLock.acquire(selected),
           {:ok, _} <-
             CMS.Gate.check_community_workflow_in_transaction(actor, :manage_docs, selected) do
        {:cont, {:ok, :pass}}
      else
        _ -> {:halt, {:error, :export_forbidden}}
      end
    end)
  end

  defp documents(site, actor, trees, scope) do
    locations =
      for tree <- trees, %{type: :page, doc_id: id} <- tree.nodes, do: {id, tree.collection.id}

    ids = locations |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()

    with %Ecto.Query{} = visible <-
           CMS.Gate.scope(Article, actor, :read, CMS.Gate.Context.Scope.Doc.public()) do
      published =
        Repo.all(
          from([a, gate_article_binding: b, gate_article_public: p] in visible,
            join: body in ArticlePublicBody,
            on: body.article_id == a.id and body.snapshot_id == p.snapshot_id,
            where: b.community_id == ^site.id and a.id in ^ids and a.thread == :doc,
            select:
              {a.id,
               %{
                 owner: {:snapshot_id, p.snapshot_id},
                 revision: a.doc_publication_revision,
                 json: body.json,
                 slug: p.slug,
                 inner_id: b.inner_id
               }}
          )
        )
        |> Map.new()

      if scope == "public" do
        if map_size(published) == length(ids) do
          {:ok, published}
        else
          {:error, :export_forbidden}
        end
      else
        drafts(site, actor, ids, Map.new(locations), published)
      end
    else
      _ -> {:error, :export_forbidden}
    end
  end

  defp drafts(site, actor, ids, locations, published) do
    bindings =
      Repo.all(
        from(b in ArticleBinding,
          where: b.community_id == ^site.id and b.article_id in ^ids,
          select: {b.article_id, b.inner_id}
        )
      )
      |> Map.new()

    Enum.reduce_while(ids, {:ok, %{}}, fn id, {:ok, acc} ->
      selected = %{site | docs_collection_id: locations[id]}

      with {:ok, _} <-
             CMS.Gate.check_working_copy_read_in_transaction(
               actor,
               %Article{id: id, thread: :doc},
               selected
             ),
           {:ok, state} <- DefaultCopy.load(selected, id),
           true <- state.lifecycle.state in [:draft, :published],
           {:ok, document} <- draft(state.work, published[id], bindings[id]) do
        {:cont, {:ok, Map.put(acc, id, document)}}
      else
        _ -> {:halt, {:error, :export_forbidden}}
      end
    end)
  end

  defp draft(nil, nil, _), do: {:error, :export_forbidden}
  defp draft(nil, public, _), do: {:ok, public}

  defp draft(work, _, inner_id) do
    body = CMS.Articles.Body.document(work)

    {:ok,
     %{
       owner: {:working_copy_id, work.id},
       revision: work.revision,
       json: body.json,
       slug: work.slug,
       inner_id: inner_id
     }}
  end
end
