Code.require_file("../../../../support/subs_resource_scan.exs", __DIR__)

defmodule GroupherServer.Test.Subs.ResourceScanTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{EventHub, Repo, Test}
  alias EventHub.Model.{Event, WorkItem}
  alias EventHub.{Runner, WorkItems}
  alias Test.Subs.ResourceScan

  test "完整游标跨页保留同条件多目标、空范围及代次，重领不重交接" do
    registry = ResourceScan.registry!()
    scan = Ecto.UUID.generate()
    time = DateTime.utc_now(:second)
    first = Ecto.UUID.generate()
    second = Ecto.UUID.generate()

    keys = [
      [1, 1, "doc", first, nil],
      [1, 1, "doc", first, 1],
      [1, 1, "doc", first, 2],
      [1, 1, "doc", second, nil],
      [1, 1, "post", first, 1],
      [1, 2, "post", first, 1],
      [2, 1, "post", second, 1]
    ]

    assert {:ok, root} = ResourceScan.start(keys, scan, time)
    assert {:ok, ^root} = ResourceScan.start(Enum.reverse(keys), scan, time)
    assert {:error, :event_conflict} = ResourceScan.start(tl(keys), scan, time)
    original = claim(registry, root)

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, :completed} = ResourceScan.handle(root, nil)
               assert length(events(scan, "isolated_resource_item")) == 2
               {:error, :abort}
             end)

    assert events(scan, "isolated_resource_item") == []
    assert length(events(scan, "isolated_resource_page")) == 1

    Repo.update!(Ecto.Changeset.change(original, lease_until: DateTime.add(time, -1)))

    assert {:ok, replacement} = WorkItems.claim(original.id)
    assert replacement.claim_generation == original.claim_generation + 1
    assert {:error, :stale_claim} = run(registry, original)
    assert {:ok, _} = run(registry, replacement)

    for count <- [4, 6, 7] do
      pages = events(scan, "isolated_resource_page")
      page = Enum.find(pages, &(&1.dispatch_status == :pending))
      assert {:ok, _} = run(registry, claim(registry, page))
      assert length(events(scan, "isolated_resource_item")) == count
    end

    pages = events(scan, "isolated_resource_page")
    assert length(pages) == 4
    assert Enum.all?(pages, &(&1.dispatch_status == :dispatched))
    assert Enum.all?(pages, &(work(&1).status == :completed))

    items = events(scan, "isolated_resource_item")
    assert Enum.all?(items, &(&1.dispatch_status == :pending))
    assert Enum.sort(Enum.map(items, &Jason.decode!(&1.payload["key"]))) == Enum.sort(keys)

    for item <- Enum.sort_by(items, &Jason.decode!(&1.payload["key"]), :desc) do
      assert {:ok, _} = run(registry, claim(registry, item))
      assert work(item).status == :completed
    end
  end

  defp events(scan, type) do
    Repo.all(from(e in Event, where: e.operation_ref == ^scan and e.type == ^type))
  end

  defp claim(registry, event) do
    assert {:ok, handoff} = EventHub.handoff(registry, event.id, %{})
    assert {:ok, ^handoff} = EventHub.handoff(registry, event.id, %{})
    assert {:ok, claim} = WorkItems.claim(work(event).id)
    claim
  end

  defp work(event) do
    Repo.get_by!(WorkItem, event_id: event.id, listener_key: "isolated_resource_scan")
  end

  defp run(registry, claim), do: Runner.run(registry, :isolated_resource_scan, [claim])
end
