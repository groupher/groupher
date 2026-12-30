defmodule GroupherServer.CMS.DocTree.Workflows.Import.Locks do
  @moduledoc """
  按集合与文章身份加锁，锁后核验目标和正文写入资格。

      冻结目标与外部引用 -> 锁定集合并读取树 -> 锁定文章并复核写入资格
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.{BindingInstances, MutationLock}
  alias CMS.DocTree.Publish.{Queue, SiteLock}
  alias CMS.DocTree.WorkspacePersist
  alias CMS.Docs.Collections
  alias CMS.Import.Jobs
  alias CMS.Model.{Article, ArticleLifecycle, ArticlePublic, ArticleWorkingCopy, DocsCollection}

  def targets(locked, external \\ []) do
    with {:ok, community} <- Jobs.admit(locked.community, locked.actor),
         {:ok, resolved} <- resolve(locked.targets ++ external, community, locked.actor),
         {:ok, sites} <- lock_sites(resolved),
         {:ok, queues} <- lock_queues(sites, MapSet.new(external, & &1.target_key)),
         {:ok, slugs} <- collection_slugs(community, queues),
         {:ok, _} <- Jobs.admit(community, locked.actor) do
      trees =
        Map.new(queues, fn {target, site, queue} ->
          tree = %{
            community: site,
            queue: queue,
            slug: Map.fetch!(slugs, site.docs_collection_id),
            rows: WorkspacePersist.lock_nodes(site)
          }

          {target.target_key, tree}
        end)

      keys = MapSet.new(locked.targets, & &1.target_key)
      targets = for {target, _, _} <- queues, MapSet.member?(keys, target.target_key), do: target
      {:ok, targets, trees}
    end
  end

  defp collection_slugs(community, queues) do
    ids = Enum.map(queues, fn {_, site, _} -> site.docs_collection_id end)

    slugs =
      Repo.all(
        from(c in DocsCollection,
          where: c.community_id == ^community.id and c.id in ^ids and is_nil(c.archived_at),
          select: {c.id, c.slug}
        )
      )
      |> Map.new()

    if map_size(slugs) == length(ids), do: {:ok, slugs}, else: {:error, :import_intent_conflict}
  end

  defp resolve(targets, community, actor) do
    targets
    |> Enum.sort_by(& &1.target_key)
    |> Enum.reduce_while({:ok, []}, fn target, {:ok, acc} ->
      case resolve_target(target, community, actor) do
        {:ok, site} ->
          bound = %{target | collection_id: site.docs_collection_id}
          {:cont, {:ok, [{bound, site} | acc]}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, sites} -> {:ok, Enum.sort_by(sites, fn {_, site} -> site.docs_collection_id end)}
      error -> error
    end
  end

  defp resolve_target(%{collection_id: id}, community, _) when is_binary(id) do
    Collections.target(community, id)
  end

  defp resolve_target(
         %{collection_id: nil, new_collection_spec: %{"name" => name, "slug" => slug}},
         community,
         actor
       ) do
    case CMS.Gate.check_community_workflow_in_transaction(actor, :docs_queue_configure, community) do
      {:ok, canonical} ->
        case Collections.create(canonical, %{title: name, slug: slug}) do
          {:ok, site} -> {:ok, site}
          {:error, _} -> {:error, :import_intent_conflict}
        end

      {:error, _} ->
        {:error, :import_forbidden}
    end
  end

  defp resolve_target(_, _, _), do: {:error, :invalid_import_unit}

  defp lock_sites(sites) do
    Enum.reduce_while(sites, {:ok, sites}, fn {_, site}, acc ->
      case SiteLock.acquire(site) do
        {:ok, :acquired} -> {:cont, acc}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp lock_queues(sites, external) do
    Enum.reduce_while(sites, {:ok, []}, fn {target, site}, {:ok, acc} ->
      with {:ok, queue} <- lock_queue(target, site, external) do
        {:cont, {:ok, [{target, site, queue} | acc]}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, queues} -> {:ok, Enum.reverse(queues)}
      error -> error
    end
  end

  defp lock_queue(target, site, external) do
    if MapSet.member?(external, target.target_key) do
      with {:ok, %{id: id} = queue} when is_binary(id) <- Queue.read(site) do
        Queue.advance(site, queue, %{tree_lock_version: queue.tree_lock_version}, [])
      else
        {:ok, _} -> {:error, :import_intent_conflict}
        {:error, _} = error -> error
      end
    else
      with {:ok, queue} <- Queue.lock_or_create(site),
           true <- expected_revision?(target, queue) do
        {:ok, queue}
      else
        false -> {:error, :import_intent_conflict}
        {:error, _} = error -> error
      end
    end
  end

  defp expected_revision?(%{new_collection_spec: %{}}, queue), do: queue.tree_lock_version == 0

  defp expected_revision?(target, queue) do
    target.target_revision == Integer.to_string(queue.tree_lock_version)
  end

  def articles(locked, operations, references, trees) do
    ids =
      (operations ++ references)
      |> Enum.map(& &1["articleId"])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    community = locked.community

    with {:ok, :pass} <- MutationLock.admit(ids, [community.id], :exclusive),
         {:ok, :pass} <- MutationLock.lock_article_rows(ids),
         {:ok, :verified} <-
           BindingInstances.verify_community_bindings_in_transaction(community.id, ids),
         {:ok, states} <- load_states(ids),
         {:ok, :pass} <- authorize(locked, operations, states),
         {:ok, :pass} <- authorize_references(locked.actor, references, trees, states) do
      {:ok, states}
    end
  end

  defp load_states(ids) do
    articles = Repo.all(from(a in Article, where: a.id in ^ids and a.thread == :doc))

    lifecycles =
      Repo.all(
        from(l in ArticleLifecycle,
          where: l.article_id in ^ids and l.state in [:draft, :published],
          order_by: l.article_id,
          lock: "FOR UPDATE"
        )
      )
      |> Map.new(&{&1.article_id, &1})

    works =
      Repo.all(
        from(w in ArticleWorkingCopy,
          where: w.article_id in ^ids and w.scope_type == :default and w.scope_id == w.article_id,
          order_by: w.id,
          lock: "FOR UPDATE"
        )
      )
      |> Map.new(&{&1.article_id, &1})

    publics =
      Repo.all(
        from(p in ArticlePublic,
          where: p.article_id in ^ids,
          order_by: p.article_id,
          lock: "FOR UPDATE"
        )
      )
      |> Map.new(&{&1.article_id, &1})

    if length(articles) == length(ids) and map_size(lifecycles) == length(ids) and
         Enum.all?(ids, &(Map.has_key?(works, &1) or Map.has_key?(publics, &1))) do
      {:ok,
       Map.new(articles, fn article ->
         id = article.id

         {id,
          %{article: article, lifecycle: lifecycles[id], work: works[id], public: publics[id]}}
       end)}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp authorize_references(actor, rows, trees, states) do
    nodes =
      for {key, tree} <- trees, node <- tree.rows, node.type == :page, into: MapSet.new() do
        {key, node.node_id, node.doc_id}
      end

    rows
    |> Enum.uniq_by(&{&1["targetKey"], &1["treeNodeId"], &1["articleId"]})
    |> Enum.reduce_while({:ok, :pass}, fn row, acc ->
      id = row["articleId"]
      key = row["targetKey"]
      site = trees[key].community

      with true <- MapSet.member?(nodes, {key, row["treeNodeId"], id}),
           {:ok, _} <- CMS.Gate.Access.Check.article(actor, :read_draft, states[id].article, site) do
        {:cont, acc}
      else
        false -> {:halt, {:error, :import_intent_conflict}}
        {:error, _} -> {:halt, {:error, :import_forbidden}}
      end
    end)
  end

  defp authorize(locked, operations, states) do
    sites = Map.new(locked.targets, &{&1.target_key, &1.collection_id})

    operations
    |> Enum.filter(& &1["articleId"])
    |> Enum.uniq_by(&{&1["targetKey"], &1["articleId"]})
    |> Enum.reduce_while({:ok, :pass}, fn row, acc ->
      community = %{locked.community | docs_collection_id: sites[row["targetKey"]]}
      article = states[row["articleId"]].article

      case CMS.Gate.Access.Check.with_authorized_article_binding(
             locked.actor,
             :edit,
             {community, article},
             fn _ -> {:ok, :pass} end,
             :snapshot
           ) do
        {:ok, :pass} -> {:cont, acc}
        _ -> {:halt, {:error, :import_forbidden}}
      end
    end)
  end
end
