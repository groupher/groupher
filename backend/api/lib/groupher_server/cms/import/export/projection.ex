defmodule GroupherServer.CMS.Import.Export.Projection do
  @moduledoc """
  将授权快照转为 v2 清单和闭合文件集合，汇总依赖与格式损失。

      授权快照 -> 生成导航、正文和资源清单 -> 预检依赖与损失
  """

  alias GroupherServer.CMS
  alias CMS.Import.Export.{Images, Navigation, Plate}
  alias CMS.Import.NativePackage.{Content, Manifest}

  @max_file 10 * 1024 * 1024
  @max_total 100 * 1024 * 1024

  def build(snapshot, input) do
    positions = Navigation.positions(snapshot)

    state = %{
      snapshot: snapshot,
      positions: positions,
      counts: %{},
      exclude: input.exclude_external
    }

    {collections, state} = Enum.map_reduce(snapshot.trees, state, &Navigation.collection/2)
    {contents, state} = Enum.map_reduce(Enum.sort(snapshot.documents), state, &Plate.content/2)

    assets =
      snapshot.images
      |> Map.values()
      |> Enum.uniq_by(& &1.digest)
      |> Enum.sort_by(& &1.digest)
      |> Enum.map(fn image ->
        %{
          "assetKey" => image.digest,
          "path" => Images.path(image.digest),
          "digest" => image.digest
        }
      end)

    manifest = %{
      "version" => 2,
      "sourceKey" => key(:source, snapshot.site.ref),
      "scope" => input.scope,
      "contents" => Enum.map(contents, &elem(&1, 0)),
      "assets" => assets,
      "collections" => collections
    }

    files =
      Map.new(contents, fn {item, bytes} -> {item["path"], bytes} end)
      |> Map.put("manifest.json", Jason.encode!(manifest))

    state = preflight(state, manifest, files)
    preview = preview(input, state, assets)
    {:ok, %{snapshot: snapshot, files: files, preview: preview}}
  end

  def originals(frozen, actor), do: Images.originals(frozen.snapshot, frozen.files, actor)

  def key(domain, value), do: digest(:erlang.term_to_binary({domain, value}, [:deterministic]))
  def digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  def count(state, code) do
    update_in(state.counts, &Map.update(&1, code, 1, fn n -> n + 1 end))
  end

  defp preflight(state, manifest, files) do
    images = state.snapshot.images |> Map.values() |> Enum.uniq_by(& &1.digest)

    bytes =
      Enum.sum(Enum.map(images, & &1.size)) + Enum.sum(Enum.map(Map.values(files), &byte_size/1))

    index = %{
      pages:
        Map.new(state.positions, fn p ->
          {{p.target["sourceCollectionKey"], p.target["nodeKey"]}, p.target["contentKey"]}
        end),
      contents: Map.new(manifest["contents"], &{&1["contentKey"], &1}),
      assets: Map.new(manifest["assets"], &{&1["assetKey"], &1}),
      png_keys: MapSet.new(images, & &1.digest)
    }

    cond do
      map_size(state.snapshot.documents) not in 1..300 or map_size(files) + length(images) > 5_000 or
        bytes > @max_total or
        Enum.any?(files, fn {_, data} -> byte_size(data) > @max_file end) or
          Enum.any?(images, &(&1.size > @max_file)) ->
        count(state, "capacity")

      not match?({:ok, _}, Manifest.validate(manifest)) ->
        count(state, "unsupported_navigation")

      true ->
        Enum.reduce(manifest["contents"], state, fn item, acc ->
          path = item["path"]

          case Content.validate(files[path], path, index) do
            {:ok, %{blockers: []}} -> acc
            _ -> count(acc, "unsupported_content")
          end
        end)
    end
  end

  defp preview(input, state, assets) do
    counts = state.counts
    shared = length(state.positions) - map_size(state.snapshot.documents)
    dependencies = list(counts, ["external_dependency"])

    blockers =
      list(counts, ~w(capacity unsupported_navigation unsupported_content ambiguous_target)) ++
        if(input.exclude_external, do: [], else: dependencies)

    losses =
      if input.format == "markdown" do
        counts
        |> Map.put("markdown_fidelity", map_size(state.snapshot.documents))
        |> Map.put("shared", shared)
        |> Map.put("images", length(assets))
        |> list(~w(markdown_fidelity rich_text hidden pin shared images links external_excluded))
      else
        list(counts, ["external_excluded"])
      end

    %{
      scope: input.scope,
      format: input.format,
      collection_count: length(state.snapshot.trees),
      page_count: length(state.positions),
      content_count: map_size(state.snapshot.documents),
      asset_count: length(assets),
      dependencies: dependencies,
      blockers: blockers,
      losses: losses
    }
  end

  defp list(counts, codes) do
    for code <- codes,
        count = Map.get(counts, code, 0),
        count > 0,
        do: %{code: code, count: count}
  end
end
