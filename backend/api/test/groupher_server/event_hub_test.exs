defmodule GroupherServer.EventHubTest do
  use ExUnit.Case, async: true
  alias GroupherServer.EventHub
  alias EventHub.{Event, Listener, Meta, Payload, Registry}

  defmodule Facts do
    use GroupherServer.EventHub
    event(:published, required: [:article, :binding, :revision], optional: [:first])
    event(:followed, required: [:actor, :recipient, :relationship])
    event(:unfollowed, required: [:actor, :recipient, :relationship])
    event(:reacted, required: [:fact, :action, :binding])
    event(:asset_retired, required: [:asset, :provider, :storage_key])
  end

  defmodule Notices do
    use GroupherServer.EventHub, key: :notices
    listen([:followed, :unfollowed])
    @impl true
    def handle(%Event{type: :followed}, %Meta{}), do: {:ok, :completed}
    def handle(%Event{type: :unfollowed}, %Meta{}), do: {:ok, :completed}
    @impl true
    def verify_handoff(_, _), do: {:error, :missing_intent}
  end

  defmodule Stats do
    use GroupherServer.EventHub, key: :stats
    listen([:reacted])
    @impl true
    def handle_batch(items) do
      {:ok, Enum.map(items, &%{claim: &1.claim, result: {:ok, :completed}})}
    end
  end

  defmodule Search do
    use GroupherServer.EventHub, key: :search
    listen([:published])
    @impl true
    def merge_key(event), do: {:article, [event.payload.article, event.payload.binding]}
    @impl true
    def handle_batch(items) do
      {:ok, Enum.map(items, &%{claim: &1.claim, result: {:ok, {:covered, &1.claim.requested}}})}
    end
  end

  defmodule Cleanup do
    use GroupherServer.EventHub, key: :cleanup
    event(:asset_checked, required: [:asset, :provider, :storage_key])
    listen([:asset_retired, :asset_checked])
    @impl true
    def merge_key(event) do
      {:asset, [event.payload.asset, event.payload.provider, event.payload.storage_key]}
    end

    @impl true
    def handle(_target, claim), do: {:ok, {:covered, claim.requested}}
    def next(:asset_retired, true), do: {:ok, [:asset_checked]}
    def next(:asset_checked, false), do: {:ok, []}
  end

  @modules [Facts, Notices, Stats, Search, Cleanup]
  @execution [notices: :handoff, stats: :grouped, search: :runner, cleanup: :runner]
  @identity %{instance: "test", build: "fixture"}
  defp registry(modules \\ @modules, execution \\ @execution, unused \\ []) do
    Registry.assemble!(modules, execution, unused, [cleanup: :asset_checked], @identity)
  end

  test "注册快照区分四种回调组合，外部交接与本地分组分别登记" do
    result = registry()

    assert %{
             notices: %{mode: :each, work: :work_item, execution: :handoff},
             stats: %{mode: :batch, work: :work_item, execution: :grouped},
             cleanup: %{mode: :each, work: :progress, execution: :runner},
             search: %{mode: :batch, work: :progress, execution: :runner}
           } = result.listeners

    assert {:ok, %{listeners: [:search], module: Facts}} = Registry.event(result, "published", 1)
    assert {:ok, %{types: [:followed, :unfollowed]}} = Registry.listener(result, "notices")
    assert {:error, :unknown_event} = Registry.event(result, "missing", 1)
    assert {:error, :unknown_version} = Registry.event(result, :published, 2)
    assert {:error, :unknown_listener} = Registry.listener(result, "missing")

    assert {:ok, %{events: [%{type: :followed}], listeners: [%{key: :notices}]}} =
             Registry.describe(result, event: "followed", listener: "notices")

    assert {:error, :identity_mismatch} = Registry.describe(result, build: "other")
    assert {:error, :identity_mismatch} = Registry.describe(result, instance: "other")
    assert result.cycles == [asset_checked: :asset_checked]
  end

  test "只有提供持久交接复核的逐项监听器可登记为 handoff" do
    assert_raise ArgumentError, ~r/missing handoff verification/, fn ->
      registry(@modules, Keyword.put(@execution, :stats, :handoff))
    end

    assert_raise ArgumentError, ~r/invalid execution/, fn ->
      registry(@modules, Keyword.put(@execution, :search, :handoff))
    end
  end

  test "缺失、重复、未知和矛盾登记失败" do
    assert_raise ArgumentError, ~r/declaration mismatch/, fn ->
      Registry.check_declarations!(@modules, [Facts])
    end

    assert_raise ArgumentError, ~r/duplicate registration/, fn ->
      registry(@modules, @execution ++ [stats: :runner])
    end

    assert_raise ArgumentError, ~r/execution mismatch/, fn -> registry(@modules, []) end

    assert_raise ArgumentError, ~r/invalid execution/, fn ->
      registry(@modules, Keyword.put(@execution, :notices, :grouped))
    end

    assert_raise ArgumentError, ~r/unknown listener type/, fn ->
      registry([Notices], notices: :runner)
    end

    assert_raise ArgumentError, ~r/coverage/, fn -> registry([Facts], []) end

    assert_raise ArgumentError, ~r/duplicate registration/, fn ->
      registry(@modules ++ [compile("event :published, required: []")])
    end

    assert_raise ArgumentError, ~r/duplicate registration/, fn ->
      registry(
        @modules ++
          [
            compile(
              "listen [:published]\ndef handle(_, _), do: {:ok, :completed}",
              "key: :search"
            )
          ]
      )
    end

    assert_raise ArgumentError, ~r/coverage/, fn ->
      registry(@modules, @execution, published: "unused")
    end

    assert %{events: %{published: %{unused_reason: "audit"}}} =
             Registry.assemble!(
               [Facts],
               [],
               Enum.map(Facts.__event_hub__().events, &{&1.type, "audit"}),
               [],
               @identity
             )
  end

  test "新增监听器只调整装配" do
    module =
      compile("listen [:published]\ndef handle(_, _), do: {:ok, :completed}", "key: :audit")

    result = registry(@modules ++ [module], @execution ++ [audit: :runner])
    assert result.events.published.listeners == [:audit, :search]
  end

  test "声明非法组合在编译期拒绝" do
    for {options, body} <- [
          {"", ""},
          {"", "event :a, required: []\nevent :a, required: []"},
          {"", "event :a, required: [:x, :x]"},
          {"", "event :a, required: [:x], optional: [:x]"},
          {"", "event :a, required: [], optional: [:x, :x]"},
          {"", "event :a, required: [], version: 0"},
          {"", "event :a, required: [:x], identity: [], compare: [], validator: :valid?"},
          {"", "event :a, required: [:x], identity: [:y], compare: [], validator: :valid?"},
          {"", "event :a, required: [:x], identity: [:x], compare: [:x], validator: :valid?"},
          {"", "event :a, required: [:x], identity: [:x], compare: [], validator: :missing"},
          {"",
           "event :a, required: [:x], identity: [:x], compare: [], validator: :valid?\ndef valid?(_, _), do: true"},
          {"", "event :a, required: [" <> Enum.map_join(1..65, ",", &":field#{&1}") <> "]"},
          {"", "event :" <> String.duplicate("x", 129) <> ", required: []"},
          {"key: :x", "event :a, required: []"},
          {"", "listen [:a]\ndef handle(_, _), do: nil"},
          {"", "event :a, required: []\ndef verify_handoff(_, _), do: nil"},
          {"key: :x", "listen [:a]\ndef handle(_, _), do: nil\ndef verify_handoff(_), do: nil"},
          {"key: :x",
           "listen [:a]\ndef handle(_, _), do: nil\ndefp verify_handoff(_, _), do: nil"},
          {"key: :x", "listen []"},
          {"key: :x", "listen :a"},
          {"key: :x", "listen [:a, :a]"},
          {"key: :x", "listen [:a]\nlisten [:b]"},
          {"key: :x", "listen [:a]"},
          {"key: :x", "def handle(_, _), do: nil\nlisten [:a]"},
          {"key: :x", "listen [:a]\ndef handle(_), do: nil"},
          {"key: :x", "listen [:a]\ndef handle_batch(_, _), do: nil"},
          {"key: :x", "listen [:a]\ndef handle(_, _), do: nil\ndef merge_key(_, _), do: nil"},
          {"key: :x", "listen [:a]\ndef handle(_, _), do: nil\ndef handle_batch(_), do: nil"},
          {"key: :x, mode: :batch", "listen [:a]\ndef handle_batch(_), do: nil"}
        ] do
      assert_raise ArgumentError, fn -> compile(body, options) end
    end
  end

  defp compile(body, options \\ "") do
    name = "HubFixture#{System.unique_integer([:positive])}"

    [{module, _}] =
      Code.compile_string(
        "defmodule #{name} do\nuse GroupherServer.EventHub, [#{options}]\n#{body}\nend"
      )

    module
  end

  test "JSON 只恢复声明字段，拒绝额外键、错误类型、超长值与未知枚举" do
    result = registry()

    check = fn data ->
      is_integer(data.binding) and data.action in ["add", "remove"] and is_binary(data.fact) and
        byte_size(data.fact) in 1..256
    end

    payload = %{binding: 1, fact: "upvote/1", action: "add"}
    data = payload |> Jason.encode!() |> Jason.decode!()
    assert {:ok, ^payload} = Payload.decode(result, "reacted", 1, data, check)
    assert {:error, :invalid_payload} = Payload.decode(result, "reacted", 1, [], check)

    for invalid <- [fn _ -> :ok end, fn _ -> {:ok, true} end, fn _ -> raise "invalid" end] do
      assert {:error, :invalid_payload} = Payload.decode(result, "reacted", 1, data, invalid)
    end

    for invalid <- [
          Map.delete(data, "action"),
          Map.put(data, "extra", 1),
          Map.put(data, "binding", "1"),
          Map.put(data, "action", "other"),
          Map.put(data, "fact", String.duplicate("x", 257)),
          Map.put(data, "fact", %{})
        ] do
      assert {:error, :invalid_payload} = Payload.decode(result, "reacted", 1, invalid, check)
    end
  end

  test "已知派生关系报告间接环路，单向边不进入报告" do
    result =
      Registry.assemble!(
        @modules,
        @execution,
        [],
        [search: :reacted, stats: :published, stats: :followed],
        @identity
      )

    assert result.cycles == [published: :reacted, reacted: :published]
  end

  test "生产默认关闭，显式范围和话题必须满足完整依赖" do
    assert {:ok, {[], false, nil}} = Registry.release_options(%{})

    env = %{
      "EVENT_HUB_LIVE_SCOPES" => "post_subscriptions,direct_mentions,search",
      "EVENT_HUB_LIVE_TOPICS" => "true",
      "EVENT_HUB_POST_RECOVERY_SECONDS" => "600"
    }

    assert {:ok, {[:direct_mentions, :post_subscriptions, :search], true, 600}} =
             Registry.release_options(env)

    for invalid <- [
          %{"EVENT_HUB_LIVE_SCOPES" => "follow,follow"},
          %{"EVENT_HUB_LIVE_SCOPES" => "post_subscriptions"},
          %{
            "EVENT_HUB_LIVE_SCOPES" => "post_subscriptions,direct_mentions",
            "EVENT_HUB_LIVE_TOPICS" => "true"
          },
          %{"EVENT_HUB_LIVE_SCOPES" => "unknown"},
          %{"EVENT_HUB_LIVE_TOPICS" => "true"},
          %{"EVENT_HUB_LIVE_TOPICS" => "1"},
          %{"EVENT_HUB_POST_RECOVERY_SECONDS" => "20s"}
        ] do
      assert_raise ArgumentError, fn -> Registry.release_options(invalid) end
    end
  end

  test "启动和按事件读取仅访问静态装配，独立检查核对实际应用" do
    assert {:ok, :checked} = Registry.check_declarations!()
    registry = Registry.current!()
    assert registry.scopes == [:doc_import, :follow]

    assert Enum.sort(Map.keys(registry.events)) == [
             :doc_import_preview_requested,
             :doc_import_requested,
             :user_followed,
             :user_unfollowed
           ]

    assert Enum.sort(Map.keys(registry.listeners)) == [:doc_import_dispatch, :follow_notice]
    assert {:ok, ^registry} = EventHub.live_registry(:follow)
    assert {:error, :unknown_event} = Registry.event(registry(), "unknown", 1)
  end

  test "派生保留操作身份和直接父事件，同一目标无变化时停止" do
    meta = %Meta{operation_ref: "op", occurred_at: ~U[2026-01-01 00:00:00Z]}

    event = %Event{
      id: "parent",
      type: :asset_retired,
      version: 1,
      meta: meta,
      payload: %{asset: 1, provider: "store", storage_key: "key"}
    }

    derived = Meta.derived(event, ~U[2026-01-01 00:00:01Z])

    assert %{event_id: "parent", type: :asset_retired, payload_version: 1} =
             Event.callback_meta(event)

    assert %{operation_ref: "op", causation_id: "parent"} = derived
    assert {:ok, target} = Listener.target(Cleanup.merge_key(event))
    assert target == {:asset, [1, "store", "key"]}
    assert {:error, :invalid_target} = Listener.target({:asset, []})
    assert {:error, :invalid_target} = Listener.target({:asset, [nil]})
    assert {:ok, {:covered, 2}} = Cleanup.handle(target, %{requested: 2})
    assert {:ok, [:asset_checked]} = Cleanup.next(event.type, true)
    assert {:ok, []} = Cleanup.next(:asset_checked, false)
    assert {:ok, :completed} = Notices.handle(%{event | type: :followed}, meta)
    assert {:ok, :completed} = Notices.handle(%{event | type: :unfollowed}, meta)
  end
end
