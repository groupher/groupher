defmodule GroupherServer.CMS.Import.NativePackage do
  @moduledoc """
  复核解包后的 v2 原始文件。调用方负责归档记录、来源身份、权限及后续应用。

  输入为包含 manifest.json 的相对路径与原始字节映射，也可传文件对列表以保留重复路径。
  返回原始清单、按内容键去重的正文、资源、正式页索引和应用阻断。全程无数据库写入。

      原始文件 -> 校验清单和正文 -> 汇总索引、资源及应用阻断
  """

  alias GroupherServer.CMS
  alias CMS.Artiment.BodyBag
  alias CMS.Import.NativePackage.{Content, JSON, Manifest, PNG}

  @max_file 10 * 1024 * 1024
  @max_total 100 * 1024 * 1024

  def validate(files) when is_map(files) or is_list(files) do
    with {:ok, files} <- files(files),
         {:ok, bytes} <- manifest_bytes(files),
         {:ok, raw} <- JSON.decode(bytes, "manifest.json"),
         {:ok, manifest} <- Manifest.validate(raw),
         {:ok, {contents, paths}} <-
           entries(manifest["contents"], :content, files, MapSet.new(["manifest.json"])),
         {:ok, {assets, paths}} <- entries(manifest["assets"], :asset, files, paths),
         {:ok, :pass} <- check_files(paths, files),
         {:ok, pages} <- pages(manifest["collections"], contents),
         index = %{
           contents: contents,
           assets: assets,
           pages: pages,
           png_keys: png_keys(assets, files)
         },
         {:ok, bodies} <- bodies(manifest["contents"], files, index) do
      {:ok,
       %{
         manifest: manifest,
         manifest_digest: digest(bytes),
         bodies: Map.new(bodies, fn {key, body} -> {key, body.ast} end),
         assets: Map.new(assets, fn {key, item} -> {key, files[item["path"]]} end),
         pages: pages,
         blockers: Enum.flat_map(manifest["contents"], &bodies[&1["contentKey"]].blockers)
       }}
    end
  end

  def validate(_), do: error("archive", "无效文件列表", "manifest.json")

  defp files(entries) do
    entries
    |> Enum.take(5_001)
    |> Enum.reduce_while({:ok, {%{}, 0}}, fn
      {path, bytes}, {:ok, {files, size}} when is_binary(path) and is_binary(bytes) ->
        total = size + byte_size(bytes)

        cond do
          map_size(files) >= 5_000 -> {:halt, limit("files", "文件数超限")}
          total > @max_total -> {:halt, limit("files", "展开体积超限")}
          not Manifest.valid_path?(path) -> {:halt, error("archive", "归档路径", "files")}
          JSON.units(path) > 1_024 -> {:halt, limit("files", "路径过长")}
          Map.has_key?(files, path) -> {:halt, error("archive", "重复路径", "manifest.json")}
          byte_size(bytes) > @max_file -> {:halt, limit(path, "单文件超限")}
          true -> {:cont, {:ok, {Map.put(files, path, bytes), total}}}
        end

      _, _ ->
        {:halt, error("archive", "无效文件", "manifest.json")}
    end)
    |> case do
      {:ok, {files, _}} -> {:ok, files}
      error -> error
    end
  end

  defp manifest_bytes(files) do
    case Map.fetch(files, "manifest.json") do
      {:ok, _} = result -> result
      :error -> error("archive", "缺少清单", "manifest.json")
    end
  end

  defp entries(items, kind, files, paths) do
    {name, field, label} =
      case kind do
        :content -> {"contents", "contentKey", "正文"}
        :asset -> {"assets", "assetKey", "资源"}
      end

    reduce(items, name, {%{}, paths}, fn item, path, {index, paths} ->
      key = item[field]
      bytes = files[item["path"]]

      cond do
        Map.has_key?(index, key) ->
          semantic("#{path}.#{field}", "重复#{label}键")

        MapSet.member?(paths, item["path"]) ->
          semantic("#{path}.path", "重复文件路径")

        is_nil(bytes) ->
          semantic("#{path}.path", "缺少#{label}文件")

        kind == :content and match?({:error, :too_large}, BodyBag.validate_json_size(bytes)) ->
          limit("#{path}.path", "正文体积超限")

        digest(bytes) != item["digest"] ->
          semantic("#{path}.digest", "#{label}摘要不符")

        true ->
          {:ok, {Map.put(index, key, item), MapSet.put(paths, item["path"])}}
      end
    end)
  end

  defp check_files(paths, files) do
    if MapSet.size(paths) == map_size(files) do
      {:ok, :pass}
    else
      semantic("files", "未声明文件")
    end
  end

  defp pages(collections, contents) do
    with {:ok, state} <-
           reduce(collections, "collections", %{keys: MapSet.new(), pages: %{}, links: []}, fn
             collection, path, state -> collection(collection, path, state, contents)
           end),
         {:ok, :pass} <- links(state.links, state.pages) do
      {:ok, state.pages}
    end
  end

  defp collection(collection, path, state, contents) do
    key = collection["sourceCollectionKey"]
    local = %{nodes: MapSet.new(), positions: MapSet.new(), pages: %{}, links: state.links}

    with false <- MapSet.member?(state.keys, key),
         {:ok, local} <- nodes(collection["tabs"], "#{path}.tabs", local, key, contents),
         {:ok, :pass} <-
           pins(collection["pins"], "#{path}.pins", local.pages, key) do
      {:ok,
       %{
         keys: MapSet.put(state.keys, key),
         pages: Map.merge(state.pages, local.pages),
         links: local.links
       }}
    else
      true -> semantic("#{path}.sourceCollectionKey", "重复集合键")
      error -> error
    end
  end

  defp pins(items, path, pages, collection) do
    with {:ok, _} <-
           reduce(items, path, MapSet.new(), fn pin, at, used ->
             key = pin["nodeKey"]

             cond do
               not Map.has_key?(pages, {collection, key}) ->
                 semantic("#{at}.nodeKey", "缺失 Pin 目标")

               MapSet.member?(used, key) ->
                 semantic("#{at}.nodeKey", "重复 Pin 目标")

               true ->
                 {:ok, MapSet.put(used, key)}
             end
           end) do
      {:ok, :pass}
    end
  end

  defp nodes(items, path, state, collection, contents) do
    reduce(items, path, state, fn node, at, local ->
      key = node["nodeKey"]

      if MapSet.member?(local.nodes, key) do
        semantic("#{at}.nodeKey", "重复节点键")
      else
        local = %{local | nodes: MapSet.put(local.nodes, key)}

        case node do
          %{"groups" => groups} -> nodes(groups, "#{at}.groups", local, collection, contents)
          %{"pages" => pages} -> nodes(pages, "#{at}.pages", local, collection, contents)
          %{"target" => target} -> {:ok, %{local | links: [{target, at} | local.links]}}
          %{"contentKey" => content} -> page(local, {collection, key}, content, contents, at)
        end
      end
    end)
  end

  defp page(local, position, content, contents, at) do
    cond do
      not Map.has_key?(contents, content) ->
        semantic("#{at}.contentKey", "缺失正文引用")

      MapSet.member?(local.positions, content) ->
        semantic("#{at}.contentKey", "重复正式位置")

      true ->
        {:ok,
         %{
           local
           | positions: MapSet.put(local.positions, content),
             pages: Map.put(local.pages, position, content)
         }}
    end
  end

  defp links(links, pages) do
    Enum.reduce_while(Enum.reverse(links), {:ok, :pass}, fn {target, path}, _ ->
      case pages[{target["sourceCollectionKey"], target["nodeKey"]}] do
        nil -> {:halt, semantic("#{path}.target.nodeKey", "缺失 Link 目标")}
        key when key == :erlang.map_get("contentKey", target) -> {:cont, {:ok, :pass}}
        _ -> {:halt, semantic("#{path}.target.contentKey", "目标与正文不一致")}
      end
    end)
  end

  # 此处只识别候选格式。应用仍须核对执行身份、私有对象服务解码和正文绑定。
  defp png_keys(assets, files) do
    for {key, item} <- assets,
        PNG.supported?(files[item["path"]]),
        into: MapSet.new() do
      key
    end
  end

  defp bodies(items, files, index) do
    reduce(items, "contents", %{}, fn item, _, bodies ->
      path = item["path"]

      with {:ok, body} <- Content.validate(files[path], path, index) do
        {:ok, Map.put(bodies, item["contentKey"], body)}
      end
    end)
  end

  defp reduce(items, path, init, fun) do
    items
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, init}, fn {item, i}, {:ok, state} ->
      case fun.(item, "#{path}.#{i}", state) do
        {:ok, _} = result -> {:cont, result}
        error -> {:halt, error}
      end
    end)
  end

  defp digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  defp semantic(path, reason), do: error("semantic", reason, path)
  defp limit(path, reason), do: error("limit", reason, path)
  defp error(stage, reason, path), do: {:error, %{stage: stage, reason: reason, path: path}}
end
