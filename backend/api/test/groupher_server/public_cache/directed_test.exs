defmodule GroupherServer.PublicCache.DirectedTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Jobs, PublicCache, Repo}
  alias EventHub.{Model, Registry}
  alias PublicCache.Model.Invalidation

  defmodule Facts do
    use GroupherServer.EventHub

    event(:community_changed,
      required: [:id, :community],
      identity: [:id],
      compare: [:community],
      validator: :valid?
    )

    def valid?(data), do: is_integer(data.id) and is_binary(data.community)
  end

  defmodule Delivery do
    use GroupherServer.EventHub, key: :purge
    listen([:community_changed])

    @impl true
    def handle(event, meta) do
      if Process.get(:skip) do
        {:ok, :completed}
      else
        case PublicCache.handoff(:community_presentation_changed, event.payload, meta.event_id) do
          {:ok, _} ->
            if owner = Process.get(:pause) do
              send(owner, :registered)

              receive do
                :continue -> {:ok, :completed}
              after
                5_000 -> {:error, {:retry, :interrupted}}
              end
            else
              {:ok, :completed}
            end

          {:error, reason} ->
            {:error, {:retry, reason}}
        end
      end
    end

    @impl true
    def verify_handoff(event, meta) do
      PublicCache.verify_handoff(:community_presentation_changed, event.payload, meta.event_id)
    end
  end

  setup do
    :ok = Sandbox.checkout(Repo)
    previous = Application.fetch_env(:groupher_server, PublicCache.Cloudflare)

    Application.put_env(:groupher_server, PublicCache.Cloudflare,
      zone_id: "fixture-zone",
      api_token: "fixture",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn ->
      case previous do
        {:ok, config} -> Application.put_env(:groupher_server, PublicCache.Cloudflare, config)
        :error -> Application.delete_env(:groupher_server, PublicCache.Cloudflare)
      end
    end)

    registry =
      Registry.assemble!([Facts, Delivery], [purge: :handoff], [], [], %{
        instance: "test",
        build: "directed"
      })

    %{registry: registry, data: %{id: System.unique_integer([:positive]), community: "home"}}
  end

  defp start_oban do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
  end

  defp source(context) do
    meta = %EventHub.Meta{
      operation_ref: Ecto.UUID.generate(),
      occurred_at: DateTime.utc_now(:second)
    }

    {:ok, fact} =
      Repo.transact_result(fn ->
        EventHub.persist(context.registry, :community_changed, 1, context.data, meta)
      end)

    assert {:ok, _} = EventHub.handoff(context.registry, fact.id, %{})
    assert %{status: :pending, partition: 0} = Repo.get_by!(Model.WorkItem, event_id: fact.id)
    fact.id
  end

  defp job(row) do
    Repo.one!(from(j in Oban.Job, where: j.args["invalidation_id"] == ^row.id))
  end

  defp sweep_through(id, cursor \\ nil) do
    assert {:ok, %{next: next}} = PublicCache.sweep_directed(cursor)
    if next && next < id, do: sweep_through(id, next)
  end

  defp consume(context), do: EventHub.consume(context.registry, :purge, 0, 1)

  test "没有持久证据不能确认，缺少 Oban 时意图与工作一同回滚", context do
    id = source(context)
    Process.put(:skip, true)
    assert {:error, :handoff_unverified} = consume(context)
    item = Repo.get_by!(Model.WorkItem, event_id: id)
    assert item.status == :claimed
    Process.delete(:skip)

    assert {:ok, [%{status: :pending, last_error_code: "wakeup_unavailable"}]} =
             EventHub.Runner.run(context.registry, :purge, [item])

    refute Repo.get_by(Invalidation, causation_id: id)
  end

  test "同源重复交接只保留原意图，改变目标或区域拒绝", context do
    start_oban()
    id = source(context)
    assert {:ok, [%{status: :completed}]} = consume(context)
    row = Repo.get_by!(Invalidation, causation_id: id)

    assert row.payload == %{
             "community" => "home",
             "zone" => "fixture-zone",
             "tags" => ["community[home]"]
           }

    assert {:ok, ^row} =
             Repo.transact_result(fn -> PublicCache.handoff(row.type, context.data, id) end)

    assert {:error, :intent_conflict} =
             Repo.transact_result(fn ->
               PublicCache.handoff(row.type, %{context.data | community: "other"}, id)
             end)

    original = job(row)
    assert original.queue == "cloudflare_purge"
    Repo.delete!(original)

    assert {:error, :handoff_unverified} =
             Repo.transact_result(fn ->
               PublicCache.verify_handoff(row.type, context.data, id)
             end)

    sweep_through(row.id)
    replacement = job(row)
    assert replacement.id != original.id
    sweep_through(row.id)
    assert job(row).id == replacement.id
    assert {:ok, []} = consume(context)
  end

  test "交接后的区域替换阻止原任务向新区域发送", context do
    start_oban()
    id = source(context)
    assert {:ok, [%{status: :completed}]} = consume(context)
    row = Repo.get_by!(Invalidation, causation_id: id)
    config = Application.fetch_env!(:groupher_server, PublicCache.Cloudflare)

    Application.put_env(
      :groupher_server,
      PublicCache.Cloudflare,
      Keyword.put(config, :zone_id, "different-zone")
    )

    assert {:error, :intent_conflict} =
             Repo.transact_result(fn ->
               PublicCache.handoff(row.type, context.data, id)
             end)

    assert {:ok, :pass} = Jobs.PublicCachePurge.perform(job(row))
    assert %{status: :dead, last_error_code: "zone_changed"} = Repo.get!(Invalidation, row.id)
    assert {:ok, []} = consume(context)
  end

  test "响应丢失冻结原尝试，重放任务和补扫均不重发", context do
    start_oban()
    id = source(context)
    assert {:ok, [%{status: :completed}]} = consume(context)
    row = Repo.get_by!(Invalidation, causation_id: id)
    job = job(row)
    Req.Test.expect(__MODULE__, fn conn -> Req.Test.transport_error(conn, :timeout) end)
    assert {:ok, :pass} = Jobs.PublicCachePurge.perform(job)

    assert %{status: :dead, attempts: 1, last_error_code: "external_unknown", locked_by: lock} =
             Repo.get!(Invalidation, row.id)

    assert is_binary(lock)
    assert {:ok, :pass} = Jobs.PublicCachePurge.perform(job)

    assert {:ok, other} =
             Repo.transact_result(fn ->
               PublicCache.handoff(row.type, context.data, Ecto.UUID.generate())
             end)

    Repo.delete!(job(other))
    sweep_through(max(row.id, other.id))
    assert job(other).queue == "cloudflare_purge"
    assert job(row).id == job.id
    assert %{status: :dead, attempts: 1, locked_by: ^lock} = Repo.get!(Invalidation, row.id)
    assert {:ok, []} = consume(context)
    assert Repo.get_by!(Model.WorkItem, event_id: id).claim_generation == 1
    Req.Test.verify!(__MODULE__)
  end

  test "过期尝试与冷却中的意图不能直接重发", context do
    start_oban()
    id = source(context)
    assert {:ok, [_]} = consume(context)
    row = Repo.get_by!(Invalidation, causation_id: id)
    job = job(row)

    Req.Test.expect(__MODULE__, fn conn ->
      conn |> Plug.Conn.put_resp_header("retry-after", "60") |> Plug.Conn.resp(429, "")
    end)

    assert {:snooze, seconds} = Jobs.PublicCachePurge.perform(job)
    assert seconds >= 60
    assert {:snooze, remaining} = Jobs.PublicCachePurge.perform(job)
    assert remaining > 0
    sweep_through(row.id)
    assert job(row).id == job.id
    assert %{status: :pending, attempts: 1} = Repo.get!(Invalidation, row.id)
    now = DateTime.utc_now(:second)

    Repo.update!(
      Ecto.Changeset.change(Repo.get!(Invalidation, row.id),
        available_at: DateTime.add(now, -300)
      )
    )

    assert {:ok, claim} = PublicCache.claim(row.id, "crashed")
    Repo.update!(Ecto.Changeset.change(claim, locked_at: DateTime.add(now, -300)))
    sweep_through(row.id)
    assert job(row).id == job.id
    assert %{status: :dead, locked_by: "crashed"} = Repo.get!(Invalidation, row.id)
    assert {:ok, :dead} = PublicCache.claim(row.id, "replacement")
    assert %{status: :dead, locked_by: "crashed", attempts: 2} = Repo.get!(Invalidation, row.id)
    Req.Test.verify!(__MODULE__)
  end

  test "交接提交前退出回滚，提交后退出仍由领域恢复", context do
    start_oban()
    id = Sandbox.unboxed_run(Repo, fn -> source(context) end)
    on_exit(fn -> cleanup(id) end)
    parent = self()

    {pid, mon} =
      spawn_monitor(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Process.put(:pause, parent)
          consume(context)
        end)
      end)

    assert_receive :registered, 3_000
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^mon, :process, ^pid, :killed}, 3_000

    Sandbox.unboxed_run(Repo, fn ->
      refute Repo.get_by(Invalidation, causation_id: id)
      item = Repo.get_by!(Model.WorkItem, event_id: id)
      assert item.status == :claimed

      Repo.update!(
        Ecto.Changeset.change(item, lease_until: DateTime.add(DateTime.utc_now(:second), -300))
      )
    end)

    {pid, mon} =
      spawn_monitor(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          {:ok, [%{status: :completed}]} = consume(context)
          send(parent, :committed)
          Process.sleep(5_000)
        end)
      end)

    assert_receive :committed, 3_000
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^mon, :process, ^pid, :killed}, 3_000

    # 进程退出的证据已提交，补扫放回沙箱，避免写入其他用例的任务。
    :ok = Sandbox.checkout(Repo)
    row = Repo.get_by!(Invalidation, causation_id: id)
    assert Repo.get_by!(Model.WorkItem, event_id: id).claim_generation == 2
    Repo.delete!(job(row))
    sweep_through(row.id)
    assert {:ok, []} = consume(context)
    Req.Test.expect(__MODULE__, fn conn -> Req.Test.json(conn, %{"success" => true}) end)
    assert {:ok, :pass} = Jobs.PublicCachePurge.perform(job(row))
    assert %{status: :delivered, attempts: 1} = Repo.get!(Invalidation, row.id)
  end

  defp cleanup(id) do
    Sandbox.unboxed_run(Repo, fn ->
      for row <- Repo.all(from(i in Invalidation, where: i.causation_id == ^id)) do
        Repo.delete_all(from(j in Oban.Job, where: j.args["invalidation_id"] == ^row.id))
        Repo.delete!(row)
      end

      Repo.delete_all(from(w in Model.WorkItem, where: w.event_id == ^id))
      Repo.delete_all(from(e in Model.Event, where: e.id == ^id))
    end)
  end
end
