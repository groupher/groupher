defmodule GroupherServer.EventHubPersistTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, CMS, EventHub, Repo}
  alias Accounts.Model.User
  alias CMS.Command.Receipt.Store
  alias CMS.Model.CommandReceipt
  alias EventHub.{Meta, Payload, Registry}
  alias EventHub.Model

  defmodule Facts do
    use GroupherServer.EventHub

    event(:published,
      required: [:article, :binding, :revision, :snapshot],
      optional: [:hint],
      identity: [:article, :binding, :revision],
      compare: [:snapshot],
      validator: :publication?
    )

    event(:followed,
      required: [:actor, :recipient, :relationship],
      identity: [:relationship],
      compare: [:actor, :recipient],
      validator: :relationship?
    )

    event(:unfollowed,
      required: [:actor, :recipient, :relationship],
      identity: [:relationship],
      compare: [:actor, :recipient],
      validator: :relationship?
    )

    event(:reacted,
      required: [:fact, :action, :binding],
      identity: [:fact, :action, :binding],
      compare: [],
      validator: :reaction?,
      require_suboperation: true
    )

    event(:asset_retired,
      required: [:asset, :provider, :storage_key],
      identity: [:asset, :provider, :storage_key],
      compare: [],
      validator: :asset?
    )

    event(:declaration_only, required: [])

    event(:bounded,
      required: [:ref, :value, :note],
      identity: [:ref],
      compare: [:value, :note],
      validator: :bounded?
    )

    def bounded?(payload), do: is_binary(payload.value) and is_binary(payload.note)

    def publication?(payload) do
      text?(payload.article) and positive?(payload.binding) and positive?(payload.revision) and
        text?(payload.snapshot) and text?(Map.get(payload, :hint, "none"))
    end

    def relationship?(payload) do
      positive?(payload.actor) and positive?(payload.recipient) and text?(payload.relationship)
    end

    def reaction?(payload) do
      text?(payload.fact) and payload.action in ["add", "remove"] and positive?(payload.binding)
    end

    def asset?(payload) do
      text?(payload.asset) and payload.provider in ["r2", "local"] and text?(payload.storage_key)
    end

    defp positive?(n), do: is_integer(n) and n > 0
    defp text?(s), do: is_binary(s) and byte_size(s) in 1..128
  end

  setup do
    :ok = Sandbox.checkout(Repo)
    unused = Enum.map(Facts.__event_hub__().events, &{&1.type, "持久化夹具"})
    registry = Registry.assemble!([Facts], [], unused, [], %{instance: "test", build: "fixture"})
    meta = %Meta{operation_ref: Ecto.UUID.generate(), occurred_at: ~U[2026-01-01 23:59:59Z]}
    payload = %{article: Ecto.UUID.generate(), binding: 1, revision: 1, snapshot: "s1"}
    %{registry: registry, meta: meta, payload: payload}
  end

  test "普通事件身份仍拒绝零和空字符串", context do
    for ref <- [0, ""] do
      assert {:error, :invalid_business_key} =
               Repo.transact_result(fn ->
                 EventHub.persist(
                   context.registry,
                   :bounded,
                   1,
                   %{ref: ref, value: "value", note: "note"},
                   context.meta
                 )
               end)
    end
  end

  test "同批重放保留首次事实和输入顺序，任一异文使整批回滚", ctx do
    %{registry: registry, payload: payload, meta: meta} = ctx
    assert {:ok, first} = publish(registry, payload, meta)
    retry = %{meta | operation_ref: Ecto.UUID.generate()}
    next = %{payload | revision: 2}

    write = fn rows ->
      Repo.transact_result(fn ->
        EventHub.Persist.batch_persist(registry, :published, 1, rows)
      end)
    end

    rows = [{next, retry}, {Map.put(payload, :hint, "later"), retry}, {next, meta}]
    assert {:ok, [second, ^first, duplicate]} = write.(rows)
    assert second == duplicate
    assert second.payload == next
    assert second.meta == retry
    assert Repo.get!(Model.Event, second.id).dispatch_status == :pending

    assert [stored] =
             Repo.all(from(e in Model.Event, where: e.operation_ref == ^retry.operation_ref))

    assert stored.id == second.id

    conflict = %{payload | snapshot: "different"}
    fresh = %{payload | revision: 3}
    assert {:error, :event_conflict} = write.([{fresh, retry}, {conflict, retry}])

    assert {:error, :event_conflict} =
             write.([{fresh, retry}, {%{fresh | snapshot: "s2"}, retry}])

    assert {:error, :transaction_required} =
             EventHub.Persist.batch_persist(registry, :published, 1, rows)

    assert [^stored] =
             Repo.all(from(e in Model.Event, where: e.operation_ref == ^retry.operation_ref))
  end

  test "只有提交的新事实计入发布信号", context do
    key = :event_hub_signals
    previous = Application.fetch_env(:groupher_server, key)
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        [:groupher_server, :event_hub, :publish],
        &__MODULE__.published/4,
        self()
      )

    on_exit(fn ->
      :telemetry.detach(ref)

      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    Application.put_env(:groupher_server, key, true)

    write = fn ->
      EventHub.persist(context.registry, :published, 1, context.payload, context.meta)
    end

    assert {:error, :rollback} =
             EventHub.transact(fn ->
               assert {:ok, _} = write.()
               {:error, :rollback}
             end)

    refute_received {:published, _}

    assert {:ok, event} =
             EventHub.transact(fn ->
               assert {:ok, _} = write.()
               refute_received {:published, _}
               write.()
             end)

    assert_receive {:published, 1}
    assert {:ok, ^event} = EventHub.transact(write)

    assert {:error, :transaction_owner_required} =
             Repo.transact_result(fn -> EventHub.transact(write) end)

    refute_received {:published, _}
    Application.put_env(:groupher_server, key, false)

    assert {:ok, _} =
             EventHub.transact(fn ->
               EventHub.persist(
                 context.registry,
                 :published,
                 1,
                 %{context.payload | revision: 2},
                 context.meta
               )
             end)

    refute_received {:published, _}
  end

  def published(_, %{inserted: count}, _, owner), do: send(owner, {:published, count})

  test "拒绝事务外登记、缺失策略和非法事实", %{registry: registry, meta: meta, payload: payload} do
    assert {:error, :transaction_required} =
             EventHub.persist(registry, :published, 1, payload, meta)

    assert {:ok, :checked} =
             Repo.transact_result(fn ->
               assert {:error, :unknown_event} =
                        EventHub.persist(registry, :missing, 1, payload, meta)

               assert {:error, :unknown_version} =
                        EventHub.persist(registry, :published, 2, payload, meta)

               assert {:error, :missing_persistence_policy} =
                        EventHub.persist(registry, :declaration_only, 1, %{}, meta)

               for invalid <- [
                     Map.delete(payload, :binding),
                     Map.put(payload, :extra, true),
                     %{payload | binding: "1"},
                     %{payload | snapshot: <<0>>},
                     %{payload | snapshot: String.duplicate("x", 129)},
                     %{"article" => payload.article}
                   ] do
                 assert {:error, :invalid_payload} =
                          EventHub.persist(registry, :published, 1, invalid, meta)
               end

               for invalid <- [
                     %{meta | operation_ref: nil},
                     %{meta | causation_id: "bad"},
                     %{meta | suboperation_ref: ""},
                     %{meta | event_id: Ecto.UUID.generate()},
                     %{meta | occurred_at: ~U[2026-01-01 23:59:59.123Z]}
                   ] do
                 assert {:error, :invalid_meta} =
                          EventHub.persist(registry, :published, 1, payload, invalid)
               end

               assert {:error, :invalid_meta} =
                        EventHub.persist(
                          registry,
                          :reacted,
                          1,
                          %{fact: "1", action: "add", binding: 1},
                          meta
                        )

               {:ok, :checked}
             end)

    refute Repo.get_by(Model.Event, operation_ref: meta.operation_ref)
  end

  test "首次事实与派发意图同事务，重放保留首次身份和原始字段",
       %{registry: registry, meta: meta, payload: payload} do
    assert {:ok, first} = publish(registry, payload, meta)

    assert %{dispatch_status: :pending, attempts: 0, failure_generation: 0} =
             Repo.get!(Model.Event, first.id)

    assert first.meta == meta
    assert first.payload == payload

    retry = %{meta | operation_ref: Ecto.UUID.generate()}
    assert {:ok, ^first} = publish(registry, Map.put(payload, :hint, "later"), retry)
    refute Repo.get_by(Model.Event, operation_ref: retry.operation_ref)
    assert {:error, :event_conflict} = publish(registry, %{payload | snapshot: "s2"}, retry)

    assert {:error, :event_conflict} =
             publish(registry, payload, %{retry | occurred_at: ~U[2026-01-02 00:00:00Z]})

    assert Repo.get!(Model.Event, first.id).payload["snapshot"] == "s1"
  end

  test "UTC 秒精度保留原发生时刻，零微秒规范化，非零微秒拒绝",
       %{registry: registry, meta: meta, payload: payload} do
    {:ok, parsed, 0} = DateTime.from_iso8601("2026-01-01T23:59:59.000000Z")
    assert {:ok, first} = publish(registry, payload, %{meta | occurred_at: parsed})
    assert first.meta.occurred_at == meta.occurred_at
    assert Repo.get!(Model.Event, first.id).occurred_at == meta.occurred_at
    assert {:ok, ^first} = publish(registry, payload, meta)

    assert {:error, :invalid_meta} =
             publish(registry, payload, %{meta | occurred_at: ~U[2026-01-01 23:59:59.000001Z]})

    now = DateTime.utc_now(:second)
    assert {:ok, current} = publish(registry, %{payload | binding: 2}, %{meta | occurred_at: now})
    assert Repo.get!(Model.Event, current.id).occurred_at == now
  end

  test "写入与读回都拒绝额外字段、原始总量及转义后超限",
       %{registry: registry, meta: meta} do
    for payload <- [
          %{ref: "a", value: "b", note: "c", extra: 1},
          %{ref: "a", value: String.duplicate("b", 9_000), note: String.duplicate("c", 9_000)},
          %{ref: "a", value: String.duplicate("\"", 9_000), note: "c"}
        ] do
      assert {:error, :invalid_payload} = persist(registry, :bounded, payload, meta)
      data = Map.new(payload, fn {key, value} -> {Atom.to_string(key), value} end)

      assert {:error, :invalid_payload} =
               Payload.decode(registry, :bounded, 1, data, &Facts.bounded?/1)
    end
  end

  test "同操作多绑定、关系实例及互动子变化各自保留",
       %{registry: registry, meta: meta, payload: payload} do
    assert {:ok, first} = publish(registry, payload, meta)
    assert {:ok, second} = publish(registry, %{payload | binding: 2}, meta)
    refute first.id == second.id

    relationship = %{actor: 1, recipient: 2, relationship: Ecto.UUID.generate()}
    assert {:ok, followed} = persist(registry, :followed, relationship, meta)
    assert {:ok, removed} = persist(registry, :unfollowed, relationship, meta)

    assert {:ok, renewed} =
             persist(
               registry,
               :followed,
               %{relationship | relationship: Ecto.UUID.generate()},
               meta
             )

    assert MapSet.size(MapSet.new([followed.id, removed.id, renewed.id])) == 3

    fact = Ecto.UUID.generate()
    changes = [{fact, "add"}, {fact, "remove"}, {Ecto.UUID.generate(), "add"}]

    events =
      for {id, action} <- changes do
        payload = %{fact: id, action: action, binding: 1}
        sub = %{meta | suboperation_ref: id <> "/" <> action}
        assert {:ok, event} = persist(registry, :reacted, payload, sub)
        assert event.meta.suboperation_ref == sub.suboperation_ref
        event.id
      end

    assert MapSet.size(MapSet.new(events)) == 3

    target = %{asset: Ecto.UUID.generate(), provider: "r2", storage_key: "a:b"}

    assert {:ok, asset} =
             persist(registry, :asset_retired, target, Meta.derived(first, meta.occurred_at))

    assert asset.meta.causation_id == first.id
    assert asset.meta.operation_ref == meta.operation_ref
  end

  test "事实事务回滚撤销 Receipt、已登记事件和待派发意图",
       %{registry: registry, meta: meta, payload: payload} do
    command_id = Ecto.UUID.generate()
    login = "hub" <> String.slice(command_id, 0, 8)
    assert {:ok, first} = publish(registry, payload, meta)

    assert {:error, :event_conflict} =
             Repo.transact_result(fn ->
               user =
                 Repo.insert!(
                   User.changeset(%User{}, %{
                     login: login,
                     avatar: "https://assets.test/avatar.png"
                   })
                 )

               {:ok, :new, receipt} =
                 Store.claim(
                   Integer.to_string(user.id),
                   command_id,
                   "article.update",
                   "post",
                   payload.article
                 )

               meta = %{meta | operation_ref: receipt.operation_ref}

               {:ok, event} =
                 EventHub.persist(registry, :published, 1, %{payload | binding: 2}, meta)

               send(self(), {:inserted, event.id})
               EventHub.persist(registry, :published, 1, %{payload | snapshot: "different"}, meta)
             end)

    assert_receive {:inserted, id}
    refute Repo.get(Model.Event, id)
    refute Repo.get_by(CommandReceipt, command_id: command_id)
    refute Repo.get_by(User, login: login)
    assert Repo.get!(Model.Event, first.id).payload["snapshot"] == "s1"
  end

  test "双连接同键竞争只保留一份首次事实", %{registry: registry, meta: meta, payload: payload} do
    key = Jason.encode!([payload.article, payload.binding, payload.revision])

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(
          from(e in Model.Event, where: e.type == "published" and e.business_key == ^key)
        )
      end)
    end)

    parent = self()

    tasks =
      for operation <- [meta.operation_ref, Ecto.UUID.generate()] do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transact_result(fn ->
              send(parent, {:ready, self()})

              receive do
                :go ->
                  EventHub.persist(registry, :published, 1, payload, %{
                    meta
                    | operation_ref: operation
                  })
              after
                5_000 -> {:error, :barrier_timeout}
              end
            end)
          end)
        end)
      end

    assert_receive {:ready, first}, 5_000
    assert_receive {:ready, second}, 5_000
    send(first, :go)
    send(second, :go)
    assert [{:ok, event}, {:ok, event}] = Task.await_many(tasks, 15_000)
    assert event.payload == payload
    assert Repo.get_by!(Model.Event, type: "published", business_key: key).id == event.id
  end

  defp publish(registry, payload, meta), do: persist(registry, :published, payload, meta)

  defp persist(registry, type, payload, meta) do
    Repo.transact_result(fn -> EventHub.persist(registry, type, 1, payload, meta) end)
  end
end
