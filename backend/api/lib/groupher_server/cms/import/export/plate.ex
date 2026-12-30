defmodule GroupherServer.CMS.Import.Export.Plate do
  @moduledoc """
  保留 Plate 正文，重写授权图片与内部链接。

      版本正文 -> 解析图片与内部链接 -> 包内正文和引用清单
  """

  import GroupherServer.CMS.Import.Export.Projection, only: [count: 2, key: 2]

  alias GroupherServer.CMS
  alias CMS.Import.Export.{Navigation, Projection}

  def content({id, document}, state) do
    content_key = key(:content, id)
    {nodes, state} = rewrite(Jason.decode!(document.json), id, state)
    bytes = Jason.encode!(nodes)

    item = %{
      "contentKey" => content_key,
      "codec" => "plate-v1",
      "path" => "content/#{content_key}.json",
      "digest" => Projection.digest(bytes)
    }

    {{item, bytes}, state}
  end

  defp rewrite(nodes, id, state) when is_list(nodes) do
    {children, state} = Enum.map_reduce(nodes, state, &node(&1, id, &2))
    {List.flatten(children), state}
  end

  defp rewrite(nodes, _, state), do: {nodes, count(state, "unsupported_content")}

  defp node(%{"type" => "img", "assetPublicRef" => ref} = node, id, state) do
    case state.snapshot.images[{id, ref}] do
      nil -> {node, count(state, "unsupported_content")}
      image -> {node |> Map.delete("assetPublicRef") |> Map.put("assetKey", image.digest), state}
    end
  end

  defp node(%{"children" => nodes} = node, id, state) do
    {children, state} = rewrite(nodes, id, state)
    node = Map.put(node, "children", children)

    case node do
      %{"type" => "a", "url" => href} -> link(node, href, state)
      %{"type" => "p"} -> {node, state}
      _ -> {node, count(state, "rich_text")}
    end
  end

  defp node(%{"text" => _} = node, _, state) do
    if map_size(node) > 1 do
      {node, count(state, "rich_text")}
    else
      {node, state}
    end
  end

  defp node(node, _, state), do: {node, count(state, "unsupported_content")}

  defp link(node, href, state) do
    case Navigation.resolve(href, state, nil) do
      {:ok, target, anchor} ->
        rewritten =
          node
          |> Map.delete("url")
          |> Map.put("target", target)
          |> Navigation.with_anchor(anchor)

        {rewritten, count(state, "links")}

      :web ->
        {node, count(state, "links")}

      :external ->
        {node["children"], Navigation.external(state)}

      :ambiguous ->
        {node, count(state, "ambiguous_target")}

      :unsupported ->
        {node, count(state, "unsupported_content")}
    end
  end
end
