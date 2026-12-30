defmodule GroupherServer.CMS.Import.DocValidator do
  @moduledoc """
  Validates SourceTree and confirmed Docs target intent without parsing source files.

      SourceTree + sourceInfo
               |
               v
      validate source contract -> plan TargetTree -> capture targetRevision
                                                     |
                                               user confirms
                                                     |
                                                     v
                              validate TargetTree + revision only

  Source semantics stay recursive here; the v1 flat Tabs/Groups TargetTree is
  introduced only by target planning. Confirmed intent is revalidated, never
  silently replanned, before Job creation and again inside atomic apply.

  See `docs/import/import-architecture.md` and
  `docs/import/bulk-import.md`.
  """

  require GroupherServer.CMS.DocTree.Const

  import Ecto.Query, warn: false

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.ErrorCat

  alias CMS.Import.Model.{Connection, ImportSourceMapping}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    Community,
    DocsCollection,
    DocsTreeNode
  }

  alias CMS.DocTree.Publish.Queue

  @max_depth CMS.DocTree.Const.max_depth()
  @max_nodes 6_000
  @max_target_revision_chars 2_000_000

  @doc "Validates SourceTree and returns a read-only TargetTree, counts, conflicts, and revision."
  def preview(%Community{} = community, source_info, source_tree, actor_ref) do
    with {:ok, community} <- CMS.Docs.Collections.target(community, community.docs_collection_id),
         {:ok, actor_ref} <- validate_actor_ref(actor_ref),
         {:ok, info} <- normalize_source_info(source_info),
         {:ok, _} <- validate_source_tree(source_tree),
         {:ok, _} <- validate_source_match(info, source_tree) do
      branch_slug = site_namespace(community, info)
      mapping_refs = source_mapping_refs(community, info)
      tree = plan_target_tree(source_tree, branch_slug, mapping_refs)
      pages = page_targets(tree)

      with {:ok, target_revision, shared} <- target_state(community, tree, actor_ref),
           {:ok, conflicts} <- page_conflicts(community, tree, pages, mapping_refs) do
        {:ok,
         %{
           conflicts: conflicts,
           counts: counts(tree),
           target_revision: target_revision,
           target_tree: mark_shared(tree, shared)
         }}
      end
    end
  end

  defp validate_actor_ref(ref = "user:" <> subject) when byte_size(subject) == 43 do
    {:ok, ref}
  end

  defp validate_actor_ref(_), do: {:error, ErrorCat.import_actor_not_found()}

  @doc "Revalidates only the confirmed target intent and revision; it never replans SourceTree."
  @spec validate_intent(Community.t(), User.t(), map(), map(), String.t(), map()) ::
          {:ok, :pass} | {:error, term()}
  def validate_intent(
        %Community{} = community,
        %User{} = actor,
        source_info,
        target_tree,
        target_revision,
        confirmations
      ) do
    with {:ok, community} <- CMS.Docs.Collections.target(community, community.docs_collection_id),
         {:ok, info} <- normalize_source_info(source_info),
         branch_slug <- site_namespace(community, info),
         mapping_refs <- source_mapping_refs(community, info),
         {:ok, _} <- validate_target_tree(target_tree, branch_slug, mapping_refs),
         {:ok, current_revision, shared} <-
           target_state(community, target_tree, Accounts.delegation_subject(actor)),
         true <- current_revision == target_revision,
         true <- mark_shared(target_tree, shared) == target_tree,
         {:ok, :pass} <- validate_selection(community, target_tree, confirmations, mapping_refs),
         {:ok, :pass} <- authorize_shared(community, actor, shared, confirmations, mapping_refs) do
      {:ok, :pass}
    else
      false ->
        {:error, ErrorCat.target_revision_conflict("The Docs target changed after Review")}

      error ->
        error
    end
  end

  defp validate_selection(community, tree, confirmations, mapping_refs) do
    selected = MapSet.new(Map.keys(confirmations))
    tree = filter_target_tree(tree, selected)

    wrong_confirmation =
      Enum.any?(confirmations, fn {ref, confirmed} ->
        Map.has_key?(mapping_refs, ref) != confirmed
      end)

    with false <- wrong_confirmation,
         {:ok, []} <- page_conflicts(community, tree, page_targets(tree), mapping_refs) do
      {:ok, :pass}
    else
      true ->
        {:error,
         ErrorCat.import_intent_conflict(
           "Overwrite confirmation does not match the selected Docs"
         )}

      {:ok, [_ | _]} ->
        {:error, ErrorCat.import_intent_conflict("Selected Docs conflict with the workspace")}

      {:error, _} = error ->
        error
    end
  end

  defp page_conflicts(community, tree, pages, mappings) do
    by_doc = Map.new(pages, fn {ref, page} -> {page["docId"], ref} end)
    unowned = for {id, ref} <- by_doc, not Map.has_key?(mappings, ref), do: id

    with {:ok, %{conflicting_doc_ids: conflicting}} <-
           CMS.DocTree.Import.plan(community, tree, by_doc) do
      occupied = Repo.all(from(a in Article, where: a.id in ^unowned, select: a.id))

      conflicts =
        (conflicting ++ occupied)
        |> Enum.uniq()
        |> Enum.map(fn id ->
          %{"sourceId" => Map.fetch!(by_doc, id), "code" => "target_identity_conflict"}
        end)
        |> Enum.sort_by(& &1["sourceId"])

      {:ok, conflicts}
    end
  end

  defp mark_shared(tree, shared) do
    update_in(tree, ["tabs", Access.all(), "groups", Access.all(), "pages"], fn pages ->
      mark_shared_pages(pages, shared)
    end)
  end

  defp mark_shared_pages(pages, shared) do
    Enum.map(pages, fn
      %{"type" => "group", "pages" => children} = group ->
        Map.put(group, "pages", mark_shared_pages(children, shared))

      %{"type" => "page", "docId" => id} = page ->
        Map.put(page, "shared", page["disposition"] == "overwrite" and MapSet.member?(shared, id))

      link ->
        link
    end)
  end

  defp authorize_shared(community, actor, shared, confirmations, mappings) do
    ids =
      for {ref, true} <- confirmations,
          id = mappings[ref],
          MapSet.member?(shared, id),
          do: id

    check_shared_permissions(community, actor, ids)
  end

  defp check_shared_permissions(_, _, []), do: {:ok, :pass}

  defp check_shared_permissions(community, actor, ids) do
    articles = Repo.all(from(a in Article, where: a.id in ^ids, order_by: a.id))

    if length(articles) == length(ids) and
         Enum.all?(articles, fn article ->
           Enum.all?([:read_draft, :edit_article], fn action ->
             match?({:ok, _}, CMS.Gate.Access.Check.article(actor, action, article, community))
           end)
         end) do
      {:ok, :pass}
    else
      {:error, CMS.Gate.ErrorCat.permission_denied()}
    end
  end

  defp site_namespace(%Community{id: id, docs_collection_id: collection_id}, info) do
    "site-#{id}-#{collection_id}-#{branch_slug(info["repo"], info["branch"])}"
  end

  @doc "Builds a deterministic source branch slug without exposing repository text as an ID."
  @spec branch_slug(String.t(), String.t()) :: String.t()
  def branch_slug(repo, branch) when is_binary(repo) and is_binary(branch) do
    repo_slug = repo |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> trim_slug()

    branch_slug =
      branch |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> trim_slug()

    digest =
      :sha256
      |> :crypto.hash("#{repo}\0#{branch}")
      |> Base.encode16(case: :lower)
      |> String.slice(0, 8)

    "github-#{String.slice(repo_slug, 0, 48)}-#{String.slice(branch_slug, 0, 32)}-#{digest}"
  end

  @doc "Removes non-ready pages and empty ancestors while retaining links beside ready pages."
  @spec filter_target_tree(map(), MapSet.t(String.t())) :: map()
  def filter_target_tree(target_tree, ready_external_refs) do
    tabs =
      target_tree
      |> Map.get("tabs", [])
      |> Enum.flat_map(fn tab ->
        {groups, ready?} =
          filter_target_children(Map.get(tab, "groups", []), ready_external_refs)

        if ready?, do: [Map.put(tab, "groups", groups)], else: []
      end)

    Map.put(target_tree, "tabs", tabs)
  end

  @doc "Indexes confirmed page targets by sourceId for Job item creation."
  @spec page_targets(map()) :: map()
  def page_targets(target_tree) do
    target_tree
    |> Map.get("tabs", [])
    |> Enum.flat_map(&collect_target_pages(Map.get(&1, "groups", [])))
    |> Map.new(&{&1["sourceId"], &1})
  end

  defp filter_target_children(pages, ready_external_refs) do
    pages
    |> Enum.reduce({[], false}, &filter_target_child(&1, &2, ready_external_refs))
    |> then(fn {pages, ready?} ->
      pages = Enum.reverse(pages)
      if ready?, do: {pages, true}, else: {[], false}
    end)
  end

  defp filter_target_child(%{"type" => "page"} = child, {kept, ready?}, ready_refs) do
    if MapSet.member?(ready_refs, child["sourceId"]) do
      {[child | kept], true}
    else
      {kept, ready?}
    end
  end

  defp filter_target_child(%{"type" => "link"} = child, {kept, ready?}, _ready_refs) do
    {[child | kept], ready?}
  end

  defp filter_target_child(%{"type" => "group"} = child, {kept, ready?}, ready_refs) do
    {nested, nested_ready?} = filter_target_children(Map.get(child, "pages", []), ready_refs)

    if nested_ready?, do: {[Map.put(child, "pages", nested) | kept], true}, else: {kept, ready?}
  end

  defp filter_target_child(_child, accumulator, _ready_refs), do: accumulator

  defp collect_target_pages(pages) do
    Enum.flat_map(pages, fn
      %{"type" => "page"} = page -> [page]
      %{"type" => "group", "pages" => nested} -> collect_target_pages(nested)
      _ -> []
    end)
  end

  defp normalize_source_info(source_info) when is_map(source_info) do
    with {:ok, repo} <- required_string(source_info, "repo"),
         {:ok, repo_url} <- required_string(source_info, "repo_url"),
         {:ok, branch} <- required_string(source_info, "branch"),
         {:ok, commit} <- required_string(source_info, "commit"),
         {:ok, framework} <- required_string(source_info, "framework"),
         {:ok, content_root} <- required_string(source_info, "content_root"),
         {:ok, config_paths} <- string_list(source_info, "config_paths") do
      {:ok,
       %{
         "repo" => repo,
         "repo_url" => repo_url,
         "branch" => branch,
         "commit" => commit,
         "framework" => framework,
         "content_root" => content_root,
         "config_paths" => config_paths
       }}
    end
  end

  defp normalize_source_info(_) do
    {:error, ErrorCat.custom("invalid sourceInfo contract")}
  end

  defp validate_source_tree(%{
         "schemaVersion" => 2,
         "source" => source,
         "navigation" => navigation
       })
       when is_map(source) and is_list(navigation) do
    with {:ok, _framework} <- required_string(source, "framework"),
         {:ok, _root} <- required_string(source, "root"),
         {:ok, _paths} <- string_list(source, "configPaths"),
         {:ok, _state} <- validate_source_nodes(navigation, 1, %{count: 0, ids: MapSet.new()}) do
      {:ok, :pass}
    end
  end

  defp validate_source_tree(_) do
    {:error, ErrorCat.custom("invalid SourceTree contract")}
  end

  defp validate_source_nodes(_nodes, depth, _state) when depth > @max_depth do
    {:error, ErrorCat.custom("SourceTree exceeds depth #{@max_depth}")}
  end

  defp validate_source_nodes(nodes, depth, state) when is_list(nodes) do
    Enum.reduce_while(nodes, {:ok, state}, &validate_source_node_step(&1, &2, depth))
  end

  defp validate_source_nodes(_nodes, _depth, _state) do
    {:error, ErrorCat.custom("SourceTree pages must be a list")}
  end

  defp validate_source_node_step(node, {:ok, current}, depth) do
    count = current.count + 1

    if count > @max_nodes do
      {:halt, {:error, ErrorCat.custom("SourceTree exceeds #{@max_nodes} nodes")}}
    else
      case validate_source_node(node, depth, current, count) do
        {:ok, next} -> {:cont, {:ok, next}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end
  end

  defp validate_source_node(node, _depth, _current, _count) when not is_map(node) do
    {:error, ErrorCat.custom("SourceTree contains an invalid node")}
  end

  defp validate_source_node(node, depth, current, _count) do
    cond do
      not valid_text?(node["sourceId"]) or not valid_text?(node["title"]) ->
        {:error, ErrorCat.custom("SourceTree node identity and title are required")}

      MapSet.member?(current.ids, node["sourceId"]) ->
        {:error, ErrorCat.custom("SourceTree contains a duplicate sourceId")}

      true ->
        next = %{count: current.count + 1, ids: MapSet.put(current.ids, node["sourceId"])}
        validate_source_node_type(node, next, depth)
    end
  end

  defp validate_source_node_type(%{"type" => type, "pages" => pages}, next, depth)
       when type in ["scope", "section"] do
    validate_source_nodes(pages, depth + 1, next)
  end

  defp validate_source_node_type(
         %{"type" => "page", "route" => route, "sourcePath" => path},
         next,
         _depth
       )
       when is_binary(route) and is_binary(path) do
    validate_source_page(route, path, next)
  end

  defp validate_source_node_type(%{"type" => "link", "href" => href}, next, _depth)
       when is_binary(href) do
    validate_source_link(href, next)
  end

  defp validate_source_node_type(%{"type" => "page"}, _next, _depth) do
    {:error, ErrorCat.custom("SourceTree page is invalid")}
  end

  defp validate_source_node_type(%{"type" => "link"}, _next, _depth) do
    {:error, ErrorCat.custom("SourceTree link is invalid")}
  end

  defp validate_source_node_type(_node, _next, _depth) do
    {:error, ErrorCat.custom("SourceTree node type is invalid")}
  end

  defp validate_source_page(route, path, next) do
    if valid_text?(route) and valid_text?(path) do
      {:ok, next}
    else
      {:error, ErrorCat.custom("SourceTree page is invalid")}
    end
  end

  defp validate_source_link(href, next) do
    if valid_text?(href) do
      {:ok, next}
    else
      {:error, ErrorCat.custom("SourceTree link is invalid")}
    end
  end

  defp validate_source_match(info, %{"source" => source}) do
    if info["framework"] == source["framework"] and
         info["content_root"] == source["root"] and
         info["config_paths"] == source["configPaths"] do
      {:ok, :pass}
    else
      {:error, ErrorCat.custom("sourceInfo does not match the SourceTree source contract")}
    end
  end

  defp plan_target_tree(
         %{"source" => source, "navigation" => navigation},
         branch_slug,
         mapping_refs
       ) do
    scopes =
      if Enum.all?(navigation, &(&1["type"] == "scope")) do
        navigation
      else
        [
          %{
            "type" => "scope",
            "sourceId" => "inferred:default",
            "title" => "Introduction",
            "pages" => navigation
          }
        ]
      end

    %{
      "namespace" => branch_slug,
      "schemaVersion" => 2,
      "source" => source,
      "tabs" => Enum.map(scopes, &plan_scope(&1, branch_slug, mapping_refs))
    }
  end

  defp plan_scope(scope, branch_slug, mapping_refs) do
    direct = Enum.filter(scope["pages"], &(&1["type"] in ["page", "link"]))
    sections = Enum.filter(scope["pages"], &(&1["type"] == "section"))

    %{
      "sourceId" => scope["sourceId"],
      "title" => scope["title"],
      "groups" =>
        maybe_overview_group(scope, direct, branch_slug, mapping_refs) ++
          Enum.map(sections, &plan_node(&1, branch_slug, mapping_refs)),
      "pins" => []
    }
  end

  defp maybe_overview_group(_scope, [], _branch_slug, _mapping_refs), do: []

  defp maybe_overview_group(scope, pages, branch_slug, mapping_refs) do
    [
      %{
        "type" => "group",
        "sourceId" => "planned:#{scope["sourceId"]}:overview",
        "title" => "Overview",
        "pages" => Enum.map(pages, &plan_node(&1, branch_slug, mapping_refs))
      }
    ]
  end

  defp plan_node(%{"type" => "section"} = node, branch_slug, mapping_refs) do
    %{
      "type" => "group",
      "sourceId" => node["sourceId"],
      "title" => node["title"],
      "pages" => Enum.map(node["pages"], &plan_node(&1, branch_slug, mapping_refs))
    }
  end

  defp plan_node(%{"type" => "page"} = node, branch_slug, mapping_refs) do
    %{
      "type" => "page",
      "sourceId" => node["sourceId"],
      "sourcePath" => node["sourcePath"],
      "title" => node["title"],
      "slug" => route_slug(node["route"]),
      "route" => node["route"],
      "disposition" =>
        if(Map.has_key?(mapping_refs, node["sourceId"]), do: "overwrite", else: "create"),
      "docId" =>
        Map.get(mapping_refs, node["sourceId"], target_ref(branch_slug, node["sourceId"]))
    }
  end

  defp plan_node(%{"type" => "link"} = node, _branch_slug, _mapping_refs) do
    %{
      "type" => "link",
      "sourceId" => node["sourceId"],
      "title" => node["title"],
      "slug" => slug(node["title"]),
      "href" => node["href"]
    }
  end

  defp validate_target_tree(
         %{"namespace" => branch_slug, "schemaVersion" => 2, "tabs" => tabs},
         branch_slug,
         mapping_refs
       )
       when is_list(tabs) do
    tabs
    |> validate_target_tabs(branch_slug, mapping_refs)
    |> normalize_target_validation()
  end

  defp validate_target_tree(_, _, _) do
    {:error, ErrorCat.custom("confirmed TargetTree does not match source intent")}
  end

  defp validate_target_tabs(tabs, branch_slug, mapping_refs) do
    Enum.reduce_while(tabs, {:ok, MapSet.new()}, fn tab, {:ok, ids} ->
      validate_target_tab(tab, branch_slug, mapping_refs, ids)
    end)
  end

  defp validate_target_tab(tab, branch_slug, mapping_refs, ids) do
    groups = tab["groups"]

    if is_map(tab) and is_list(groups) and valid_text?(tab["sourceId"]) and
         Enum.all?(groups, &(&1["type"] == "group")) do
      case validate_target_children(groups, branch_slug, mapping_refs, ids, 1) do
        {:ok, next} -> {:cont, {:ok, next}}
        error -> {:halt, error}
      end
    else
      {:halt, {:error, ErrorCat.custom("confirmed TargetTree contains an invalid tab")}}
    end
  end

  defp normalize_target_validation({:ok, _ids}), do: {:ok, :pass}
  defp normalize_target_validation(error), do: error

  defp validate_target_children(_pages, _branch_slug, _mapping_refs, _ids, depth)
       when depth > @max_depth do
    {:error, ErrorCat.custom("confirmed TargetTree exceeds depth #{@max_depth}")}
  end

  defp validate_target_children(pages, branch_slug, mapping_refs, ids, depth) do
    Enum.reduce_while(pages, {:ok, ids}, fn child, {:ok, current} ->
      case validate_target_child(child, branch_slug, mapping_refs, current, depth) do
        {:ok, next} -> {:cont, {:ok, next}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp validate_target_child(child, _branch_slug, _mapping_refs, _ids, _depth)
       when not is_map(child) do
    {:error, ErrorCat.custom("confirmed TargetTree contains an invalid child")}
  end

  defp validate_target_child(child, branch_slug, mapping_refs, ids, depth) do
    source_id = child["sourceId"]

    cond do
      not valid_text?(source_id) ->
        invalid_target_child()

      MapSet.member?(ids, source_id) ->
        duplicate_target_child()

      true ->
        validate_target_child_type(child, branch_slug, mapping_refs, ids, depth, source_id)
    end
  end

  defp validate_target_child_type(
         %{"type" => "group", "pages" => pages},
         branch_slug,
         mapping_refs,
         ids,
         depth,
         source_id
       )
       when is_list(pages) do
    validate_target_children(
      pages,
      branch_slug,
      mapping_refs,
      MapSet.put(ids, source_id),
      depth + 1
    )
  end

  defp validate_target_child_type(
         %{"type" => "page", "docId" => doc_id},
         branch_slug,
         mapping_refs,
         ids,
         _depth,
         source_id
       ) do
    if doc_id == Map.get(mapping_refs, source_id, target_ref(branch_slug, source_id)) do
      {:ok, MapSet.put(ids, source_id)}
    else
      {:error, ErrorCat.import_intent_conflict("The selected Doc target changed after Review")}
    end
  end

  defp validate_target_child_type(
         %{"type" => "link", "href" => href},
         _branch_slug,
         _mapping_refs,
         ids,
         _depth,
         source_id
       )
       when is_binary(href) do
    validate_target_link(href, ids, source_id)
  end

  defp validate_target_child_type(_child, _branch_slug, _mapping_refs, _ids, _depth, _source_id) do
    invalid_target_intent()
  end

  defp invalid_target_child do
    {:error, ErrorCat.custom("confirmed TargetTree contains an invalid child")}
  end

  defp duplicate_target_child do
    {:error, ErrorCat.custom("confirmed TargetTree contains a duplicate sourceId")}
  end

  defp invalid_target_intent do
    {:error, ErrorCat.custom("confirmed TargetTree child intent is invalid")}
  end

  defp validate_target_link(href, ids, source_id) do
    if valid_text?(href) do
      {:ok, MapSet.put(ids, source_id)}
    else
      invalid_target_intent()
    end
  end

  defp source_mapping_refs(community, info) do
    case Repo.get_by(Connection,
           community_id: community.id,
           platform: :github,
           source_ref: info["repo"],
           connection_key: info["branch"]
         ) do
      %Connection{id: connection_id} ->
        ImportSourceMapping
        |> where(
          [mapping],
          mapping.connection_id == ^connection_id and
            mapping.collection_id == ^community.docs_collection_id and mapping.thread == :doc
        )
        |> select([mapping], {mapping.external_ref, mapping.thread_ref})
        |> Repo.all()
        |> Map.new()

      nil ->
        %{}
    end
  end

  defp target_state(community, target_tree, actor_ref) do
    target_ids = Enum.map(page_targets(target_tree), fn {_ref, page} -> page["docId"] end)

    collection_docs =
      from(n in DocsTreeNode,
        where:
          n.community_id == ^community.id and n.collection_id == ^community.docs_collection_id and
            not is_nil(n.doc_id),
        select: n.doc_id
      )

    with {:ok, queue} <- Queue.read(community),
         {:ok, digest, shared} <- audience(community, target_ids, actor_ref),
         {:ok, revision} <- target_revision(community, queue, collection_docs, target_ids, digest) do
      {:ok, revision, shared}
    end
  end

  # 摘要绑定操作者和全部目标位置。只返回摘要，不向预览暴露其他社区身份。
  defp audience(community, ids, actor_ref) do
    with %Ecto.Query{} = visible <-
           CMS.Gate.scope(Article, nil, :read, CMS.Gate.Context.Scope.Doc.public()) do
      public_bindings =
        visible
        |> where([a], a.id in ^ids)
        |> select([gate_article_binding: b], b.id)
        |> Repo.all()
        |> Enum.sort()

      positions =
        Repo.all(
          from(b in ArticleBinding,
            join: a in Article,
            on: a.id == b.article_id,
            left_join: i in BindingInstance,
            on: i.physical_binding_id == b.id and is_nil(i.closed_at),
            left_join: n in DocsTreeNode,
            on: n.doc_id == b.article_id and n.community_id == b.community_id,
            left_join: c in DocsCollection,
            on: c.id == n.collection_id,
            where: b.article_id in ^ids,
            order_by: [b.article_id, b.id, n.collection_id, n.stage, n.node_id],
            select: %{
              article_id: b.article_id,
              community_id: b.community_id,
              binding_id: b.id,
              instance_id: i.id,
              collection_id: n.collection_id,
              stage: n.stage,
              node_id: n.node_id,
              archived_at: c.archived_at,
              visibility: a.visibility,
              visibility_community_id: a.visibility_community_id
            }
          )
        )

      shared =
        positions
        |> Enum.filter(fn position ->
          position.community_id != community.id or
            (not is_nil(position.collection_id) and
               position.collection_id != community.docs_collection_id)
        end)
        |> MapSet.new(& &1.article_id)

      facts = {:docs_import_audience_v1, actor_ref, positions, public_bindings}
      digest = :crypto.hash(:sha256, :erlang.term_to_binary(facts, [:deterministic]))
      {:ok, Base.encode16(digest, case: :lower), shared}
    end
  end

  defp target_revision(community, queue, collection_docs, target_ids, digest) do
    copies =
      Repo.all(
        from(l in ArticleLifecycle,
          join: b in ArticleBinding,
          on: b.article_id == l.article_id and b.community_id == ^community.id,
          left_join: w in ArticleWorkingCopy,
          on:
            w.article_id == l.article_id and w.scope_type == :default and
              w.scope_id == l.article_id,
          left_join: p in ArticlePublic,
          on: p.article_id == l.article_id,
          where:
            l.thread == :doc and
              (l.article_id in subquery(collection_docs) or l.article_id in ^target_ids),
          order_by: l.article_id,
          select: {l.article_id, l.version, w.id, w.revision, p.snapshot_id}
        )
      )
      |> Enum.map(&Tuple.to_list/1)

    # A structured revision captures D edits as well as navigation changes.
    revision =
      Jason.encode!([
        community.docs_collection_id,
        queue.tree_lock_version,
        queue.queue_revision,
        copies,
        digest
      ])

    if String.length(revision) <= @max_target_revision_chars do
      {:ok, revision}
    else
      {:error, ErrorCat.custom("The Docs target is too large to preview")}
    end
  end

  defp counts(target_tree) do
    tabs = target_tree["tabs"]
    nodes = Enum.flat_map(tabs, &collect_target_nodes(Map.get(&1, "groups", [])))

    %{
      assets: 0,
      groups: Enum.count(nodes, &(&1["type"] == "group")),
      links: Enum.count(nodes, &(&1["type"] == "link")),
      pages: Enum.count(nodes, &(&1["type"] == "page")),
      tabs: length(tabs)
    }
  end

  defp collect_target_nodes(pages) do
    Enum.flat_map(pages, fn child ->
      [
        child
        | if(child["type"] == "group", do: collect_target_nodes(child["pages"]), else: [])
      ]
    end)
  end

  defp target_ref(branch_slug, source_id) do
    hex = :crypto.hash(:sha256, "#{branch_slug}\0#{source_id}") |> Base.encode16(case: :lower)

    "#{String.slice(hex, 0, 8)}-#{String.slice(hex, 8, 4)}-5#{String.slice(hex, 13, 3)}-8#{String.slice(hex, 17, 3)}-#{String.slice(hex, 20, 12)}"
  end

  defp route_slug(route) do
    route
    |> String.split(["#", "?"], parts: 2)
    |> hd()
    |> String.trim("/")
    |> String.split("/")
    |> List.last()
    |> case do
      nil -> "index"
      "" -> "index"
      value -> slug(value)
    end
  end

  defp slug(value), do: value |> to_string() |> String.trim() |> String.downcase() |> trim_slug()

  defp trim_slug(value) do
    value
    |> String.replace(~r/[^a-z0-9\p{L}]+/u, "-")
    |> String.trim("-")
    |> case do
      "" -> "untitled"
      slug -> slug
    end
  end

  defp required_string(map, key) do
    case Map.get(map, key, Map.get(map, String.to_atom(key))) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, ErrorCat.custom("#{key} is required")}
    end
  end

  defp string_list(map, key) do
    case Map.get(map, key, Map.get(map, String.to_atom(key))) do
      values when is_list(values) ->
        if Enum.all?(values, &is_binary/1) do
          {:ok, values}
        else
          {:error, ErrorCat.custom("#{key} must contain strings")}
        end

      _ ->
        {:error, ErrorCat.custom("#{key} must be a list")}
    end
  end

  defp valid_text?(value), do: is_binary(value) and value != ""
end
