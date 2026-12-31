defmodule GroupherServer.EventHubWakeupTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, EventHub, Jobs, Messaging, Performance, Repo, Subs}
  alias EventHub.{Batch, Meta, Model, Publication, Registry}
  alias Performance.SqlCapture

  defmodule Facts do
    use GroupherServer.EventHub
    event(:wake_root, required: [:ref], identity: [:ref], compare: [], validator: :valid?)
    event(:wake_child, required: [:ref], identity: [:ref], compare: [], validator: :valid?)
    def valid?(payload), do: is_binary(payload.ref)
  end

  defmodule Deriver do
    use GroupherServer.EventHub, key: :wake_derive
    listen([:wake_root])

    @impl true
    def handle(event, _) do
      {:ok, _} =
        EventHub.persist(Process.get(:wake_registry), :wake_child, 1, event.payload, %{
          event.meta
          | causation_id: event.id
        })

      if Process.get(:wake_fail) == event.payload.ref do
        {:error, {:retry, :unavailable}}
      else
        {:ok, :completed}
      end
    end
  end

  defmodule GroupedDeriver do
    use GroupherServer.EventHub, key: :wake_derive
    listen([:wake_root])
    @impl true
    def handle_batch(inputs) do
      reports =
        Enum.map(inputs, fn input ->
          %{claim: input.claim, result: Deriver.handle(input.event, nil)}
        end)

      if Enum.any?(reports, &match?(%{result: {:error, _}}, &1)) do
        {:error, {:retry, :unavailable}}
      else
        {:ok, reports}
      end
    end
  end

  defmodule Terminal do
    use GroupherServer.EventHub, key: :wake_terminal
    listen([:wake_child])
    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  setup do
    :ok = Sandbox.checkout(Repo)

    previous =
      for key <- [:env, :event_hub_signals],
          into: %{},
          do: {key, Application.fetch_env(:groupher_server, key)}

    Application.put_env(:groupher_server, :env, :dev)
    Application.put_env(:groupher_server, :event_hub_signals, false)
    assert map_size(EventHub.registry!().events) > 0
    assert Oban.whereis(Oban) == nil
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})

    on_exit(fn ->
      for {key, value} <- previous do
        case value do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end
    end)

    registry = fixture(:runner)
    Process.put(:wake_registry, registry)

    %{
      registry: registry,
      ref: Ecto.UUID.generate(),
      operation: Ecto.UUID.generate(),
      occurred_at: DateTime.utc_now(:second)
    }
  end

  defp fixture(execution) do
    deriver = if execution == :grouped, do: GroupedDeriver, else: Deriver

    Registry.assemble!(
      [Facts, deriver, Terminal],
      [wake_derive: execution, wake_terminal: :runner],
      [],
      [wake_derive: :wake_child],
      %{instance: "test", build: "wake"}
    )
  end

  defp persist(ctx, type, ref) do
    EventHub.persist(ctx.registry, type, 1, %{ref: ref}, %Meta{
      operation_ref: ctx.operation,
      occurred_at: ctx.occurred_at
    })
  end

  defp wakes(ctx) do
    Repo.all(
      from(j in Oban.Job,
        where:
          j.worker == "GroupherServer.Jobs.EventHubWake" and
            j.args["operation_ref"] == ^ctx.operation
      )
    )
  end

  defp wake_until_dispatched(ctx, event) do
    until_dispatched(event, fn -> Jobs.EventHubWake.wake(ctx.registry) end)
  end

  defp dispatch_fixture(ctx) do
    events = Repo.all(from(e in Model.Event, where: e.operation_ref == ^ctx.operation))

    for event <- events do
      if Repo.get!(Model.Event, event.id).dispatch_status == :pending do
        until_dispatched(event, fn -> Batch.dispatch(ctx.registry, 100) end)
      end
    end
  end

  defp until_dispatched(event, scan) do
    now = DateTime.utc_now()

    due =
      from(e in Model.Event,
        where: e.dispatch_status == :pending and e.available_at <= ^now
      )

    pending = Repo.aggregate(due, :count)
    assert pending > 0

    # 全库补扫每轮最多处理 100 条；坏来源也可能单独占一轮。
    Enum.reduce_while(1..pending, pending, fn _, previous ->
      assert {:ok, _} = scan.()

      if Repo.get!(Model.Event, event.id).dispatch_status == :dispatched do
        {:halt, :dispatched}
      else
        remaining = Repo.aggregate(due, :count)
        assert remaining < previous
        {:cont, remaining}
      end
    end)

    assert Repo.get!(Model.Event, event.id).dispatch_status == :dispatched
  end

  defp perform_wake_chain(ctx, wake) do
    before_ids =
      Repo.all(
        from(j in Oban.Job,
          where: j.worker == "GroupherServer.Jobs.EventHubWake" and j.state == "available",
          select: j.id
        )
      )

    now = DateTime.utc_now()
    due = from(e in Model.Event, where: e.dispatch_status == :pending and e.available_at <= ^now)
    pending = Repo.aggregate(due, :count)

    # 即时任务每批最多交接 100 条；真实执行续扫，避免它吞掉后续派生提示。
    Enum.reduce_while(1..(pending + 1), {wake, pending, []}, fn _, state ->
      {current, previous, completed} = state
      assert DateTime.compare(current.scheduled_at, DateTime.utc_now()) != :gt

      executing =
        Repo.update!(
          Ecto.Changeset.change(current, state: "executing", attempted_at: DateTime.utc_now())
        )

      assert {:ok, _} = Jobs.EventHubWake.perform(executing)

      done =
        Repo.update!(
          Ecto.Changeset.change(executing, state: "completed", completed_at: DateTime.utc_now())
        )

      next =
        Repo.all(
          from(j in Oban.Job,
            where:
              j.id not in ^before_ids and
                j.worker == "GroupherServer.Jobs.EventHubWake" and j.state == "available"
          )
        )

      case next do
        [] ->
          {:halt, Enum.reverse([done | completed])}

        [continuation] ->
          assert continuation.args["operation_ref"] != ctx.operation
          remaining = Repo.aggregate(due, :count)
          assert remaining < previous
          {:cont, {continuation, remaining, [done | completed]}}
      end
    end)
    |> then(fn completed ->
      assert is_list(completed)
      completed
    end)
  end

  defp first_due_item(item) do
    assert item.status == :pending
    assert DateTime.compare(item.available_at, DateTime.utc_now()) != :gt

    oldest =
      Repo.aggregate(
        from(w in Model.WorkItem,
          where: w.listener_key == ^item.listener_key and w.partition == ^item.partition
        ),
        :min,
        :available_at
      )

    # 仅调整本夹具，真实消费仍按监听器和分区领取；不让旧工作占满 100 条。
    Repo.update!(Ecto.Changeset.change(item, available_at: DateTime.add(oldest, -1, :second)))
  end

  defp without_wakeup(run) do
    {result, sample} = SqlCapture.capture(Ecto.UUID.generate(), "event-hub.no-wakeup", run)
    refute Enum.any?(sample.queries, &(&1.source == "oban_jobs"))
    result
  end

  test "无观测时提交才提示；回滚、重放、空事务和嵌套事务不提前提示", ctx do
    write = fn -> persist(ctx, :wake_root, ctx.ref) end

    assert {:error, :abort} =
             Publication.transact(
               fn ->
                 assert {:ok, _} = write.()
                 assert wakes(ctx) == []
                 {:error, :abort}
               end,
               wake: true
             )

    assert wakes(ctx) == []

    assert {:ok, event} =
             Publication.transact(
               fn ->
                 assert {:ok, {:ok, result}} = Publication.transaction(write, wake: true)
                 assert wakes(ctx) == []
                 {:ok, result}
               end,
               wake: true
             )

    assert length(wakes(ctx)) == 1
    assert {:ok, ^event} = without_wakeup(fn -> Publication.transact(write, wake: true) end)

    assert {:ok, []} =
             without_wakeup(fn -> Publication.transact(fn -> {:ok, []} end, wake: true) end)

    assert length(wakes(ctx)) == 1

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn ->
               Publication.transaction(fn -> persist(ctx, :wake_root, Ecto.UUID.generate()) end,
                 wake: true
               )
             end)

    assert length(wakes(ctx)) == 1
  end

  test "逐项消费已提交派生事实保留提示，后续失败回滚自己的派生事实", ctx do
    refs = [ctx.ref, Ecto.UUID.generate()]
    for ref <- refs, do: Repo.transact_result(fn -> persist(ctx, :wake_root, ref) end)
    dispatch_fixture(ctx)

    assert {:ok, rows} = EventHub.WorkItems.claim_batch("wake_derive", 0, 100)
    [first, second] = rows
    second_event = Repo.get!(Model.Event, second.event_id)
    Process.put(:wake_fail, second_event.payload["ref"])
    assert {:ok, _} = EventHub.Runner.run(ctx.registry, :wake_derive, [first, second])
    assert length(wakes(ctx)) == 1

    assert Repo.aggregate(
             from(e in Model.Event, where: e.type == "wake_child" and e.payload["ref"] in ^refs),
             :count
           ) == 1
  end

  test "grouped 提交派生事实只提示一次，空消费不查询任务或创建后继", ctx do
    registry = fixture(:grouped)
    Process.put(:wake_registry, registry)
    ctx = %{ctx | registry: registry}
    assert {:ok, _} = Repo.transact_result(fn -> persist(ctx, :wake_root, ctx.ref) end)
    dispatch_fixture(ctx)
    assert {:ok, [_]} = EventHub.consume(registry, :wake_derive, 0, 100)
    assert length(wakes(ctx)) == 1

    {_result, sample} =
      SqlCapture.capture(Ecto.UUID.generate(), "event-hub.empty-wakeup", fn ->
        assert {:ok, []} = EventHub.consume(registry, :wake_derive, 0, 100)
      end)

    refute Enum.any?(sample.queries, fn query -> query.source == "oban_jobs" end)
    assert length(wakes(ctx)) == 1
  end

  test "grouped 回滚的派生事实不提示，失败处置也不泄漏新增计数", ctx do
    registry = fixture(:grouped)
    Process.put(:wake_registry, registry)
    Process.put(:wake_fail, ctx.ref)
    ctx = %{ctx | registry: registry}
    assert {:ok, _} = Repo.transact_result(fn -> persist(ctx, :wake_root, ctx.ref) end)
    dispatch_fixture(ctx)
    assert {:ok, [%{status: :pending}]} = EventHub.consume(registry, :wake_derive, 0, 100)
    assert wakes(ctx) == []
    refute Repo.get_by(Model.Event, type: "wake_child", operation_ref: ctx.operation)
    assert {:ok, []} = Publication.transact(fn -> {:ok, []} end, wake: true)
    assert wakes(ctx) == []
  end

  test "私有 Ticket 首次与资源 matched 均即时提示；内部更新、回滚和重放不增发", _ctx do
    scopes = Application.fetch_env!(:groupher_server, :event_hub_live_scopes)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [
      :direct_mentions,
      :post_subscriptions
    ])

    EventHub.install_registry!()

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()
    end)

    refute match?({:ok, _}, EventHub.live_registry(:ticket_notice))
    before = Repo.all(from(j in Oban.Job, select: j.id))
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, site} = mock_community(owner)

    assert {:ok, _} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), %{
               action: :private,
               member_id: 0,
               user_id: 0,
               boundary: 0
             })

    assert {:ok, _} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), %{
               action: :grant,
               member_id: 0,
               user_id: reader.id,
               boundary: 1
             })

    attrs =
      mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})
      |> Map.delete(:body)
      |> Map.put(:body_bag, mock_body_bag(mock_rich_text("Ticket source")))

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    assert {:ok, draft} =
             CMS.Tickets.create_from_post(
               site,
               post.id,
               %{title: "Wake Ticket", digest: "Progress"},
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, current} = CMS.Tickets.internal_ticket(site, draft.id, owner)
    preview = CMS.Tickets.Publication.preview_anchor(site, current.id)

    assert {:ok, _} =
             CMS.Tickets.publish(
               site,
               current.id,
               "Reviewed",
               current.working_copy_revision,
               current.lifecycle_version,
               current.workflow_version,
               owner,
               Ecto.UUID.generate(),
               preview
             )

    article = %CMS.Model.Article{id: draft.id, thread: :ticket, community: site}
    assert {:ok, %{scope_ref: scope}} = Subs.post_choice(article, reader, :ticket_activity)

    assert {:ok, _} =
             Subs.update_post(article, reader, Ecto.UUID.generate(), %{
               action: :select,
               option: :ticket_activity,
               scope_ref: scope,
               subscription_id: 0,
               revision: 0
             })

    # 仅完成本夹具准备期间新登记的提示，留下其事实供下一次真实补扫。
    Repo.update_all(
      from(j in Oban.Job,
        where:
          j.id not in ^before and
            j.worker == "GroupherServer.Jobs.EventHubWake"
      ),
      set: [state: "completed", completed_at: DateTime.utc_now()]
    )

    assert {:ok, current} = CMS.Tickets.internal_ticket(site, draft.id, owner)
    command = Ecto.UUID.generate()

    run = fn visibility ->
      CMS.Tickets.add_update(
        site,
        draft.id,
        "Progress",
        visibility,
        nil,
        current.lifecycle_version,
        current.workflow_version,
        owner,
        command
      )
    end

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} = run.(:public)
               {:error, :abort}
             end)

    refute Repo.get_by(CMS.Model.CommandReceipt, command_id: command)
    assert {:ok, _} = run.(:public)
    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref
    ctx = %{operation: operation}
    [wake] = wakes(ctx)
    assert {:ok, _} = without_wakeup(fn -> run.(:public) end)
    assert [^wake] = wakes(ctx)

    source = Repo.get_by!(Model.Event, type: "subs_ticket_scan", operation_ref: operation)
    assert DateTime.compare(source.available_at, DateTime.utc_now()) != :gt

    assert {:ok, runtime} =
             EventHub.source_event(EventHub.registry!(), source.id, :subs_ticket_scan, 1)

    assert {:ok, earlier_ids} =
             Repo.transact_result(fn ->
               ids =
                 Enum.map(1..101, fn _ ->
                   assert {:ok, prior} =
                            EventHub.persist(
                              EventHub.registry!(),
                              :subs_ticket_scan,
                              1,
                              %{runtime.payload | origin_ref: Ecto.UUID.generate()},
                              %{runtime.meta | operation_ref: Ecto.UUID.generate()}
                            )

                   prior.id
                 end)

               {:ok, ids}
             end)

    Repo.update_all(
      from(e in Model.Event, where: e.id in ^earlier_ids),
      set: [available_at: DateTime.add(source.available_at, -3600, :second)]
    )

    [first | continuations] = perform_wake_chain(ctx, wake)
    assert first.id == wake.id
    assert continuations != []
    assert Enum.all?(continuations, &(&1.state == "completed"))
    assert Repo.get!(Model.Event, source.id).dispatch_status == :dispatched
    assert [^first] = wakes(ctx)

    assert Repo.aggregate(
             from(e in Model.Event,
               where: e.id in ^earlier_ids and e.dispatch_status == :dispatched
             ),
             :count
           ) == 101

    item =
      Repo.get_by!(Model.WorkItem, event_id: source.id, listener_key: "isolated_subs_resource")

    first_due_item(item)

    assert {:ok, [_ | _]} =
             EventHub.consume(EventHub.registry!(), :isolated_subs_resource, item.partition, 100)

    assert Repo.get!(Model.WorkItem, item.id).status == :completed

    derived =
      Repo.get_by!(Model.Event, type: "subs_post_resource_matched", operation_ref: operation)

    assert derived.dispatch_status == :pending
    assert [next] = Enum.filter(wakes(ctx), &(&1.state == "available"))
    assert next.args["operation_ref"] == operation
    assert DateTime.compare(derived.available_at, DateTime.utc_now()) != :gt
    perform_wake_chain(ctx, next)
    assert Repo.get!(Model.Event, derived.id).dispatch_status == :dispatched

    delivery =
      Repo.get_by!(Model.WorkItem, event_id: derived.id, listener_key: "isolated_subs_resource")

    first_due_item(delivery)

    assert {:ok, [_ | _]} =
             EventHub.consume(EventHub.registry!(), :isolated_subs_resource, item.partition, 100)

    assert Repo.get!(Model.WorkItem, delivery.id).status == :completed

    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(reader.id, :notification, 10, nil)
    # 内部进展不登记订阅来源，因此也不得产生空提示。
    assert {:ok, latest} = CMS.Tickets.internal_ticket(site, draft.id, owner)
    internal = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Tickets.add_update(
               site,
               draft.id,
               "Internal",
               :internal,
               nil,
               nil,
               latest.workflow_version,
               owner,
               internal
             )

    internal_operation =
      Repo.get_by!(CMS.Model.CommandReceipt, command_id: internal).operation_ref

    assert wakes(%{operation: internal_operation}) == []
  end

  test "关闭装配时不提示，重新启用后分钟补扫仍可交接持久来源", ctx do
    scopes = Application.fetch_env!(:groupher_server, :event_hub_live_scopes)
    Application.put_env(:groupher_server, :event_hub_live_scopes, [])
    EventHub.install_registry!()

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()
    end)

    assert {:ok, event} =
             Publication.transact(fn -> persist(ctx, :wake_root, ctx.ref) end, wake: true)

    assert wakes(ctx) == []
    assert Repo.get!(Model.Event, event.id).dispatch_status == :pending
    Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
    EventHub.install_registry!()
    wake_until_dispatched(ctx, event)
  end

  test "关停队列提示仍保留持久来源供分钟补扫", ctx do
    assert {:ok, earlier_ids} =
             Repo.transact_result(fn ->
               ids =
                 Enum.map(1..101, fn _ ->
                   assert {:ok, prior} = persist(ctx, :wake_root, Ecto.UUID.generate())
                   prior.id
                 end)

               {:ok, ids}
             end)

    Repo.update_all(
      from(e in Model.Event, where: e.id in ^earlier_ids),
      set: [available_at: DateTime.add(ctx.occurred_at, -3600, :second)]
    )

    Application.put_env(:groupher_server, :env, :seed_prod)

    assert {:ok, event} =
             Publication.transact(fn -> persist(ctx, :wake_root, ctx.ref) end, wake: true)

    assert wakes(ctx) == []
    Application.put_env(:groupher_server, :env, :dev)
    wake_until_dispatched(ctx, event)

    configured =
      Jobs.event_hub_options(ctx.registry, Application.fetch_env!(:groupher_server, Oban))

    assert {"* * * * *", Jobs.EventHubWake} in configured[:plugins][Oban.Plugins.Cron][:crontab]
  end
end
