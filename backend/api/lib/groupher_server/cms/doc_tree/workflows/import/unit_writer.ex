defmodule GroupherServer.CMS.DocTree.Workflows.Import.UnitWriter do
  @moduledoc """
  在调用方持有的单元事务内写入已经授权、锁定并复核的目标。

      已解析的正文身份 -> 默认副本和历史 -> 各集合草稿目录 -> 来源映射
  """

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.WorkingCopy.{History, Store}
  alias CMS.DocTree.{DefaultCopy, Effects, WorkspacePersist}
  alias CMS.DocTree.Publish.{Queue, TargetTree}
  alias CMS.Import.{Datasets, DocAssets, Mappings, Model.Job}
  alias CMS.Model.{Article, ArticleWorkingCopy, Community, DocsPublishQueue}

  @fields ~w(node_id type parent_node_id index title href doc_id marker badge hidden unlisted)a

  @doc "按稳定身份写入 D 和草稿树。保留既有 Q、公开树和发布选择。"
  def run(
        %Job{community_id: site_id, actor_id: actor_id} = job,
        %User{id: actor_id} = actor,
        operation_ref,
        %{targets: targets, contents: contents, mappings: mappings}
      )
      when is_integer(site_id) and is_integer(actor_id) and is_list(targets) and targets != [] and
             is_list(contents) and is_list(mappings) and is_binary(operation_ref) do
    with true <- Repo.in_transaction?(),
         {:ok, operation_ref} <- Ecto.UUID.cast(operation_ref),
         {:ok, trees} <- prepare_trees(targets, site_id),
         {:ok, :pass} <- validate_owners(trees, contents, mappings),
         {:ok, articles} <- write_contents(job, contents, actor, operation_ref),
         {:ok, collections} <- write_trees(trees, operation_ref),
         {:ok, rows} <- mapping_rows(mappings, articles, contents),
         {:ok, _} <- commit_mappings(job, rows) do
      {:ok, %{articles: articles, collections: collections, mappings: rows}}
    else
      false -> {:error, :transaction_required}
      :error -> {:error, :invalid_import_unit}
      {:error, _} = error -> error
    end
  end

  def run(_, _, _, _), do: {:error, :invalid_import_unit}

  defp prepare_trees(targets, site_id) do
    Enum.reduce_while(targets, {:ok, %{}}, fn target, {:ok, trees} ->
      with %{
             community: %Community{id: ^site_id, docs_collection_id: id},
             queue: %DocsPublishQueue{community_id: ^site_id, collection_id: id},
             rows: rows,
             nodes: nodes
           }
           when is_binary(id) and is_list(rows) <- target,
           false <- Map.has_key?(trees, id),
           true <- Enum.all?(rows, &owned_row?(&1, site_id, id)),
           {:ok, nodes} <- TargetTree.build(nodes, []),
           previous = Map.new(rows, &{&1.node_id, Map.take(&1, @fields)}),
           by_id = Map.new(nodes, &{&1.node_id, &1}),
           true <- Enum.all?(rows, &Map.has_key?(by_id, &1.node_id)) do
        changed = Enum.reject(nodes, &(previous[&1.node_id] == &1))
        tree = Map.merge(target, %{nodes: by_id, changed: changed})
        {:cont, {:ok, Map.put(trees, id, tree)}}
      else
        {:error, _} = error -> {:halt, error}
        _ -> {:halt, {:error, :invalid_import_unit}}
      end
    end)
  end

  defp owned_row?(row, site_id, collection_id) do
    row.community_id == site_id and row.collection_id == collection_id and row.stage == :draft
  end

  defp validate_owners(trees, contents, mappings) do
    owners = MapSet.new(contents, & &1.article_id)

    pages =
      for {id, tree} <- trees,
          {_, %{type: :page, doc_id: article_id}} <- tree.nodes,
          into: MapSet.new(),
          do: {id, article_id}

    valid =
      length(contents) == MapSet.size(owners) and
        Enum.all?(contents, fn item ->
          id = item.community.docs_collection_id

          trees[id] != nil and trees[id].community.id == item.community.id and
            MapSet.member?(pages, {id, item.article_id})
        end) and
        Enum.all?(mappings, fn row ->
          with %{nodes: nodes} <- trees[row.collection_id],
               %{type: type, doc_id: doc_id} <- nodes[row.tree_node_id] do
            row.node_type == Atom.to_string(type) and row.article_id == doc_id
          else
            _ -> false
          end
        end)

    if valid, do: {:ok, :pass}, else: {:error, :invalid_import_unit}
  end

  defp write_contents(job, contents, actor, operation_ref) do
    origin = %{
      source: :import,
      service_ref: "service:import",
      causation_command_id: operation_ref
    }

    contents
    |> Enum.sort_by(& &1.article_id)
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, %{}}, fn {item, index}, {:ok, written} ->
      event = History.event_attrs(actor, operation_ref, item.community.id, origin, index)

      case write_content(job, item, actor, event) do
        {:ok, work} -> {:cont, {:ok, Map.put(written, item.article_id, work)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp write_content(job, %{state: nil} = item, actor, event) do
    attrs = Map.put(item.attrs, :article_id, item.article_id)
    initial = if item.asset_keys == [], do: attrs, else: Map.delete(attrs, :body_bag)

    with {:ok, created} <-
           CMS.Docs.Content.create_workspace(item.community, initial, actor, event.operation_ref),
         {:ok, :pass} <- bind_images(job, item, actor),
         {:ok, work} <- finish_initial_copy(created.working_copy, item, actor),
         {:ok, _} <-
           History.record_initial_in_transaction(
             created.article,
             work,
             actor,
             event.operation_ref,
             Map.put(event, :type, :create)
           ) do
      {:ok, work}
    end
  end

  defp write_content(
         job,
         %{
           article_id: id,
           state: %{article: %Article{id: id, thread: :doc} = article} = state
         } = item,
         actor,
         event
       ) do
    with true <- state.lifecycle.state in [:draft, :published],
         {:ok, work} <- default_copy(item.community, state, actor),
         %ArticleWorkingCopy{article_id: ^id, scope_type: :default, scope_id: ^id} <- work,
         {:ok, :pass} <- bind_images(job, item, actor) do
      History.record_save_in_transaction(article, work, actor, event.operation_ref, event, fn ->
        Store.save_loaded(work, item.attrs, actor, work.revision, item.community.id)
      end)
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_doc_lifecycle}
    end
  end

  defp write_content(_, _, _, _), do: {:error, :invalid_doc_identity}

  defp finish_initial_copy(work, %{asset_keys: []}, _), do: {:ok, work}

  defp finish_initial_copy(work, item, actor) do
    Store.save_loaded(work, item.attrs, actor, work.revision, item.community.id)
  end

  defp bind_images(job, item, actor) do
    with {:ok, refs} <- bind_resources(job, item, actor) do
      verify_images(item.attrs.body_bag, item.asset_keys, refs)
    end
  end

  defp bind_resources(_, %{asset_keys: []}, _), do: {:ok, %{}}

  defp bind_resources(job, item, actor) do
    DocAssets.bind(
      job,
      actor,
      item.target_key,
      item.content_key,
      item.article_id,
      item.asset_keys
    )
  end

  @doc "核对 Publisher 正文中的顶层图片与事务内绑定结果，重复引用保留原位置。"
  def verify_images(body, keys, refs) do
    with {:ok, nodes} when is_list(nodes) <- Jason.decode(body["json"] || body[:json]),
         {:ok, actual} <- image_refs(nodes),
         expected = Enum.map(Enum.uniq(keys), &refs[&1]),
         true <- Enum.all?(expected, &is_binary/1),
         true <- Enum.uniq(actual) == expected do
      {:ok, :pass}
    else
      _ -> {:error, :doc_image_unavailable}
    end
  end

  defp image_refs(nodes) do
    Enum.reduce_while(nodes, {:ok, []}, fn node, {:ok, refs} ->
      case node do
        %{"type" => "img", "assetPublicRef" => ref, "children" => [%{"text" => ""} = text]}
        when is_binary(ref) and map_size(text) == 1 ->
          if valid_image?(node, ref) do
            {:cont, {:ok, [ref | refs]}}
          else
            {:halt, {:error, :doc_image_unavailable}}
          end

        %{} ->
          if contains_image?(node) do
            {:halt, {:error, :doc_image_unavailable}}
          else
            {:cont, {:ok, refs}}
          end

        _ ->
          {:halt, {:error, :doc_image_unavailable}}
      end
    end)
    |> case do
      {:ok, refs} -> {:ok, Enum.reverse(refs)}
      error -> error
    end
  end

  defp valid_image?(node, ref) do
    Regex.match?(~r/\Aasset_[a-zA-Z0-9_-]{1,74}\z/, ref) and
      Map.keys(node) -- ~w(type assetPublicRef children id _id) == [] and
      Enum.all?(Map.take(node, ~w(id _id)), fn {_, value} -> is_binary(value) end)
  end

  defp contains_image?(%{"type" => type}) when type in ["img", "image"], do: true
  defp contains_image?(%{"assetKey" => _}), do: true
  defp contains_image?(%{"assetPublicRef" => _}), do: true

  defp contains_image?(%{"children" => children}) when is_list(children) do
    Enum.any?(children, &contains_image?/1)
  end

  defp contains_image?(_), do: false

  defp default_copy(_, %{work: %ArticleWorkingCopy{} = work}, _), do: {:ok, work}

  defp default_copy(site, %{work: nil, article: article, public: %{snapshot_id: id}}, actor) do
    DefaultCopy.ensure(site, article.id, id, actor)
  end

  defp default_copy(_, _, _), do: {:error, :invalid_doc_lifecycle}

  defp write_trees(trees, operation_ref) do
    trees
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, %{}}, fn {id, tree}, {:ok, revisions} ->
      case write_tree(tree, operation_ref) do
        {:ok, revision} -> {:cont, {:ok, Map.put(revisions, id, revision)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp write_tree(%{changed: [], queue: queue}, _), do: {:ok, queue.tree_lock_version}

  defp write_tree(tree, operation_ref) do
    with {:ok, :pass} <- WorkspacePersist.save(tree.community, tree.rows, tree.changed),
         {:ok, queue} <-
           Queue.advance(
             tree.community,
             tree.queue,
             %{tree_lock_version: tree.queue.tree_lock_version},
             [:tree_lock_version],
             operation_ref
           ),
         {:ok, :pass} <- Effects.enqueue_invalidation(tree.community, operation_ref) do
      {:ok, queue.tree_lock_version}
    end
  end

  defp mapping_rows(rows, articles, contents) do
    bodies = Map.new(contents, &{&1.article_id, &1.attrs.body_bag})

    {:ok,
     Enum.map(rows, fn row ->
       case articles[row.article_id] do
         _ when row.content_decision in ["skip", "keepLocal"] ->
           row

         nil ->
           row

         work ->
           body = Map.fetch!(bodies, row.article_id)
           json = body["json"] || body[:json]

           baseline =
             Map.merge(row.baseline, %{
               "contentVersionRef" => "#{work.id}:#{work.revision}",
               "localDigest" => Datasets.digest(json)
             })

           %{row | baseline: baseline}
       end
     end)}
  end

  defp commit_mappings(_, []), do: {:ok, :pass}
  defp commit_mappings(job, rows), do: Mappings.commit(job, rows)
end
