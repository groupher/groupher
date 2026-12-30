defmodule GroupherServer.CMS.Import.Export.Navigation do
  @moduledoc """
  按正式位置重建导航。跨集合目标需要显式集合或唯一正式位置。

      正式位置索引 -> 解析节点和跨集合引用 -> 导航与依赖
  """

  import GroupherServer.CMS.Import.Export.Projection, only: [count: 2, key: 2]

  alias GroupherServer.CMS
  alias CMS.Import.NativePackage.JSON

  def positions(snapshot) do
    for tree <- snapshot.trees, %{type: :page} = page <- tree.nodes do
      doc = snapshot.documents[page.doc_id]

      target = %{
        "sourceCollectionKey" => key(:collection, tree.collection.id),
        "nodeKey" => node_key(tree.collection, page),
        "contentKey" => key(:content, page.doc_id)
      }

      %{
        target: target,
        collection: tree.collection,
        article_id: page.doc_id,
        inner_id: to_string(doc.inner_id),
        node_id: page.node_id
      }
    end
  end

  def collection(tree, state) do
    collection = tree.collection
    children = Enum.group_by(tree.nodes, & &1.parent_node_id)
    pins = Enum.filter(tree.nodes, &(&1.type == :pin))

    {tabs, state} = entries(children, nil, collection, state)
    {pins, state} = Enum.map_reduce(pins, state, &link(&1, collection, &2))

    result = %{
      "sourceCollectionKey" => key(:collection, collection.id),
      "title" => collection.title,
      "slug" => collection.slug,
      "tabs" => tabs,
      "pins" => Enum.reject(pins, &is_nil/1)
    }

    {result, state}
  end

  defp entries(children, parent, collection, state) do
    parent_id = if parent, do: parent.node_id
    nodes = Map.get(children, parent_id, []) |> Enum.reject(&(&1.type == :pin))

    {entries, state} =
      Enum.map_reduce(nodes, state, fn node, acc ->
        base = %{"nodeKey" => node_key(collection, node), "title" => node.title}
        acc = if node.type == :link, do: acc, else: features(node, acc)

        case node.type do
          :tab ->
            {groups, acc} = entries(children, node, collection, acc)
            {Map.put(base, "groups", groups), acc}

          :group ->
            {pages, acc} = entries(children, node, collection, acc)
            group = Map.put(base, "pages", pages)
            group = if parent.type == :tab, do: group, else: Map.put(group, "type", "group")
            {group, acc}

          :page ->
            page =
              Map.merge(base, %{
                "type" => "page",
                "contentKey" => key(:content, node.doc_id),
                "hidden" => node.hidden,
                "unlisted" => node.unlisted
              })

            {page, acc}

          :link ->
            link(node, collection, acc)
        end
      end)

    {Enum.reject(entries, &is_nil/1), state}
  end

  defp features(node, state) do
    cond do
      node.marker not in [nil, %{}] or node.badge not in [nil, ""] ->
        count(state, "unsupported_navigation")

      node.hidden and node.type != :page ->
        count(state, "unsupported_navigation")

      node.hidden ->
        count(state, "hidden")

      true ->
        state
    end
  end

  defp link(node, collection, state) do
    state = features(node, state)

    case resolve(node.href, state, collection) do
      {:ok, target, nil} when node.type == :pin ->
        if target["sourceCollectionKey"] == key(:collection, collection.id) do
          {%{"nodeKey" => target["nodeKey"]}, count(state, "pin")}
        else
          {nil, count(state, "unsupported_navigation")}
        end

      {:ok, _, _} when node.type == :pin ->
        {nil, count(state, "unsupported_navigation")}

      {:ok, target, anchor} ->
        link = %{
          "nodeKey" => node_key(collection, node),
          "title" => node.title,
          "type" => "link",
          "target" => target
        }

        {with_anchor(link, anchor), count(state, "links")}

      :ambiguous ->
        {nil, count(state, "ambiguous_target")}

      :external ->
        {nil, external(state)}

      :web ->
        {nil, external(state)}

      :unsupported ->
        {nil, count(state, "unsupported_navigation")}
    end
  end

  def external(state) do
    state = count(state, "external_dependency")
    if state.exclude, do: count(state, "external_excluded"), else: state
  end

  def with_anchor(node, nil), do: node
  def with_anchor(node, anchor), do: Map.put(node, "anchor", anchor)

  def resolve(href, state, local) when is_binary(href) do
    case URI.new(href) do
      {:ok, %URI{host: nil, scheme: nil, fragment: anchor, path: path, query: query}}
      when is_binary(path) ->
        case target(path, query, state, local) do
          {:ok, target} ->
            if is_nil(anchor) or JSON.valid_anchor?(anchor) do
              {:ok, target, anchor}
            else
              :unsupported
            end

          other ->
            other
        end

      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) ->
        :web

      _ ->
        :unsupported
    end
  end

  def resolve(_, _, _), do: :unsupported

  defp target(path, query, state, local) do
    case String.split(path, "/") do
      ["", slug, "doc"] when slug == state.snapshot.site.slug ->
        stable_target(state.positions, query)

      ["", slug, "doc", id, page] when slug == state.snapshot.site.slug and page != "" ->
        locate(state.positions, id, query, local)

      _ ->
        :external
    end
  end

  defp stable_target(positions, query) do
    case query_pairs(query) do
      [{"collection", slug}, {"node", node_id}] -> position_target(positions, slug, node_id)
      _ -> :unsupported
    end
  end

  defp locate(positions, id, query, local) do
    matches = Enum.filter(positions, &(&1.inner_id == id or &1.article_id == id))

    case query_pairs(query) do
      nil ->
        local_matches = Enum.filter(matches, &(&1.collection == local))
        choose(if(local_matches == [], do: matches, else: local_matches))

      [{"collection", slug}] ->
        choose(Enum.filter(matches, &(&1.collection.slug == slug)))

      [{"collection", slug}, {"node", node_id}] ->
        position_target(matches, slug, node_id)

      _ ->
        :unsupported
    end
  end

  defp position_target(positions, slug, node_id) do
    positions
    |> Enum.filter(&(&1.collection.slug == slug and &1.node_id == node_id))
    |> choose()
  end

  defp query_pairs(nil), do: nil

  defp query_pairs(query) do
    query
    |> String.replace(~r/&(?:amp;)+/, "&")
    |> URI.query_decoder()
    |> Enum.sort()
  rescue
    ArgumentError -> :unsupported
  end

  defp choose([]), do: :external
  defp choose([position]), do: {:ok, position.target}
  defp choose(_), do: :ambiguous

  defp node_key(collection, node), do: key(:node, {collection.id, node.node_id})
end
