defmodule GroupherServer.Test.Messaging.EmailQueueTest do
  use ExUnit.Case, async: false
  import GroupherServer.Support.Factory
  alias GroupherServer.{Messaging, Repo}
  alias Messaging.{DeliveryRoute, EmailQueue, EmailWorker, DeliveryProvider}
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.checkout(Repo)
    {:ok, user} = db_insert(:user, %{email: "worker@example.invalid"})
    {:ok, ledger} = DeliveryProvider.start_link()
    previous = Application.get_env(:groupher_server, :email_delivery)

    on_exit(fn ->
      if previous do
        Application.put_env(:groupher_server, :email_delivery, previous)
      else
        Application.delete_env(:groupher_server, :email_delivery)
      end
    end)

    config = %{
      enabled: true,
      provider: "isolated",
      credential: "local",
      account: Ecto.UUID.generate(),
      fixture_access: fn _, _, type, _ ->
        if type == "mention", do: :eligible, else: :deferred
      end,
      ledger: ledger,
      sink: self()
    }

    Application.put_env(:groupher_server, :email_delivery, config)
    %{id: user.id, email: user.email, ledger: ledger}
  end

  test "拒绝和代次中断均不能被重放追认", ctx do
    key = {:comment, Ecto.UUID.generate(), 0}

    assert {:ok, :recorded} =
             Repo.transact_result(fn -> EmailQueue.freeze_in_transaction(ctx.id, key) end)

    assert {:ok, _} = DeliveryRoute.register(ctx.id, 0, ctx.email, true, Ecto.UUID.generate())

    assert {:ok, :recorded} =
             Repo.transact_result(fn -> EmailQueue.freeze_in_transaction(ctx.id, key) end)

    assert {:ok, nil} =
             Repo.transact_result(fn -> EmailQueue.channel_in_transaction(ctx.id, key) end)

    other = {:mention, Ecto.UUID.generate(), 0}

    assert {:ok, :recorded} =
             Repo.transact_result(fn -> EmailQueue.freeze_in_transaction(ctx.id, other) end)

    assert {:ok, {1, 1}} =
             Repo.transact_result(fn -> EmailQueue.channel_in_transaction(ctx.id, other) end)

    assert {:ok, _} = DeliveryRoute.set_enabled(ctx.id, false, 1)
    assert {:ok, _} = DeliveryRoute.set_enabled(ctx.id, true, 2)

    assert {:ok, nil} =
             Repo.transact_result(fn -> EmailQueue.channel_in_transaction(ctx.id, other) end)
  end

  test "批量读取精确匹配原收件人和来源，拒绝缺证和过时代次", ctx do
    {:ok, other} = db_insert(:user, %{email: "other-email@example.invalid"})
    key = {:mention, Ecto.UUID.generate(), 12}
    missing = {:mention, Ecto.UUID.generate(), 12}
    assert {:ok, _} = DeliveryRoute.register(ctx.id, 0, ctx.email, true, Ecto.UUID.generate())
    assert {:ok, _} = DeliveryRoute.register(other.id, 0, other.email, true, Ecto.UUID.generate())

    assert {:ok, :recorded} =
             Repo.transact_result(fn -> EmailQueue.freeze_in_transaction(ctx.id, key) end)

    pairs = [{other.id, key}, {ctx.id, key}, {ctx.id, missing}, {ctx.id, key}]
    read = fn -> Repo.transact_result(fn -> EmailQueue.channels_in_transaction(pairs) end) end

    assert {:ok, %{{ctx.id, key} => {1, 1}, {other.id, key} => nil, {ctx.id, missing} => nil}} ==
             read.()

    assert {:ok, _} = DeliveryRoute.set_enabled(ctx.id, false, 1)
    assert {:ok, _} = DeliveryRoute.set_enabled(ctx.id, true, 2)

    assert {:ok, %{{ctx.id, key} => nil, {other.id, key} => nil, {ctx.id, missing} => nil}} ==
             read.()

    assert {:ok, %{}} = Repo.transact_result(fn -> EmailQueue.channels_in_transaction([]) end)

    assert {:error, :invalid_sources} =
             EmailQueue.channels_in_transaction(List.duplicate(hd(pairs), 501))
  end

  test "无展示行的多理由投递只受理一次，断连按原键对账", ctx do
    assert {:ok, _} = DeliveryRoute.register(ctx.id, 0, ctx.email, true, Ecto.UUID.generate())
    now = DateTime.utc_now(:second)

    fact = %{
      recipient_id: ctx.id,
      scope_type: "shared",
      scope_ref: 0,
      occurrence_type: "publication",
      occurrence_ref: Ecto.UUID.generate(),
      occurred_at: now,
      inserted_at: now,
      updated_at: now
    }

    {1, [%{id: notice}]} =
      Repo.insert_all("notice_facts", [fact], prefix: "messaging", returning: [:id])

    reasons =
      for type <- ["mention", "subscription"] do
        %{
          notice_id: notice,
          type: type,
          instance_ref: Ecto.UUID.generate(),
          role_state: "proven",
          authorization_state: "allowed",
          email_generation: 1,
          source_revision: 1,
          inserted_at: now,
          updated_at: now
        }
      end

    Repo.insert_all("notice_reasons", reasons, prefix: "messaging")

    for reason <- reasons do
      key = {String.to_existing_atom(reason.type), reason.instance_ref, 0}

      assert {:ok, :recorded} =
               Repo.transact_result(fn -> EmailQueue.freeze_in_transaction(ctx.id, key) end)
    end

    refresh = fn ->
      Repo.transact_result(fn -> EmailQueue.refresh_in_transaction(notice, ctx.id) end)
    end

    assert {:ok, :queued} = refresh.()
    assert {:ok, :unchanged} = refresh.()

    config = Application.fetch_env!(:groupher_server, :email_delivery)
    deferred = %{config | fixture_access: fn _, _, _, _ -> :deferred end}
    Application.put_env(:groupher_server, :email_delivery, deferred)
    assert {:ok, :skipped} = EmailWorker.run_once(ctx.id, :accept)
    assert {:ok, [{delivery, {:ok, :unchanged}}]} = EmailWorker.recover_page(ctx.id, 0, 10)
    assert {:ok, :idle} = EmailWorker.run_once(ctx.id, :accept)
    Application.put_env(:groupher_server, :email_delivery, config)
    assert {:ok, [{^delivery, {:ok, :queued}}]} = EmailWorker.recover_page(ctx.id, 0, 10)
    assert {:ok, []} = EmailWorker.recover_page(ctx.id, 0, 10)

    assert {:ok, %{state: :unknown, identity: identity}} =
             EmailWorker.run_once(ctx.id, :disconnect)

    assert {:ok, :idle} = EmailWorker.run_once(ctx.id, :accept)

    assert {:ok, [{_, {:ok, %{state: :confirmed, identity: ^identity}}}]} =
             EmailWorker.reconcile_page(0, 10)

    assert {:ok, []} = EmailWorker.reconcile_page(0, 10)
    assert {:ok, :unchanged} = refresh.()
    assert {:ok, :idle} = EmailWorker.run_once(ctx.id, :accept)
  end
end
