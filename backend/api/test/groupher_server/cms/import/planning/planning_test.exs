defmodule GroupherServer.CMS.Import.PlanningTest do
  use ExUnit.Case, async: true

  alias GroupherServer.CMS
  alias CMS.Import.{NativePackage, Planning}

  @package_b Path.expand("../../../../../../../docs/import/m3-0/a/B", __DIR__)

  test "页面正文和位置同名时仍独立解决冲突、撤销和复核保留凭据" do
    row = binding("a", "intro")
    local = Map.put(state("local"), "navigationDigest", digest("local navigation"))
    row = %{row | "base" => state("old"), "local" => local}
    input = %{fixture([{"a", "intro"}]) | "bindings" => [row]}

    input =
      put_in(
        input,
        [
          "dataset",
          "collections",
          Access.at(0),
          "tabs",
          Access.at(0),
          "groups",
          Access.at(0),
          "pages",
          Access.at(0),
          "title"
        ],
        "Source page"
      )

    body = %{"targetKey" => "a", "contentKey" => "intro", "action" => "keepLocal"}

    nav = %{
      "targetKey" => "a",
      "sourceCollectionKey" => "a",
      "nodeKey" => "page",
      "action" => "useSource"
    }

    assert {:ok, initial} = Planning.build(input)

    assert [%{"contentDecision" => "conflict", "navigationDecision" => "conflict"}] =
             pages(initial)

    assert Enum.sort(Enum.map(initial["conflicts"], & &1["dimension"])) == ~w(content navigation)

    assert {:ok, body_only} = Planning.build(%{input | "decisions" => [body]})
    assert [%{"dimension" => "navigation"}] = body_only["conflicts"]
    assert {:ok, nav_only} = Planning.build(%{input | "decisions" => [nav]})
    assert [%{"dimension" => "content"}] = nav_only["conflicts"]

    assert {:ok, both} = Planning.build(%{input | "decisions" => [body, nav]})
    assert both["conflicts"] == []

    assert [%{"contentDecision" => "keepLocal", "navigationDecision" => "update"} = page] =
             pages(both)

    assert {:ok, ^both} = Planning.build(%{input | "decisions" => [nav, body]})

    changed = Map.put(row, "retained", page["retained"])
    changed = put_in(changed, ["local", "normalizedContentDigest"], digest("edited again"))
    input = %{input | "bindings" => [changed], "decisions" => [nav]}
    assert {:ok, stale} = Planning.build(input)
    assert [%{"code" => "retainedChanged", "dimension" => "content"}] = stale["conflicts"]
    assert [%{"contentDecision" => "conflict", "navigationDecision" => "update"}] = pages(stale)
    skip = %{body | "action" => "skip"}
    assert {:error, :import_input_invalid} = Planning.build(%{input | "decisions" => [skip, nav]})
  end

  test "导航决定只认同一目标内绑定的来源节点，拒绝正文、重复键和越界身份" do
    input = fixture([{"a", "intro"}, {"b", "guide"}])

    decision = %{
      "targetKey" => "a",
      "sourceCollectionKey" => "a",
      "nodeKey" => "group",
      "action" => "keepLocal"
    }

    for rows <- [
          [decision],
          [decision, decision],
          [Map.put(decision, "sourceCollectionKey", "b")],
          [Map.put(decision, "nodeKey", "absent")],
          [Map.put(decision, "action", "share")],
          [Map.put(decision, "contentKey", "intro")]
        ] do
      assert {:error, :import_input_invalid} = Planning.build(%{input | "decisions" => rows})
    end
  end

  test "共享正文和新节点引用传递归并，独立副本保留自己的身份" do
    input = fixture([{"a", "intro"}, {"b", "intro"}, {"c", "guide"}, {"d", "copy"}])
    link = %{"sourceCollectionKey" => "b", "nodeKey" => "page", "contentKey" => "intro"}
    input = links(input, "guide", [link])
    choices = [{"a", "intro", "share"}, {"b", "intro", "share"}, {"d", "copy", "independentCopy"}]
    input = decisions(input, choices)

    assert {:ok, %{"conflicts" => [], "units" => [joint, separate]} = plan} =
             Planning.build(input)

    assert joint["targetKeys"] == ~w(a b c)
    assert Enum.sort(Enum.map(joint["dependencies"], & &1["kind"])) == ~w(content link)
    assert separate["targetKeys"] == ["d"]
    assert {:ok, _} = Ecto.UUID.cast(joint["unitId"])
    assert [a, b, c, d] = pages(plan)
    assert a["contentIdentity"] == b["contentIdentity"]
    assert a["contentIdentity"] != d["contentIdentity"]
    assert Enum.map([a, b, c, d], & &1["contentDecision"]) == ~w(create reuse create create)
    assert {:ok, ^plan} = Planning.build(Map.update!(input, "targets", &Enum.reverse/1))
    assert ^plan = Jason.decode!(Jason.encode!(plan))
  end

  test "同名节点按来源集合区分，合并到同一目标仍禁止第二个正式位置" do
    input = fixture([{"a", "intro"}, {"b", "guide"}])
    target = hd(input["targets"]) |> Map.put("sourceCollectionKeys", ["a", "b"])
    assert {:ok, plan} = Planning.build(%{input | "targets" => [target]})
    assert [a, b] = pages(plan)
    assert a["nodeKey"] == b["nodeKey"]
    assert a["sourceCollectionKey"] != b["sourceCollectionKey"]
    assert plan["conflicts"] == []

    duplicate = fixture([{"a", "intro"}, {"b", "intro"}])
    assert conflicts(%{duplicate | "targets" => [target]}) == ["duplicatePosition"]
  end

  test "缺失、跳过和歧义引用均阻止确认，已提交的有效链接不重放" do
    input = fixture([{"a", "guide"}, {"b", "intro"}])
    input = links(input, "guide", [%{"contentKey" => "intro"}])
    assert {:ok, plan} = Planning.build(input)
    assert [unit] = plan["units"]
    assert unit["targetKeys"] == ["a", "b"]
    assert conflicts(decisions(input, [{"b", "intro", "skip"}])) == ["unresolvedReference"]

    completed = %{"unitId" => Ecto.UUID.generate(), "targetKeys" => ["b"], "dependencies" => []}
    pending = %{input | "completedUnits" => [completed]}
    assert conflicts(pending) == ["unresolvedReference"]
    assert {:ok, plan} = Planning.build(%{pending | "bindings" => [binding("b", "intro")]})
    assert [%{"targetKeys" => ["a"], "dependencies" => []}] = plan["units"]
    assert [%{"targetKey" => "a"}] = pages(plan)
    assert plan["conflicts"] == []

    ambiguous = fixture([{"a", "guide"}, {"b", "intro"}, {"c", "intro"}])
    ambiguous = links(ambiguous, "guide", [%{"contentKey" => "intro"}])
    ambiguous = decisions(ambiguous, [{"b", "intro", "share"}, {"c", "intro", "share"}])
    assert conflicts(ambiguous) == ["ambiguousReference"]
  end

  test "显式定位的正文键不匹配时禁止退回同名或本地内容" do
    input = fixture([{"a", "guide"}, {"b", "intro"}])
    link = %{"sourceCollectionKey" => "b", "nodeKey" => "page", "contentKey" => "guide"}
    assert conflicts(links(input, "guide", [link])) == ["unresolvedReference"]
    assert conflicts(links(input, "guide", [Map.delete(link, "contentKey")])) == []
  end

  test "正文与导航分别判断三方变化，等价变更只推进基线" do
    input = fixture([{"a", "intro"}])

    for {base, local, expected} <- [
          {"intro", "intro", "skip"},
          {"old", "old", "update"},
          {"intro", "local", "keepLocal"},
          {"old", "intro", "advanceBaseline"},
          {"old", "local", "conflict"}
        ] do
      row = binding("a", "intro")
      row = %{row | "base" => state(base), "local" => state(local)}
      assert {:ok, plan} = Planning.build(%{input | "bindings" => [row]})
      assert [page] = pages(plan)
      assert page["operation"] == expected
      assert page["comparison"]["assets"] == %{"base" => %{}, "local" => %{}, "source" => %{}}
      assert page["navigationDecision"] == "skip"
      assert plan["conflicts"] != [] == (expected == "conflict")
    end
  end

  test "共享写入须确认，保留决定只在完整事实一致时沿用" do
    row = binding("a", "intro")
    row = %{row | "base" => state("old"), "local" => state("old"), "audienceDigest" => "shared"}
    input = %{fixture([{"a", "intro"}]) | "bindings" => [row]}
    assert conflicts(input) == ["sharedAudience"]
    assert {:ok, plan} = Planning.build(decisions(input, [{"a", "intro", "useSource"}]))
    assert [%{"contentDecision" => "update"}] = pages(plan)

    assert {:ok, plan} = Planning.build(decisions(input, [{"a", "intro", "keepLocal"}]))
    assert [%{"retained" => proof}] = pages(plan)
    retained = %{row | "retained" => proof}
    input = %{input | "bindings" => [retained]}
    assert {:ok, plan} = Planning.build(input)
    assert [%{"contentDecision" => "keepLocal", "navigationDecision" => "skip"}] = pages(plan)

    changed = %{retained | "audienceDigest" => "new"}
    assert conflicts(%{input | "bindings" => [changed]}) == ["retainedChanged"]
    assert conflicts(put_in(input, ["dataset", "parserVersion"], "v3")) == ["retainedChanged"]
    assert conflicts(put_in(input, ["dataset", "codecVersion"], "v3")) == ["recomputeRequired"]
    assert conflicts(%{input | "bindings" => [%{row | "base" => nil}]}) == ["missingBase"]
    denied = %{row | "authorized" => false}
    assert {:error, :import_forbidden} = Planning.build(%{input | "bindings" => [denied]})
  end

  test "同一 Article 的不同写入提交前冲突，重复决定拒绝" do
    input = fixture([{"a", "intro"}, {"b", "guide"}])
    first = binding("a", "intro")
    second = %{binding("b", "guide") | "articleId" => first["articleId"]}
    assert conflicts(%{input | "bindings" => [first, second]}) == ["contradictoryWrite"]
    invalid = decisions(input, [{"a", "intro", "share"}, {"a", "intro", "skip"}])
    assert {:error, :import_input_invalid} = Planning.build(invalid)
  end

  test "来源身份不明时只允许明确新建副本，缺少附件仍阻止确认" do
    input = fixture([{"a", "intro"}])
    input = put_in(input, ["dataset", "contents", Access.at(0), "identity"], "unresolved")
    assert conflicts(input) == ["unresolvedIdentity"]
    assert conflicts(decisions(input, [{"a", "intro", "share"}])) == ["unresolvedIdentity"]

    copy = decisions(input, [{"a", "intro", "independentCopy"}])
    assert conflicts(copy) == []
    assert conflicts(%{copy | "bindings" => [binding("a", "intro")]}) == ["unresolvedIdentity"]
    missing = put_in(copy, ["dataset", "contents", Access.at(0), "assetKeys"], ["image"])
    assert conflicts(missing) == ["unresolvedAsset"]
  end

  test "旧映射撤下只生成候选，已存在的引用不强制归并" do
    input = fixture([{"a", "guide"}, {"b", "intro"}])
    input = links(input, "guide", [%{"contentKey" => "intro"}])
    removed = %{binding("b", "old") | "nodeKey" => "old"}
    input = %{input | "bindings" => [binding("b", "intro"), removed]}
    assert {:ok, plan} = Planning.build(input)
    assert plan["conflicts"] == []
    assert Enum.map(plan["units"], & &1["targetKeys"]) == [["a"], ["b"]]
    assert Enum.any?(plan["operations"], &(&1["operation"] == "removalCandidate"))
  end

  test "来源导航换键时沿用正文映射并保留旧节点为撤下候选" do
    input = fixture([{"a", "intro"}])
    original = %{binding("a", "intro") | "nodeKey" => "old"}
    assert {:ok, plan} = Planning.build(%{input | "bindings" => [original]})
    assert [page] = pages(plan)
    assert page["articleId"] == original["articleId"]
    assert page["treeNodeId"] == nil
    assert page["contentDecision"] == "skip"
    assert page["navigationDecision"] == "create"
    assert plan["conflicts"] == []
  end

  test "B 包只提示 Desktop 的 start，摘要按规范位置编号，保留来源原序" do
    input = package_b()
    assert {:ok, plan} = Planning.build(input)

    assert [%{"sourceCollectionKey" => "desktop", "nodeKey" => "start"}] =
             Enum.filter(plan["operations"], & &1["orderNormalized"])

    siblings =
      for row <- plan["operations"],
          row["sourceCollectionKey"] == "desktop",
          row["parentKey"] == "start" do
        {row["nodeKey"], row["index"]}
      end

    assert siblings == [{"more", 0}, {"intro", 1}, {"shortcut", 2}]

    path = [
      "dataset",
      "collections",
      Access.at(0),
      "tabs",
      Access.at(0),
      "groups",
      Access.at(0),
      "pages"
    ]

    original = get_in(input, path)
    assert Enum.map(original, & &1["nodeKey"]) == ~w(intro more shortcut)
    canonical = put_in(input, path, Planning.Navigation.ordered(original))
    assert {:ok, normalized} = Planning.build(canonical)
    refute Enum.any?(normalized["operations"], & &1["orderNormalized"])

    assert Enum.map(normalized["operations"], & &1["navigationDigest"]) ==
             Enum.map(plan["operations"], & &1["navigationDigest"])
  end

  test "Link 摘要保留原始锚点，锚点变化不影响其他节点及正文" do
    input = package_b()

    path = [
      "dataset",
      "collections",
      Access.at(0),
      "tabs",
      Access.at(0),
      "groups",
      Access.at(0),
      "pages",
      Access.at(2)
    ]

    anchor = "install%20step"
    changed = put_in(input, path ++ ["anchor"], anchor)
    assert {:ok, original} = Planning.build(input)
    assert {:ok, anchored} = Planning.build(changed)
    assert pages(anchored) == pages(original)
    assert anchored["conflicts"] == original["conflicts"]

    changed_nodes =
      for {before, after_link} <- Enum.zip(original["operations"], anchored["operations"]),
          before["navigationDigest"] != after_link["navigationDigest"] do
        after_link
      end

    assert [%{"nodeKey" => "shortcut", "navigationDigest" => digest}] = changed_nodes
    target = ["desktop", "setup", "setup", anchor]
    expected = ["link", "shortcut", "start", 2, "安装说明", nil, false, false, nil, target]
    assert digest == Planning.Navigation.digest(expected)
  end

  test "未列出状态独立于隐藏标记并参与导航摘要" do
    input = package_b()
    assert {:ok, plan} = Planning.build(input)

    assert [cloud] =
             Enum.filter(
               pages(plan),
               &(&1["sourceCollectionKey"] == "cloud" and &1["nodeKey"] == "setup")
             )

    facts = ["page", "setup", "start", 1, "云端准备", "setup", false, true, nil, nil]
    assert cloud["navigationDigest"] == Planning.Navigation.digest(facts)
  end

  test "规范化保持子组与页面及链接各自的相对顺序" do
    siblings =
      for type <- ~w(page group link group page link), do: %{"type" => type}

    assert Planning.Navigation.ordered(siblings) ==
             Enum.map([1, 3, 0, 2, 4, 5], &Enum.at(siblings, &1))
  end

  test "B 包要求确认两个 setup 的共享，两个同名 intro 始终独立" do
    input = package_b()
    assert {:ok, plan} = Planning.build(input)
    assert [%{"code" => "sharedIdentity"}, %{"code" => "sharedIdentity"}] = plan["conflicts"]
    assert Enum.sort(Enum.map(plan["conflicts"], & &1["targetKey"])) == ~w(cloud desktop)
    assert Enum.all?(plan["conflicts"], &(&1["contentKey"] == "setup"))
    candidates = for row <- pages(plan), row["contentKey"] == "setup", do: row["contentIdentity"]
    assert [pending] = Enum.uniq(candidates)

    choices = [{"desktop", "setup", "share"}, {"cloud", "setup", "share"}]
    assert {:ok, confirmed} = Planning.build(decisions(input, choices))
    assert confirmed["conflicts"] == []
    assert [%{"targetKeys" => ["cloud", "desktop"]}] = confirmed["units"]
    assert length(pages(confirmed)) == 4
    assert length(Enum.uniq_by(pages(confirmed), & &1["contentIdentity"])) == 3
    assert Enum.count(pages(confirmed), &(&1["contentDecision"] == "create")) == 3
    assert Enum.count(pages(confirmed), &(&1["contentDecision"] == "reuse")) == 1

    assert Enum.all?(pages(confirmed), fn row ->
             row["contentIdentity"] == pending == (row["contentKey"] == "setup")
           end)

    copies = [{"desktop", "setup", "independentCopy"}, {"cloud", "setup", "independentCopy"}]
    independent = decisions(input, copies)
    assert {:ok, copies} = Planning.build(independent)
    assert copies["conflicts"] == []
    assert length(Enum.uniq_by(pages(copies), & &1["contentIdentity"])) == 4
  end

  test "共享决定覆盖整组，拒绝混合动作、虚构位置和未授权绑定" do
    input = package_b()
    partial = decisions(input, [{"desktop", "setup", "share"}])
    assert conflicts(partial) == ["sharedIdentity", "sharedIdentity"]
    choices = [{"desktop", "setup", "share"}, {"cloud", "setup", "independentCopy"}]
    mixed = decisions(input, choices)
    assert {:error, :import_input_invalid} = Planning.build(mixed)

    assert {:error, :import_input_invalid} =
             Planning.build(decisions(input, [{"desktop", "desktop-intro", "share"}]))

    denied = %{binding("desktop", "setup") | "authorized" => false, "nodeKey" => "setup"}
    assert {:error, :import_forbidden} = Planning.build(%{partial | "bindings" => [denied]})
  end

  test "已有共享映射不拆分，独立文章不能借共享决定合并" do
    input = fixture([{"a", "intro"}, {"b", "intro"}])
    first = binding("a", "intro")
    second = binding("b", "intro")
    shared = %{second | "articleId" => first["articleId"]}
    assert {:ok, plan} = Planning.build(%{input | "bindings" => [first, shared]})
    assert plan["conflicts"] == []
    assert length(Enum.uniq_by(pages(plan), & &1["contentIdentity"])) == 1

    chosen = decisions(input, [{"a", "intro", "share"}, {"b", "intro", "share"}])

    assert {:error, :import_intent_conflict} =
             Planning.build(%{chosen | "bindings" => [first, second]})
  end

  test "B 包落库改写后的摘要不同，原样重导不误报，来源增量只更新一篇" do
    input = package_b()
    choices = [{"desktop", "setup", "share"}, {"cloud", "setup", "share"}]
    assert {:ok, plan} = Planning.build(decisions(input, choices))
    ids = Map.new(pages(plan), &{&1["contentKey"], Ecto.UUID.generate()})

    bindings =
      for row <- pages(plan) do
        key = row["contentKey"]
        raw = digest("rewritten:" <> key)

        assets =
          if key == "setup",
            do: %{"diagram" => hd(input["dataset"]["assets"])["digest"]},
            else: %{}

        base = %{
          "assetDigests" => assets,
          "normalizedContentDigest" => row["normalizedContentDigest"],
          "navigationDigest" => row["navigationDigest"],
          "localDigest" => raw,
          "codecVersion" => "plate-v1"
        }

        local = %{base | "normalizedContentDigest" => digest("local:" <> key)}

        %{
          "targetKey" => row["targetKey"],
          "sourceCollectionKey" => row["sourceCollectionKey"],
          "nodeKey" => row["nodeKey"],
          "contentKey" => key,
          "articleId" => ids[key],
          "treeNodeId" => Ecto.UUID.generate(),
          "base" => base,
          "local" => local,
          "authorized" => true
        }
      end

    repeated = %{input | "bindings" => bindings}
    assert {:ok, unchanged} = Planning.build(repeated)
    assert unchanged["conflicts"] == []
    assert Enum.all?(pages(unchanged), &(&1["contentDecision"] == "skip"))

    match = Access.filter(&(&1["contentKey"] == "desktop-intro"))

    updated =
      put_in(repeated, ["dataset", "contents", match, "normalizedContentDigest"], digest("new"))

    assert {:ok, changed} = Planning.build(updated)
    assert changed["conflicts"] == []

    assert [%{"contentKey" => "desktop-intro"}] =
             Enum.filter(pages(changed), &(&1["contentDecision"] == "update"))
  end

  test "B 包跳过两篇 intro 时标记受影响的 Pin，setup 仍只写一次" do
    input = package_b()

    choices = [
      {"desktop", "desktop-intro", "skip"},
      {"cloud", "cloud-intro", "skip"},
      {"desktop", "setup", "share"},
      {"cloud", "setup", "share"}
    ]

    assert {:ok, plan} = Planning.build(decisions(input, choices))
    assert plan["conflicts"] == []

    assert [%{"nodeKey" => "intro"}, %{"nodeKey" => "intro"}] =
             Enum.filter(pages(plan), & &1["pinSkipped"])

    assert [%{"contentKey" => "setup"}] =
             Enum.filter(pages(plan), &(&1["contentDecision"] == "create"))
  end

  test "跳过第一个 Pin 后其余入口的导航摘要按新顺序计算" do
    input = package_b()
    path = ["dataset", "collections", Access.at(0), "pins"]
    input = put_in(input, path, [%{"nodeKey" => "intro"}, %{"nodeKey" => "setup"}])

    choices = [
      {"desktop", "desktop-intro", "skip"},
      {"cloud", "cloud-intro", "skip"},
      {"desktop", "setup", "share"},
      {"cloud", "setup", "share"}
    ]

    assert {:ok, plan} = Planning.build(decisions(input, choices))

    assert [setup] =
             Enum.filter(
               pages(plan),
               &(&1["targetKey"] == "desktop" and &1["nodeKey"] == "setup")
             )

    facts = ["page", "setup", "more", 0, "本地安装", "setup", true, false, 0, nil]
    assert setup["navigationDigest"] == Planning.Navigation.digest(facts)
    refute setup["pinSkipped"]
  end

  test "正文保留且目录已同步时，重新预览不重复写入导航" do
    row = binding("a", "intro")
    row = %{row | "local" => state("local")}
    input = %{fixture([{"a", "intro"}]) | "bindings" => [row]}

    path = [
      "dataset",
      "collections",
      Access.at(0),
      "tabs",
      Access.at(0),
      "groups",
      Access.at(0),
      "pages",
      Access.at(0),
      "title"
    ]

    changed = put_in(input, path, "New title")
    assert {:ok, plan} = Planning.build(changed)
    assert [page] = pages(plan)
    assert page["contentDecision"] == "keepLocal"
    assert page["navigationDecision"] == "update"
    digest = page["navigationDigest"]

    updated = %{
      row
      | "base" => Map.put(row["base"], "navigationDigest", digest),
        "local" => Map.put(row["local"], "navigationDigest", digest)
    }

    proof = Map.put(page["retained"], "binding", Map.drop(updated, ["retained"]))
    persisted = %{updated | "retained" => proof}
    assert {:ok, next} = Planning.build(%{changed | "bindings" => [persisted]})
    assert next["conflicts"] == []
    assert [%{"contentDecision" => "keepLocal", "navigationDecision" => "skip"}] = pages(next)
  end

  defp package_b do
    manifest = Jason.decode!(File.read!(Path.join(@package_b, "manifest.json")))
    paths = ["manifest.json" | Enum.map(manifest["contents"] ++ manifest["assets"], & &1["path"])]
    files = Map.new(paths, &{&1, File.read!(Path.join(@package_b, &1))})
    assert {:ok, package} = NativePackage.validate(files)
    input = fixture([{"desktop", "desktop-intro"}, {"cloud", "cloud-intro"}])

    contents =
      for item <- manifest["contents"] do
        key = item["contentKey"]
        body = package.bodies[key]

        links =
          for paragraph <- body, child <- paragraph["children"] || [], child["type"] == "a" do
            ref = child["target"]

            content =
              ref["contentKey"] || package.pages[{ref["sourceCollectionKey"], ref["nodeKey"]}]

            Map.put(ref, "contentKey", content)
          end

        %{
          "contentKey" => key,
          "sourceDigest" => item["digest"],
          "normalizedContentDigest" => digest(Jason.encode!(body)),
          "links" => links,
          "assetKeys" => for(%{"assetKey" => asset} <- body, do: asset)
        }
      end

    dataset =
      Map.merge(input["dataset"], %{
        "source" => %{
          "platform" => "archive",
          "sourceKey" => manifest["sourceKey"],
          "revision" => package.manifest_digest
        },
        "collections" => manifest["collections"],
        "contents" => contents,
        "assets" => manifest["assets"]
      })

    %{input | "dataset" => dataset}
  end

  defp fixture(entries) do
    targets =
      for {key, _} <- entries do
        %{
          "targetKey" => key,
          "sourceCollectionKeys" => [key],
          "existingCollectionId" => Ecto.UUID.generate()
        }
      end

    collections =
      for {key, content} <- entries do
        page = %{
          "type" => "page",
          "title" => "Intro",
          "nodeKey" => "page",
          "contentKey" => content
        }

        group = %{"nodeKey" => "group", "title" => "Group", "pages" => [page]}
        tab = %{"nodeKey" => "tab", "title" => "Tab", "groups" => [group]}

        %{
          "sourceCollectionKey" => key,
          "title" => key,
          "slug" => key,
          "tabs" => [tab],
          "pins" => []
        }
      end

    contents =
      for key <- Enum.uniq(Enum.map(entries, &elem(&1, 1))) do
        %{
          "contentKey" => key,
          "bodyRef" => key <> ".json",
          "title" => "Intro",
          "sourceDigest" => digest(key),
          "normalizedContentDigest" => digest(key),
          "links" => [],
          "assetKeys" => []
        }
      end

    %{
      "dataset" => %{
        "schemaVersion" => 2,
        "source" => %{
          "platform" => "archive",
          "sourceKey" => "manual",
          "revision" => digest("revision")
        },
        "codecVersion" => "plate-v1",
        "parserVersion" => "native-v2",
        "collections" => collections,
        "contents" => contents,
        "assets" => [],
        "diagnostics" => []
      },
      "targets" => targets,
      "bindings" => [],
      "completedUnits" => [],
      "decisions" => []
    }
  end

  defp links(input, key, links) do
    match = Access.filter(&(&1["contentKey"] == key))
    update_in(input, ["dataset", "contents", match, "links"], fn _ -> links end)
  end

  defp decisions(input, choices) do
    rows =
      for {target, content, action} <- choices do
        %{"targetKey" => target, "contentKey" => content, "action" => action}
      end

    %{input | "decisions" => rows}
  end

  defp binding(target, content) do
    %{
      "targetKey" => target,
      "sourceCollectionKey" => target,
      "contentKey" => content,
      "nodeKey" => "page",
      "articleId" => Ecto.UUID.generate(),
      "treeNodeId" => Ecto.UUID.generate(),
      "base" => state(content),
      "local" => state(content),
      "audienceDigest" => nil,
      "retained" => nil,
      "authorized" => true
    }
  end

  defp state(content) do
    navigation = ["page", "page", "group", 0, "Intro", "intro", false, false, nil, nil]

    %{
      "normalizedContentDigest" => digest(content),
      "assetDigests" => %{},
      "navigationDigest" => Planning.Navigation.digest(navigation),
      "codecVersion" => "plate-v1",
      "contentVersionRef" => "v1"
    }
  end

  defp digest(key), do: :crypto.hash(:sha256, key) |> Base.encode16(case: :lower)
  defp pages(plan), do: Enum.filter(plan["operations"], &(&1["nodeType"] == "page"))

  defp conflicts(input) do
    assert {:ok, plan} = Planning.build(input)
    Enum.map(plan["conflicts"], & &1["code"])
  end
end
