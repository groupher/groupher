defmodule GroupherServer.CMS.Import.Planning.Comparison do
  @moduledoc """
  对每个导航位置独立核对基线和本地状态，正文按内容身份合并。

      来源 / Base / Local -> 导航及正文决定 -> 待写操作与保留凭据
  """
  alias GroupherServer.CMS
  alias CMS.Import.Planning.Input

  @doc "保留凭据仅在同一来源、映射、版本及共享受众下生效。"
  def operations(nodes, facts) do
    selected =
      Enum.reduce(nodes, MapSet.new(), fn node, keys ->
        case node.kind do
          "removed" ->
            keys

          "page" ->
            body = {node.target, node.content}
            keys = MapSet.put(keys, body)

            if facts.actions[body] == "skip" do
              keys
            else
              MapSet.put(keys, {node.target, node.collection, node.key})
            end

          _ ->
            MapSet.put(keys, {node.target, node.collection, node.key})
        end
      end)

    if Enum.all?(facts.decisions, fn row ->
         key = Input.decision_key(row)

         MapSet.member?(selected, key) and
           (tuple_size(key) == 2 or not is_nil(facts.bindings[key]))
       end) do
      content_bindings =
        facts.bindings
        |> Map.values()
        |> Enum.filter(& &1["articleId"])
        |> Enum.group_by(&{&1["targetKey"], &1["contentKey"]})

      {:ok, Enum.map(nodes, &compare(&1, facts, content_bindings))}
    else
      {:error, :import_input_invalid}
    end
  end

  defp compare(node, facts, content_bindings) do
    binding = facts.bindings[{node.target, node.collection, node.key}]
    content = facts.contents[node.content]
    key = {node.target, node.content}

    action = facts.actions[key]
    navigation_action = facts.actions[{node.target, node.collection, node.key}]
    choices = %{body: action, navigation: navigation_action}

    identity = identity(node, action, facts)
    previous = content_bindings[{node.target, node.content}] || []
    moved = is_nil(binding) and previous != []
    original = binding || List.first(previous)
    eligible = confirmable?(node, content, binding, previous, facts)
    confirmed = MapSet.member?(facts.confirmations, key)
    proof = evidence(node, content, original, facts)

    {body, navigation, conflict} =
      decide(node, content, original, choices, proof, facts, moved, confirmed and eligible)

    conflict =
      if length(previous) > 1 and node.kind == "page", do: "mappingConflict", else: conflict

    %{
      "targetKey" => node.target,
      "sourceCollectionKey" => node.collection,
      "nodeKey" => node.key,
      "nodeType" => node.kind,
      "parentKey" => node.parent,
      "index" => node.index,
      "contentKey" => node.content,
      "contentIdentity" => identity,
      "articleId" => original["articleId"],
      "treeNodeId" => binding["treeNodeId"],
      "navigationDigest" => node.digest,
      "orderNormalized" => node.order_normalized,
      "pinSkipped" => node.pinned and action == "skip",
      "normalizedContentDigest" => content["normalizedContentDigest"],
      "operation" => operation(body, navigation, conflict),
      "decision" => decision(if(node.content, do: action, else: navigation_action), confirmed),
      "mappingConfirmation" => eligible,
      "shared" => shared?(original),
      "comparison" => comparison(original, proof),
      "contentDecision" => decision_status(body),
      "navigationDecision" => decision_status(navigation),
      "retained" => if(is_nil(conflict), do: retained(body, navigation, proof)),
      "conflict" => conflict,
      "retainedChanges" => retained_changes(body, navigation),
      "link" => node.link
    }
  end

  # 只公开共享状态，受众摘要留在冻结事实中供提交时复核。
  defp shared?(binding) do
    binding["authorized"] == true and is_binary(binding["articleId"]) and
      is_binary(binding["audienceDigest"])
  end

  defp decision(nil, true), do: "confirmMapping"
  defp decision("keepLocal", true), do: "confirmMappingKeepLocal"
  defp decision("useSource", true), do: "confirmMappingUseSource"
  defp decision(action, _), do: action

  # 只允许确认原位置的唯一映射，不能借用其他位置的正文或未授权对象。
  defp confirmable?(node, content, binding, previous, facts) do
    base = binding["base"]
    local = binding["local"]

    node.kind == "page" and facts.dataset["source"]["platform"] == "github" and
      content["identity"] == "unresolved" and not is_nil(binding) and previous == [binding] and
      binding["authorized"] == true and binding["targetKey"] == node.target and
      binding["sourceCollectionKey"] == node.collection and binding["nodeKey"] == node.key and
      binding["contentKey"] == node.content and is_binary(binding["articleId"]) and
      is_binary(binding["treeNodeId"]) and is_integer(binding["mappingId"]) and
      is_integer(binding["mappingRevision"]) and binding["mappingRevision"] > 0 and
      is_binary(base["normalizedContentDigest"]) and is_binary(base["navigationDigest"]) and
      is_map(base["assetDigests"]) and is_map(local) and
      base["codecVersion"] == facts.dataset["codecVersion"] and
      local["codecVersion"] == facts.dataset["codecVersion"]
  end

  defp comparison(binding, source) do
    base = binding["base"]
    local = binding["local"]
    {local_body, local_assets} = local_content(base, local)

    %{
      "body" => %{
        "base" => base["normalizedContentDigest"],
        "source" => source["normalizedContentDigest"],
        "local" => local_body
      },
      "navigation" => %{
        "base" => base["navigationDigest"],
        "source" => source["navigationDigest"],
        "local" => local["navigationDigest"]
      },
      "assets" => %{
        "base" => base["assetDigests"],
        "source" => source["assetDigests"],
        "local" => local_assets
      }
    }
  end

  defp identity(%{content: nil}, _, _), do: nil

  defp identity(node, action, facts) do
    if action == "share" or MapSet.member?(facts.sharing.shared, node.content) do
      Jason.encode!([facts.source_key, node.content])
    else
      Jason.encode!([facts.source_key, node.target, node.content])
    end
  end

  defp retained(body, navigation, proof) do
    if body == "keepLocal" or navigation == "keepLocal" do
      Map.merge(proof, %{"contentDecision" => body, "navigationDecision" => navigation})
    end
  end

  defp evidence(node, content, binding, facts) do
    assets =
      for key <- content["assetKeys"] || [], into: %{} do
        {key, facts.assets[key]["digest"]}
      end

    # 原生 v2 的清单标题来自首个导航位置，只有 GitHub 清单提供独立文章标题。
    title = if facts.dataset["source"]["platform"] == "github", do: content["title"]

    %{
      "sourceTitle" => title,
      "sourceKey" => facts.source_key,
      "sourceRevision" => facts.dataset["source"]["revision"],
      "parserVersion" => facts.dataset["parserVersion"],
      "codecVersion" => facts.dataset["codecVersion"],
      "targetKey" => node.target,
      "sourceCollectionKey" => node.collection,
      "nodeKey" => node.key,
      "contentKey" => node.content,
      "sourceDigest" => content["sourceDigest"],
      "normalizedContentDigest" => content["normalizedContentDigest"],
      "navigationDigest" => node.digest,
      "assetDigests" => assets,
      "binding" => Map.drop(binding || %{}, ["retained"])
    }
  end

  defp decide(%{kind: "removed"}, _, _, _, _, _, _, _), do: {nil, "removalCandidate", nil}
  defp decide(_, _, _, %{body: "skip"}, _, _, _, _), do: {nil, "skip", nil}

  defp decide(node, content, binding, choices, proof, facts, moved, confirmed) do
    action = choices.body
    base = binding["base"]
    local = binding["local"]
    codec = facts.dataset["codecVersion"]

    cond do
      node.kind == "page" and is_nil(content) ->
        {nil, nil, "unresolvedIdentity"}

      content["identity"] == "unresolved" and not confirmed and
          (action != "independentCopy" or not is_nil(binding)) ->
        {nil, nil, "unresolvedIdentity"}

      is_nil(binding) ->
        {if(content, do: "create"), "create", nil}

      binding["contentKey"] != node.content or action == "independentCopy" ->
        {nil, nil, "mappingConflict"}

      is_nil(local) or is_nil(binding["treeNodeId"]) or (content && is_nil(binding["articleId"])) ->
        {nil, nil, "missingLocal"}

      local["unresolvedReference"] == true ->
        {nil, nil, "unresolvedReference"}

      is_nil(base) ->
        {nil, nil, "missingBase"}

      base["codecVersion"] != codec or local["codecVersion"] != codec ->
        {nil, nil, "recomputeRequired"}

      true ->
        retained = binding["retained"]
        valid = retained?(retained, proof)

        navigation =
          cond do
            moved ->
              "create"

            is_nil(choices.navigation) and valid ->
              retained_decision(retained["navigationDecision"])

            is_nil(choices.navigation) and retained["navigationDecision"] == "keepLocal" ->
              "stale"

            true ->
              compare_field(base, local, "navigationDigest", node.digest, choices.navigation)
          end

        body =
          cond do
            is_nil(content) -> nil
            is_nil(action) and valid -> retained_decision(retained["contentDecision"])
            is_nil(action) and retained["contentDecision"] == "keepLocal" -> "stale"
            true -> compare_body(base, local, proof, action)
          end

        conflict =
          cond do
            "stale" in [body, navigation] -> "retainedChanged"
            "conflict" in [body, navigation] -> "divergentChanges"
            body == "update" and shared?(binding) and action != "useSource" -> "sharedAudience"
            true -> nil
          end

        {body, navigation, conflict}
    end
  end

  defp decision_status("stale"), do: "conflict"
  defp decision_status(value), do: value

  defp retained_changes(body, navigation) do
    for {dimension, value} <- [{"content", body}, {"navigation", navigation}], value == "stale" do
      dimension
    end
  end

  defp retained_decision("keepLocal"), do: "keepLocal"
  defp retained_decision(nil), do: nil
  defp retained_decision(_), do: "skip"

  defp retained?(%{"contentDecision" => body, "navigationDecision" => nav} = retained, proof) do
    "keepLocal" in [body, nav] and
      body in [nil, "skip", "keepLocal", "advanceBaseline", "update"] and
      nav in ~w(skip keepLocal advanceBaseline update create) and
      Map.drop(retained, ["contentDecision", "navigationDecision"]) == proof
  end

  defp retained?(_, _), do: false

  # 同一份落库字节可直接复用同步基线。编辑后按正文与实际引用资源整体比较。
  defp local_content(base, local) do
    if is_binary(base["localDigest"]) and base["localDigest"] == local["localDigest"] and
         is_map(local["assetDigests"]) and local["assetDigests"] == base["assetDigests"] do
      {base["normalizedContentDigest"], base["assetDigests"]}
    else
      {local["normalizedContentDigest"], local["assetDigests"]}
    end
  end

  defp compare_body(base, local, proof, action) do
    {body, assets} = local_content(base, local)
    title = proof["sourceTitle"]
    local_title = if is_binary(title), do: local["title"]
    previous = {base["normalizedContentDigest"], base["assetDigests"], base["sourceTitle"]}
    current = {body, assets, local_title}
    source = {proof["normalizedContentDigest"], proof["assetDigests"], title}

    cond do
      not Enum.all?([previous, current, source], fn {body, assets, _title} ->
        is_binary(body) and is_map(assets)
      end) ->
        "conflict"

      source == current and source == previous ->
        "skip"

      source == current ->
        "advanceBaseline"

      action == "keepLocal" ->
        "keepLocal"

      action == "useSource" or current == previous ->
        "update"

      source == previous ->
        "keepLocal"

      true ->
        "conflict"
    end
  end

  defp compare_field(base, local, key, source, action) do
    cond do
      is_nil(base[key]) or is_nil(local[key]) or is_nil(source) -> "conflict"
      source == local[key] and source == base[key] -> "skip"
      source == local[key] -> "advanceBaseline"
      action == "keepLocal" -> "keepLocal"
      action == "useSource" or local[key] == base[key] -> "update"
      source == base[key] -> "keepLocal"
      true -> "conflict"
    end
  end

  defp operation(_, _, conflict) when not is_nil(conflict), do: "conflict"

  defp operation(body, navigation, _) do
    order = ~w(removalCandidate create update advanceBaseline keepLocal skip)
    Enum.find(order, &(&1 in [body, navigation]))
  end
end
