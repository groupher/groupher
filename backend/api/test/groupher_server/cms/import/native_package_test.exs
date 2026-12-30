defmodule GroupherServer.CMS.Import.NativePackageTest do
  use ExUnit.Case, async: true

  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.NativePackage

  @fixtures Path.expand("../../../../../../docs/import/m3-0/a", __DIR__)

  setup do
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(ref, event, &__MODULE__.record_query/4, {self(), ref})
    on_exit(fn -> :telemetry.detach(ref) end)
    %{ref: ref}
  end

  def record_query(_, _, _, {pid, ref}) when pid == self(), do: send(pid, {:query, ref})
  def record_query(_, _, _, _), do: :ok

  test "来源集合、节点与正文键按 255 字节校验，目标键仍限 128 字节" do
    files = sample("A")
    manifest = Jason.decode!(files["manifest.json"])

    target = %{
      target_key: String.duplicate("t", 128),
      existing_collection_id: Ecto.UUID.generate()
    }

    for key <- [
          String.duplicate("a", 128),
          String.duplicate("a", 129),
          String.duplicate("a", 255),
          String.duplicate("a", 256),
          String.duplicate("文", 85),
          String.duplicate("文", 85) <> "a"
        ] do
      navigation = %{
        target_key: target.target_key,
        source_collection_key: key,
        node_key: key,
        action: "useSource"
      }

      content = %{target_key: target.target_key, content_key: key, action: "keepLocal"}

      input = %{
        plan_revision: 1,
        targets: [Map.put(target, :source_collection_keys, [key])],
        decisions: []
      }

      raw = put_in(manifest, ["collections", Access.at(0), "sourceCollectionKey"], key)
      package = Map.put(files, "manifest.json", Jason.encode!(raw))

      if byte_size(key) <= 255 do
        assert {:ok, _} = NativePackage.validate(package)
        assert {:ok, _} = CMS.Import.Targets.validate(input)
        assert CMS.Import.Targets.decision?(navigation)
        assert CMS.Import.Targets.decision?(content)
      else
        assert {:error, %{stage: "limit", path: "collections.0.sourceCollectionKey"}} =
                 NativePackage.validate(package)

        assert {:error, :import_input_invalid} = CMS.Import.Targets.validate(input)
        refute CMS.Import.Targets.decision?(navigation)
        refute CMS.Import.Targets.decision?(content)
      end
    end

    oversized =
      Map.merge(target, %{
        target_key: String.duplicate("t", 129),
        source_collection_keys: ["desktop"]
      })

    assert {:error, :import_input_invalid} =
             CMS.Import.Targets.validate(%{plan_revision: 1, targets: [oversized], decisions: []})
  end

  test "A 与 B 保留原始图片、共享身份及双向引用，校验过程没有 SQL", %{ref: ref} do
    assert {:ok, a} = NativePackage.validate(sample("A"))
    assert a.manifest["scope"] == "public"
    assert a.pages == %{{"desktop", "intro"} => "setup"}
    assert a.blockers == []

    files = sample("B")
    assert {:ok, b} = NativePackage.validate(files)
    assert b.manifest["scope"] == "draft"
    assert b.manifest_digest == digest(files["manifest.json"])
    assert b.pages[{"desktop", "intro"}] == "desktop-intro"
    assert b.pages[{"cloud", "intro"}] == "cloud-intro"
    assert b.pages[{"desktop", "setup"}] == b.pages[{"cloud", "setup"}]
    assert map_size(b.bodies) == 3
    assert b.assets["diagram"] == files["assets/setup.png"]
    assert b.bodies["setup"] == Jason.decode!(files["content/setup.json"])
    assert b.blockers == []
    refute_received {:query, ^ref}
  end

  test "C 的 48 个独立反例按阶段和原因拒绝，正文路径含文件名", %{ref: ref} do
    cases = read("C.json") |> Jason.decode!()
    assert length(cases) == 48
    files = sample("B")

    for item <- cases do
      changed = mutate(files, item)
      assert {:error, failure} = NativePackage.validate(changed)
      assert failure.stage == item["stage"], inspect(item)
      assert failure.reason == item["reason"], inspect(item)

      expected =
        cond do
          item["reason"] == "缺失图片引用" -> "content/setup.json.1.assetKey"
          item["body"] -> "content/#{item["body"]}.json." <> item["path"]
          true -> item["path"]
        end

      assert failure.path == expected or String.starts_with?(failure.path, expected <> "."),
             inspect(item)
    end

    refute_received {:query, ^ref}
  end

  test "原始字节、重复属性、危险键和重复路径先于应用校验", %{ref: ref} do
    files = sample("B")

    for {raw, reason} <- [
          {~S({"version":2,"version":2}), "重复 JSON 字段"},
          {~S({"nested":{"__proto__":{}}}), "危险 JSON 字段"},
          {<<255>>, "非法 UTF-8"}
        ] do
      assert {:error, %{stage: "archive", reason: ^reason}} =
               NativePackage.validate(Map.put(files, "manifest.json", raw))
    end

    assert {:error, %{stage: "archive", reason: "重复路径"}} =
             NativePackage.validate([
               {"manifest.json", files["manifest.json"]} | Map.to_list(files)
             ])

    assert {:error, %{reason: "正文摘要不符"}} =
             NativePackage.validate(Map.update!(files, "content/setup.json", &String.trim/1))

    assert {:error, %{reason: "资源摘要不符"}} =
             NativePackage.validate(Map.update!(files, "assets/setup.png", &(&1 <> <<0>>)))

    assert {:error, %{reason: "未声明文件"}} = NativePackage.validate(Map.put(files, "other", ""))
    refute_received {:query, ^ref}
  end

  test "拒绝危险链接和图片 URL，允许合法三键交叉核验" do
    files = sample("B")

    matching = %{
      "body" => "desktop-intro",
      "path" => "0.children.1.target",
      "value" => %{
        "sourceCollectionKey" => "cloud",
        "nodeKey" => "intro",
        "contentKey" => "cloud-intro"
      }
    }

    assert {:ok, _} = NativePackage.validate(mutate(files, matching))

    for url <- [
          "javascript:alert(1)",
          "https://user@example.org",
          ~S(https://a.test/\b),
          "https://a.test/ x"
        ] do
      link = %{"type" => "a", "url" => url, "children" => [%{"text" => "link"}]}
      item = %{matching | "path" => "0.children.1", "value" => link}
      assert {:error, %{reason: "危险 URL"}} = NativePackage.validate(mutate(files, item))
    end

    image = %{"body" => "setup", "path" => "1.url", "value" => "https://a.test/img"}
    assert {:error, %{reason: "图片节点无效"}} = NativePackage.validate(mutate(files, image))
  end

  test "按 UTF-16 码元限制标识，并在超出文件数、正文及节点容量时拒绝" do
    files = sample("A")
    key = %{"path" => "sourceKey", "value" => String.duplicate("🙂", 512)}
    assert {:ok, _} = NativePackage.validate(mutate(files, key))

    assert {:error, %{stage: "limit"}} =
             NativePackage.validate(mutate(files, %{key | "value" => key["value"] <> "a"}))

    entries = for n <- 1..5_001, do: {"file/#{n}", ""}
    assert {:error, %{stage: "limit", reason: "文件数超限"}} = NativePackage.validate(entries)

    large = String.duplicate("a", 2 * 1_024 * 1_024 + 1)

    assert {:error, %{stage: "limit", reason: "正文体积超限"}} =
             NativePackage.validate(Map.put(files, "content/setup.json", large))

    nodes = [%{"type" => "p", "children" => List.duplicate(%{"text" => "a"}, 20_000)}]

    assert {:error, %{stage: "limit", reason: "too_many_nodes"}} =
             NativePackage.validate(replace_body(files, "setup", Jason.encode!(nodes)))
  end

  test "导航按 Tab 为 1 计深度，Pin 计入总节点量" do
    files = sample("A")
    page = %{"type" => "page", "nodeKey" => "intro", "title" => "Page", "contentKey" => "setup"}
    path = "collections.0.tabs.0.groups.0.pages"

    for depth <- [32, 33] do
      entry =
        Enum.reduce(1..(depth - 3), page, fn i, child ->
          %{"type" => "group", "nodeKey" => "group-#{i}", "title" => "Group", "pages" => [child]}
        end)

      changed = mutate(files, %{"path" => path, "value" => [entry]})

      if depth == 32 do
        assert {:ok, _} = NativePackage.validate(changed)
      else
        assert {:error, %{stage: "limit", reason: "导航深度超限"}} = NativePackage.validate(changed)
      end
    end

    links =
      for i <- 1..5_996 do
        %{
          "type" => "link",
          "title" => "Link",
          "nodeKey" => "link-#{i}",
          "target" => %{
            "sourceCollectionKey" => "desktop",
            "nodeKey" => "intro",
            "contentKey" => "setup"
          }
        }
      end

    at_limit = mutate(files, %{"path" => path, "value" => [page | links]})
    assert {:ok, _} = NativePackage.validate(at_limit)

    extra = %{hd(links) | "nodeKey" => "extra"}
    changed = mutate(files, %{"path" => path, "value" => [page, extra | links]})
    assert {:error, %{stage: "limit", reason: "导航节点超限"}} = NativePackage.validate(changed)
  end

  test "拒绝重复 Pin、重复正文路径及正文中的转义重复键" do
    files = sample("A")

    pin = %{"path" => "collections.0.pins.1", "value" => %{"nodeKey" => "intro"}}
    assert {:error, %{reason: "重复 Pin 目标"}} = NativePackage.validate(mutate(files, pin))

    duplicate = %{"path" => "assets.0.path", "value" => "content/setup.json"}
    assert {:error, %{reason: "重复文件路径"}} = NativePackage.validate(mutate(files, duplicate))

    raw = ~S([{"type":"p","children":[{"text":"one","te\u0078t":"two"}]}])

    assert {:error, %{stage: "archive", reason: "重复 JSON 字段", path: "content/setup.json"}} =
             NativePackage.validate(replace_body(files, "setup", raw))
  end

  test "嵌套图片拒绝，非 PNG 原图阻断应用" do
    files = sample("B")
    [paragraph, image | rest] = Jason.decode!(files["content/setup.json"])
    nested = Map.update!(paragraph, "children", &(&1 ++ [image]))
    changed = replace_body(files, "setup", Jason.encode!([nested | rest]))

    assert {:error, %{stage: "semantic", reason: "图片节点无效"}} =
             NativePackage.validate(changed)

    bytes = "not a PNG"
    manifest = Jason.decode!(files["manifest.json"])
    [asset] = manifest["assets"]
    manifest = %{manifest | "assets" => [%{asset | "digest" => digest(bytes)}]}
    changed = %{files | "manifest.json" => Jason.encode!(manifest), "assets/setup.png" => bytes}

    assert {:ok, %{blockers: [%{reason: "不支持或损坏的图片资源"}]}} =
             NativePackage.validate(changed)
  end

  test "PNG 预检排除截断、错误校验和及异常扫描线" do
    bytes = read("B/assets/setup.png")
    assert NativePackage.PNG.supported?(bytes)
    refute NativePackage.PNG.supported?(binary_part(bytes, 0, 32))
    refute NativePackage.PNG.supported?(bytes <> <<0>>)
    refute NativePackage.PNG.supported?(binary_part(bytes, 0, byte_size(bytes) - 1) <> <<0>>)

    header = binary_part(bytes, 0, 33)
    ending = binary_part(bytes, byte_size(bytes) - 12, 12)

    for raw <- [<<5, 0, 0>>, <<0, 0, 0, 0>>, <<0, 0>>] do
      data = :zlib.compress(raw)
      crc = :erlang.crc32(["IDAT", data])
      chunk = <<byte_size(data)::32, "IDAT", data::binary, crc::32>>
      refute NativePackage.PNG.supported?(header <> chunk <> ending)
    end
  end

  test "正文与导航锚点独立于目标三键，原始串保真且拒绝非法锚点" do
    files = sample("B")
    body = %{"body" => "desktop-intro", "path" => "0.children.1.anchor"}
    link = %{"path" => "collections.0.tabs.0.groups.0.pages.2.anchor"}
    anchor = "%E5%AE%89%E8%A3%85"

    changed =
      files |> mutate(Map.put(body, "value", anchor)) |> mutate(Map.put(link, "value", anchor))

    assert {:ok, package} = NativePackage.validate(changed)

    assert get_in(package.bodies, [
             "desktop-intro",
             Access.at(0),
             "children",
             Access.at(1),
             "anchor"
           ]) ==
             anchor

    assert [desktop, _] = package.manifest["collections"]
    assert [tab] = desktop["tabs"]
    assert [group] = tab["groups"]
    assert [_, _, %{"anchor" => ^anchor}] = group["pages"]

    for value <- ["", "a#b", "a b", "a\\b", "a\n", 1] do
      assert {:error, %{stage: "semantic", reason: "链接锚点无效"}} =
               NativePackage.validate(mutate(files, Map.put(body, "value", value)))

      assert {:error, %{stage: "schema", reason: "链接锚点无效"}} =
               NativePackage.validate(mutate(files, Map.put(link, "value", value)))
    end
  end

  defp sample(name) do
    bytes = read("#{name}/manifest.json")
    manifest = Jason.decode!(bytes)

    Map.new(manifest["contents"] ++ manifest["assets"], fn item ->
      path = item["path"]
      {path, read("#{name}/#{path}")}
    end)
    |> Map.put("manifest.json", bytes)
  end

  defp read(path), do: File.read!(Path.join(@fixtures, path))
  defp digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  defp mutate(files, item) do
    path = String.split(item["path"], ".")
    key = item["body"]
    file = if key, do: "content/#{key}.json", else: "manifest.json"
    data = files[file] |> Jason.decode!() |> change(path, item["value"])
    bytes = Jason.encode!(data)
    if key, do: replace_body(files, key, bytes), else: Map.put(files, file, bytes)
  end

  defp replace_body(files, key, bytes) do
    manifest = Jason.decode!(files["manifest.json"])

    contents =
      Enum.map(manifest["contents"], fn item ->
        if item["contentKey"] == key, do: %{item | "digest" => digest(bytes)}, else: item
      end)

    files
    |> Map.put("content/#{key}.json", bytes)
    |> Map.put("manifest.json", Jason.encode!(%{manifest | "contents" => contents}))
  end

  defp change(map, [key], nil) when is_map(map), do: Map.delete(map, key)
  defp change(map, [key], value) when is_map(map), do: Map.put(map, key, value)
  defp change(list, [_], value) when is_list(list), do: list ++ [value]

  defp change(map, [key | rest], value) when is_map(map) do
    Map.update!(map, key, &change(&1, rest, value))
  end

  defp change(list, [index | rest], value) when is_list(list) do
    List.update_at(list, String.to_integer(index), &change(&1, rest, value))
  end
end
