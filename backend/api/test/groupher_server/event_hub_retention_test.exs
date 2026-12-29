defmodule GroupherServer.EventHubRetentionTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Model, Progress, Registry, WorkItems}

  defmodule Facts do
    use GroupherServer.EventHub

    event(:changed,
      required: [:article, :binding, :revision, :snapshot],
      identity: [:article, :binding, :revision],
      compare: [:snapshot],
      validator: :valid?
    )

    def valid?(data) do
      is_binary(data.article) and is_integer(data.binding) and is_integer(data.revision) and
        is_binary(data.snapshot)
    end
  end

  defmodule Rebuild do
    use GroupherServer.EventHub, key: :rebuild
    listen([:changed])

    @impl true
    def merge_key(event), do: {:article, [event.payload.article, event.payload.binding]}

    @impl true
    def handle_batch(_), do: {:ok, []}
  end

  defmodule History do
    use GroupherServer.EventHub, key: :history
    listen([:changed])

    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  setup do
    :ok = Sandbox.checkout(Repo)

    %{
      article: Ecto.UUID.generate(),
      meta: %EventHub.Meta{
        operation_ref: Ecto.UUID.generate(),
        occurred_at: ~U[2026-01-01 23:59:59Z]
      }
    }
  end

  defp publish(context, revision, items) do
    listeners = if items == %{}, do: [Rebuild], else: [Rebuild, History]
    execution = Enum.map(listeners, &{&1.__event_hub__().listener.key, :runner})

    contract =
      Registry.assemble!([Facts | listeners], execution, [], [], %{
        instance: "test",
        build: "fixture"
      })

    data = %{
      article: context.article,
      binding: 7,
      revision: revision,
      snapshot: "revision-#{revision}"
    }

    {:ok, event} =
      Repo.transact_result(fn -> EventHub.persist(contract, :changed, 1, data, context.meta) end)

    {:ok, evidence} = EventHub.handoff(contract, event.id, items)
    assert {:ok, ^evidence} = EventHub.handoff(contract, event.id, %{})
    Repo.get!(Model.Event, event.id)
  end

  test "独立重建依赖完整目标，逐代覆盖仍须按来源交接凭据核对", context do
    first = publish(context, 1, %{})
    second = publish(context, 2, %{})
    key = Jason.encode!([:target, :article, [context.article, 7]])
    assert first.handoff["listeners"]["rebuild"] == %{"target" => key, "requested" => 1}
    assert second.handoff["listeners"]["rebuild"] == %{"target" => key, "requested" => 2}
    assert first.occurred_at == context.meta.occurred_at
    assert first.operation_ref == second.operation_ref
    assert first.id != second.id
    refute Repo.exists?(from(w in Model.WorkItem, where: w.event_id in ^[first.id, second.id]))

    target = Repo.get_by!(Model.Progress, listener_key: "rebuild", target_key: key)

    assert Jason.decode!(target.target_key) == ["target", "article", [context.article, 7]]

    assert {:ok, claim} = Progress.claim(target.id)
    assert {:ok, partial} = Progress.confirm(target.id, claim.claim_generation, 1)
    assert partial.applied == first.handoff["listeners"]["rebuild"]["requested"]
    assert partial.applied < second.handoff["listeners"]["rebuild"]["requested"]
    assert partial.oldest_pending_at == target.oldest_pending_at
    assert {:ok, next} = Progress.claim(target.id)
    assert {:ok, done} = Progress.confirm(target.id, next.claim_generation, 2)
    assert done.applied == done.requested
    assert is_nil(done.oldest_pending_at)
  end

  test "历史子项仍需来源快照，已知目标完成不代表动态范围已完成", context do
    items = %{history: [{:target, {:user, [1]}}, {:scope, {:binding, [7]}}]}
    source = publish(context, 1, items)
    known = Jason.encode!([:target, :user, [1]])
    dynamic = Jason.encode!([:scope, :binding, [7]])

    assert Enum.sort(source.handoff["listeners"]["history"]["items"]) ==
             Enum.sort([known, dynamic])

    target = Repo.get_by!(Model.WorkItem, event_id: source.id, item_key: known)
    waiting = Repo.get_by!(Model.WorkItem, event_id: source.id, item_key: dynamic)
    assert {:ok, claimed} = WorkItems.claim(target.id)
    assert {:ok, _} = WorkItems.confirm(target.id, claimed.claim_generation)
    assert {:ok, scope} = WorkItems.claim(waiting.id)

    assert {:ok, failed} =
             WorkItems.fail(scope.id, scope.claim_generation, :unavailable, :terminal)

    assert failed.failure_generation == 1
    assert failed.inserted_at == waiting.inserted_at
    assert failed.status == :failed
    assert {:error, :stale_claim} = WorkItems.confirm(scope.id, scope.claim_generation)
    assert Repo.get!(Model.Event, failed.event_id).payload["snapshot"] == "revision-1"
    assert Repo.get!(Model.Event, failed.event_id).handoff == source.handoff
    assert Repo.get!(Model.Event, failed.event_id).attempts == 1
  end
end
