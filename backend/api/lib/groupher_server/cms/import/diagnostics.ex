defmodule GroupherServer.CMS.Import.Diagnostics do
  @moduledoc """
  按冻结计划的页面位置投影来源错误。仅明确可跳过的正文错误随页面选择变化。

      来源诊断 -> 核对页面身份和跳过决定 -> 计划冲突与警告
  """

  alias GroupherServer.CMS
  alias CMS.Import.NativePackage.Manifest

  @located_errors ~w(unresolved_anchor ambiguous_anchor missing_icon_link unsupported_icon_link)
  @exclusions ~w(hidden shared_fragment other_language generated_api component_page unlisted)
  @warnings ~w(unsupported_attribute draft_page excluded_source generated_api unsupported_component unsupported_dynamic_config unsupported_navigation duplicate_navigation uncertain_navigation_order)
  @page_codes ~w(unsupported_markdown empty_document unresolved_asset unresolved_link invalid_anchor)
  @global_codes ~w(ambiguous_route missing_navigation_target duplicate_navigation unsupported_navigation_link)
  @codes @located_errors ++ @page_codes ++ @global_codes ++ ["unsupported_image"]

  def conflicts(manifest, blockers, plan) do
    contents = MapSet.new(manifest["contents"], & &1["contentKey"])
    locations = Enum.group_by(plan["operations"], & &1["contentKey"])

    units =
      for unit <- plan["units"], key <- unit["targetKeys"], into: %{} do
        {key, unit["unitId"]}
      end

    pages =
      for collection <- manifest["collections"], key <- page_keys(collection["tabs"]), do: key

    unique = Enum.frequencies(pages)
    errors = Enum.filter(manifest["diagnostics"], &(&1["level"] == "error"))
    images = Map.new(blockers, &{&1["path"], &1})

    diagnostics =
      Enum.map(errors, fn item ->
        case source(item, contents, images) do
          {code, key, file} when code in @located_errors ->
            if file == key and is_binary(key) and unique[key] == 1 and
                 manifest["source"]["platform"] == "github" do
              {code, key, file}
            else
              {code, nil, file}
            end

          result ->
            result
        end
      end)

    native =
      Enum.map(blockers, fn item ->
        {"unsupported_image", item["contentKey"], path(item["sourcePath"])}
      end)

    (native ++ diagnostics)
    |> Enum.uniq()
    |> Enum.flat_map(fn
      {code, key, file} when is_binary(key) ->
        for row <- Map.get(locations, key, []),
            row["nodeType"] == "page",
            row["decision"] != "skip",
            row["operation"] != "removalCandidate" do
          row
          |> Map.take(~w(targetKey sourceCollectionKey nodeKey contentKey))
          |> Map.merge(%{
            "code" => code,
            "path" => file,
            "unitId" => units[row["targetKey"]],
            "resolution" => "skip"
          })
        end

      {code, _, file} ->
        [
          %{
            "code" => code,
            "targetKey" => nil,
            "sourceCollectionKey" => nil,
            "nodeKey" => nil,
            "contentKey" => nil,
            "path" => file,
            "unitId" => nil,
            "resolution" => "fixSource"
          }
        ]
    end)
    |> Enum.uniq()
  end

  def warnings(manifest, plan) do
    locations =
      plan["operations"]
      |> Enum.filter(&(&1["nodeType"] == "page"))
      |> Enum.group_by(& &1["contentKey"])

    for item <- manifest["diagnostics"],
        item["level"] == "warning",
        file <- [path(item["sourceRef"] || item["path"])],
        row <- Map.get(locations, file, [%{}]) do
      code = if item["code"] in @warnings, do: item["code"], else: "sourceWarning"

      warning = %{
        "code" => code,
        "path" => file,
        "targetKey" => row["targetKey"],
        "sourceCollectionKey" => row["sourceCollectionKey"],
        "nodeKey" => row["nodeKey"]
      }

      if code == "excluded_source" do
        reason = if item["message"] in @exclusions, do: item["message"], else: "unknown"
        Map.put(warning, "reason", reason)
      else
        warning
      end
    end
    |> Enum.uniq()
  end

  defp page_keys(nodes) do
    Enum.flat_map(nodes, fn
      %{"type" => "page", "contentKey" => key} -> [key]
      node -> page_keys(node["groups"] || node["pages"] || [])
    end)
  end

  defp source(%{"code" => "unsupported_image", "path" => path}, _, images)
       when is_map_key(images, path) do
    item = images[path]
    {"unsupported_image", item["contentKey"], path(item["sourcePath"])}
  end

  defp source(item, contents, _) do
    code = if item["code"] in @codes, do: item["code"], else: "unsupportedContent"
    ref = item["sourceRef"]
    file = path(ref || item["path"])
    key = if code in (@page_codes ++ @located_errors) and MapSet.member?(contents, ref), do: ref
    {code, key, file}
  end

  defp path(value) when is_binary(value) and byte_size(value) <= 1024 do
    if Manifest.valid_path?(value) and not Regex.match?(~r/[:?#@\p{Cf}]/u, value), do: value
  end

  defp path(_), do: nil
end
