defmodule GroupherServer.CMS.Assets.BodyRefs do
  @moduledoc """
  按 Plate 节点顺序提取正文资源，保留节点路径和原有同层位置。

      Project / Assets.Refs -> BodyRefs -> Plate
  """

  @doc "返回正文资源候选，保留重复引用。"
  def candidates(ast), do: {:ok, walk(ast, [], []) |> Enum.reverse()}

  @doc "将同一份候选转换为 WorkingCopy 使用关系输入。"
  def persisted_inputs(ast) do
    {:ok, candidates} = candidates(ast)

    {:ok,
     Enum.map(candidates, fn candidate ->
       %{
         asset_public_ref: candidate.public_ref,
         usage: candidate.usage,
         block_id: candidate.block_id,
         block_type: candidate.block_type,
         position: List.last(candidate.path),
         source: "plate"
       }
     end)}
  end

  defp walk(nodes, parent, refs) when is_list(nodes) do
    Enum.reduce(Enum.with_index(nodes), refs, fn {node, index}, acc ->
      walk(node, parent ++ [index], acc)
    end)
  end

  defp walk(node, path, refs) when is_map(node) do
    type = get_attr(node, :type)
    usage = body_usage(type)

    ref =
      explicit_asset_ref(node) || asset_public_ref(get_attr(node, :url) || get_attr(node, :src))

    refs =
      if usage && is_binary(ref) && ref != "" do
        [
          %{
            public_ref: ref,
            usage: usage,
            block_id: get_attr(node, :id),
            block_type: type,
            origin: :node,
            path: path
          }
          | refs
        ]
      else
        refs
      end

    walk(get_attr(node, :children), path, refs)
  end

  defp walk(_, _, refs), do: refs

  @doc false
  def explicit_asset_ref(value) do
    get_attr(value, :assetPublicRef) || get_attr(value, :asset_public_ref) ||
      get_attr(value, :public_ref)
  end

  defp body_usage(type) when type in ["img", "image"], do: :inline
  defp body_usage(type) when type in ["attachment", "file"], do: :attachment
  defp body_usage(type) when type in ["embed", "video", "audio"], do: :embed
  defp body_usage(_type), do: nil

  @doc false
  def asset_public_ref(value) when is_binary(value) do
    case URI.parse(value).path do
      path when is_binary(path) ->
        case Enum.chunk_every(String.split(path, "/", trim: true), 2, 1, :discard)
             |> Enum.find_value(fn
               ["a", public_ref] -> public_ref
               _ -> nil
             end) do
          ref when is_binary(ref) and ref != "" -> ref
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def asset_public_ref(_value), do: nil

  defp get_attr(map, key), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))
end
