defmodule GroupherServer.CMS.Import.Planning.MappingConfirmationTest do
  use ExUnit.Case, async: true

  alias GroupherServer.CMS
  alias CMS.Import.{Datasets, FlowHelpers}
  alias CMS.Import.Planning.Comparison

  @position {"desktop", "manual", "intro"}
  @action {"desktop", "intro"}

  setup do
    dataset = FlowHelpers.dataset()
    content = Map.put(hd(dataset["contents"]), "identity", "unresolved")

    base = %{
      "codecVersion" => "plate-v1",
      "sourceTitle" => content["title"],
      "normalizedContentDigest" => Datasets.digest("base"),
      "assetDigests" => %{},
      "navigationDigest" => "nav",
      "localDigest" => Datasets.digest("before")
    }

    local = %{
      "codecVersion" => dataset["codecVersion"],
      "title" => content["title"],
      "assetDigests" => base["assetDigests"],
      "navigationDigest" => base["navigationDigest"],
      "normalizedContentDigest" => Datasets.digest("local"),
      "localDigest" => Datasets.digest("after")
    }

    binding = %{
      "targetKey" => "desktop",
      "sourceCollectionKey" => "manual",
      "nodeKey" => "intro",
      "contentKey" => "intro",
      "mappingId" => 1,
      "mappingRevision" => 3,
      "authorized" => true,
      "articleId" => Ecto.UUID.generate(),
      "treeNodeId" => Ecto.UUID.generate(),
      "base" => base,
      "local" => local
    }

    facts = %{
      dataset: dataset,
      source_key: "github",
      decisions: [],
      actions: %{},
      bindings: %{@position => binding},
      contents: %{"intro" => content},
      assets: %{},
      sharing: %{shared: MapSet.new()}
    }

    node = %{
      target: "desktop",
      collection: "manual",
      key: "intro",
      content: "intro",
      kind: "page",
      parent: nil,
      index: 0,
      digest: "nav",
      order_normalized: false,
      pinned: false,
      link: nil
    }

    %{facts: facts, node: node, binding: binding}
  end

  test "确认原映射只确认身份，正文冲突仍须明确选择，撤销后恢复阻断", ctx do
    initial = compare(ctx, nil)
    assert initial["conflict"] == "unresolvedIdentity"
    assert initial["mappingConfirmation"] == true
    confirmed = compare(ctx, "confirmMapping")
    assert confirmed["conflict"] == "divergentChanges"
    assert confirmed["contentDecision"] == "conflict"
    assert confirmed["navigationDecision"] == "skip"
    assert confirmed["mappingConfirmation"] == initial["mappingConfirmation"]
    assert confirmed["decision"] == "confirmMapping"

    for {action, decision} <- [
          {"confirmMappingKeepLocal", "keepLocal"},
          {"confirmMappingUseSource", "update"}
        ] do
      operation = compare(ctx, action)
      assert operation["decision"] == action
      assert operation["contentDecision"] == decision
      assert operation["articleId"] == ctx.binding["articleId"]
      assert operation["treeNodeId"] == ctx.binding["treeNodeId"]
      assert is_nil(operation["conflict"])
    end

    assert compare(ctx, nil) == initial
    assert compare(ctx, "independentCopy")["conflict"] == "unresolvedIdentity"
  end

  test "共享提示取自授权映射，独立于冲突类型和覆盖决定", ctx do
    facts = put_in(ctx.facts, [:bindings, @position, "audienceDigest"], "private-audience")
    shared = %{ctx | facts: facts}
    assert compare(shared, "confirmMapping")["conflict"] == "divergentChanges"

    for action <- [
          nil,
          "confirmMapping",
          "confirmMappingKeepLocal",
          "confirmMappingUseSource",
          "skip"
        ] do
      operation = compare(shared, action)
      assert operation["shared"] == true
      refute Map.has_key?(operation, "audienceDigest")
      assert compare(ctx, action)["shared"] == false
    end

    denied = put_in(facts, [:bindings, @position, "authorized"], false)
    assert compare(%{ctx | facts: denied}, nil)["shared"] == false
  end

  test "确认后按三方事实跳过、更新或保留，不自动覆盖共享正文", ctx do
    for {base, local, expected} <- [
          {"intro", "intro", "skip"},
          {"base", "base", "update"},
          {"intro", "local", "keepLocal"}
        ] do
      facts =
        ctx.facts
        |> put_in(
          [:bindings, @position, "base", "normalizedContentDigest"],
          Datasets.digest(base)
        )
        |> put_in(
          [:bindings, @position, "local", "normalizedContentDigest"],
          Datasets.digest(local)
        )

      operation = compare(%{ctx | facts: facts}, "confirmMapping")
      assert operation["contentDecision"] == expected
      assert is_nil(operation["conflict"])
    end

    local = Map.put(ctx.binding["base"], "title", ctx.binding["base"]["sourceTitle"])
    facts = put_in(ctx.facts, [:bindings, @position, "local"], local)
    facts = put_in(facts, [:bindings, @position, "audienceDigest"], "shared")
    assert compare(%{ctx | facts: facts}, "confirmMapping")["conflict"] == "sharedAudience"
  end

  test "无映射、缺权、换节点、重复映射或非 GitHub 均不提供确认", ctx do
    duplicate = Map.put(ctx.binding, "nodeKey", "other")

    for facts <- [
          %{ctx.facts | bindings: %{}},
          put_in(ctx.facts, [:bindings, @position, "authorized"], false),
          put_in(ctx.facts, [:bindings, @position, "mappingRevision"], nil),
          put_in(ctx.facts, [:bindings, @position, "local"], nil),
          put_in(ctx.facts, [:bindings, @position, "base"], nil),
          put_in(ctx.facts, [:bindings, {"desktop", "manual", "other"}], duplicate),
          put_in(ctx.facts, [:dataset, "source", "platform"], "archive")
        ] do
      operation = compare(%{ctx | facts: facts}, "confirmMapping")
      refute operation["mappingConfirmation"]
      assert operation["operation"] == "conflict"
    end

    moved = %{ctx | node: %{ctx.node | key: "renamed"}}
    refute compare(moved, nil)["mappingConfirmation"]
    assert compare(moved, "confirmMapping")["operation"] == "conflict"
  end

  defp compare(ctx, action) do
    {choice, confirmations} =
      case action do
        "confirmMapping" -> {nil, MapSet.new([@action])}
        "confirmMappingKeepLocal" -> {"keepLocal", MapSet.new([@action])}
        "confirmMappingUseSource" -> {"useSource", MapSet.new([@action])}
        _ -> {action, MapSet.new()}
      end

    facts = Map.merge(ctx.facts, %{actions: %{@action => choice}, confirmations: confirmations})
    assert {:ok, [operation]} = Comparison.operations([ctx.node], facts)
    operation
  end
end
