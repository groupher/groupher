defmodule GroupherServer.Test.Messaging.DeliveryRouteTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, Messaging, Repo}
  alias Accounts.Model.User
  alias Messaging.DeliveryRoute, as: Route
  alias Messaging.DeliveryStore, as: Store

  @first "route-first@example.invalid"
  @second "route-second@example.invalid"

  setup do
    :ok = Sandbox.checkout(Repo)
    {:ok, user} = db_insert(:user, %{email: @first})
    %{id: user.id, operation: Ecto.UUID.generate()}
  end

  test "独立连接变更地址与旧操作竞争，最终拒绝旧证明", ctx do
    recipient =
      Sandbox.unboxed_run(Repo, fn ->
        login = "msg_delivery_route_fixture"

        user =
          case Repo.get_by(User, login: login) do
            nil ->
              {:ok, user} = db_insert(:user, %{login: login, email: @first})
              user

            user ->
              user
          end

        assert user.email == @first
        user.id
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(
          from(p in "email_route_proofs",
            prefix: "messaging",
            where: p.recipient_id == ^recipient
          )
        )

        change(recipient, @first)
        refute proof(recipient)
      end)
    end)

    assert {:ok, _} =
             Sandbox.unboxed_run(Repo, fn ->
               Route.register(recipient, 0, @first, true, ctx.operation)
             end)

    parent = self()

    holder =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            change(recipient, @second)
            change(recipient, @first)
            send(parent, :changed)

            receive do
              :commit -> :changed
            after
              5_000 -> flunk("fixture barrier expired")
            end
          end)
        end)
      end)

    assert_receive :changed, 5_000

    replay =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          send(parent, :replaying)
          Route.register(recipient, 0, @first, true, ctx.operation)
        end)
      end)

    assert_receive :replaying, 5_000
    send(holder.pid, :commit)
    assert {:ok, :changed} = Task.await(holder)
    assert {:error, :stale_route} = Task.await(replay)
    assert {:error, :route_denied} = Sandbox.unboxed_run(Repo, fn -> read(recipient) end)
  end

  test "缺证、旧意图与地址替换均拒绝，原操作重放不推进版本", ctx do
    assert {:error, :route_denied} = read(ctx.id)
    assert {:error, :address_mismatch} = Route.register(ctx.id, 0, @second, true, ctx.operation)
    assert {:ok, version} = Route.register(ctx.id, 0, @first, true, ctx.operation)
    assert version == %{address_revision: 1, channel_generation: 1}
    assert {:ok, ^version} = Route.register(ctx.id, 0, @first, true, ctx.operation)
    assert {:error, :stale_route} = Route.register(ctx.id, 0, @first, false, ctx.operation)
    assert {:ok, ^version} = read(ctx.id)

    assert {:ok, %{channel_generation: 2}} =
             Route.register(ctx.id, 1, @first, false, Ecto.UUID.generate())

    assert {:error, :route_denied} = read(ctx.id)
    assert {:error, :stale_route} = Route.register(ctx.id, 0, @first, true, ctx.operation)

    assert {:ok, %{channel_generation: 3}} =
             Route.register(ctx.id, 2, @first, true, Ecto.UUID.generate())

    assert {:error, :stale_route} = Route.register(ctx.id, 1, @first, false, Ecto.UUID.generate())
  end

  test "绕过登记换址再换回仍失效，同值更新与回滚不消耗版本", ctx do
    change(ctx.id, @second)
    change(ctx.id, @first)
    refute proof(ctx.id)
    assert {:ok, version} = Route.register(ctx.id, 0, @first, true, ctx.operation)
    change(ctx.id, @first)
    assert {:ok, ^version} = read(ctx.id)

    assert {:error, :cancelled} =
             Repo.transaction(fn ->
               change(ctx.id, @second)
               Repo.rollback(:cancelled)
             end)

    assert {:ok, ^version} = read(ctx.id)
    change(ctx.id, @second)
    change(ctx.id, @first)
    assert %{address_revision: 3, verified_at: nil} = proof(ctx.id)
    assert {:error, :route_denied} = read(ctx.id)
    assert {:error, :stale_route} = Route.register(ctx.id, 0, @first, true, ctx.operation)

    assert {:ok, %{address_revision: 4}} =
             Route.register(ctx.id, 3, @first, true, Ecto.UUID.generate())

    change(ctx.id, nil)
    assert %{address_revision: 5, verified_at: nil} = proof(ctx.id)
    assert {:error, :route_denied} = read(ctx.id)
  end

  test "物理删除保护保持，匿名化后没有可用地址", ctx do
    assert {:ok, _} = Route.register(ctx.id, 0, @first, true, ctx.operation)

    assert_raise Ecto.ConstraintError, fn ->
      Repo.delete!(Repo.get!(User, ctx.id), mode: :savepoint)
    end

    assert {:ok, _} = read(ctx.id)
    change(ctx.id, nil)
    assert {:error, :route_denied} = read(ctx.id)
  end

  test "真实账号地址和开关不足以证明原资格，未登记邮件渠道拒绝冻结", ctx do
    assert {:ok, _} = Route.register(ctx.id, 0, @first, true, ctx.operation)
    {claim, identity, proof} = candidate(ctx.id, nil)

    assert {:error, :reconcile_only} =
             Store.freeze_verified(ctx.id, claim, identity, "request", fn -> proof end)

    assert {:error, :attempt_mismatch} = Store.proof(identity)
  end

  test "两项中一项缺少原渠道，整包回滚且原领取可以重新复核", ctx do
    assert {:ok, _} = Route.register(ctx.id, 0, @first, true, ctx.operation)
    {first, identity, proof} = candidate(ctx.id, 1)
    {second, _, missing} = candidate(ctx.id, nil)
    claim = %{first | revisions: Map.merge(first.revisions, second.revisions)}

    combined = %{
      proof
      | proofs: Map.merge(proof.proofs, missing.proofs),
        routes: Map.merge(proof.routes, missing.routes)
    }

    assert {:error, :reconcile_only} =
             Store.freeze_verified(ctx.id, claim, identity, "request", fn -> combined end)

    assert {:error, :attempt_mismatch} = Store.proof(identity)

    assert {:ok, %{attempt: attempt}} =
             Store.freeze_verified(ctx.id, first, identity, "request", fn -> proof end)

    assert attempt.items == Map.keys(first.revisions)
  end

  test "冻结证明随原归属提交，换址再换回和旧调用均拒绝，保留原键对账", ctx do
    attempt = authorized(ctx)
    proof = evidence(ctx.id, attempt)

    assert {:error, :reconcile_only} =
             Store.invoke(attempt.identity, fn -> proof end, fn _ -> flunk("unexpected") end)

    change(ctx.id, @second)
    change(ctx.id, @first)

    assert {:error, :route_denied} = Store.check_verified(ctx.id, attempt.identity, proof)

    assert {:ok, %{address_revision: 4}} =
             Route.register(ctx.id, 3, @first, true, Ecto.UUID.generate())

    assert {:error, :reconcile_only} =
             Store.invoke_verified(ctx.id, attempt.identity, fn -> proof end, fn _ ->
               flunk("unexpected")
             end)

    assert {:ok, %{state: :unknown, started: false}} =
             Store.observe({attempt.identity, :not_found})

    assert {:ok, %{state: :confirmed}} = Store.observe({attempt.identity, {:accepted, "receipt"}})
  end

  test "原提及资格终止或渠道关闭重开都不允许旧包首次调用", ctx do
    attempt = authorized(ctx)
    proof = evidence(ctx.id, attempt)

    assert {:ok, %{channel_generation: 2}} =
             Route.register(ctx.id, 1, @first, false, Ecto.UUID.generate())

    assert {:ok, %{channel_generation: 3}} =
             Route.register(ctx.id, 2, @first, true, Ecto.UUID.generate())

    assert {:error, :reconcile_only} =
             Store.invoke_verified(ctx.id, attempt.identity, fn -> proof end, fn _ ->
               flunk("unexpected")
             end)

    assert {:ok, %{state: :unknown, started: false}} = Store.proof(attempt.identity)
  end

  test "原提及撤销后不能调用，受控夹具核验通过时仅发送固定文案", ctx do
    attempt = authorized(ctx)
    proof = evidence(ctx.id, attempt)
    assert {:ok, :verified} = Store.check_verified(ctx.id, attempt.identity, proof)
    assert {:ok, message} = Store.invoke_verified(ctx.id, attempt.identity, fn -> proof end, & &1)
    assert message == attempt.message
    refute inspect(message) =~ @first

    assert {:error, :reconcile_only} =
             Store.invoke_verified(ctx.id, attempt.identity, fn -> proof end, fn _ ->
               flunk("unexpected")
             end)

    {claim, identity, current} = candidate(ctx.id, 1)

    assert {:ok, %{attempt: second}} =
             Store.freeze_verified(ctx.id, claim, identity, "request", fn -> current end)

    [id] = second.items

    notice =
      Repo.one!(
        from(d in "notice_deliveries",
          prefix: "messaging",
          where: d.id == ^id,
          select: d.notice_id
        )
      )

    assert {1, nil} =
             Repo.update_all(
               from(r in "notice_reasons", prefix: "messaging", where: r.notice_id == ^notice),
               set: [revoked_at: DateTime.utc_now(:second)]
             )

    assert {:error, :reconcile_only} =
             Store.invoke_verified(ctx.id, identity, fn -> evidence(ctx.id, second) end, fn _ ->
               flunk("unexpected")
             end)
  end

  defp authorized(ctx) do
    assert {:ok, _} = Route.register(ctx.id, 0, @first, true, ctx.operation)
    {claim, identity, proof} = candidate(ctx.id, 1)

    {:ok, %{attempt: attempt}} =
      Store.freeze_verified(ctx.id, claim, identity, "request", fn -> proof end)

    attempt
  end

  defp candidate(recipient, generation) do
    time = DateTime.utc_now(:second)

    fact = %{
      recipient_id: recipient,
      scope_type: "shared",
      scope_ref: 0,
      occurrence_type: "publication",
      occurrence_ref: Ecto.UUID.generate(),
      occurred_at: time,
      inserted_at: time,
      updated_at: time
    }

    {1, [%{id: notice}]} =
      Repo.insert_all("notice_facts", [fact], prefix: "messaging", returning: [:id])

    reason = %{
      notice_id: notice,
      type: "mention",
      instance_ref: Ecto.UUID.generate(),
      role_state: "proven",
      authorization_state: "allowed",
      email_generation: generation,
      source_revision: 1,
      inserted_at: time,
      updated_at: time
    }

    Repo.insert_all("notice_reasons", [reason], prefix: "messaging")
    route = {recipient, 1, :private}
    {:ok, id} = Store.plan(notice, "shared", 1, route, %{daily: 10})
    {:ok, claim} = Store.claim([id], "worker", 10, true)
    identity = {:email, "isolated", String.replace(Ecto.UUID.generate(), "-", ""), 1}

    proof = %{
      now: 10,
      channel_enabled: true,
      routes: %{id => route},
      proofs: %{id => %{revision: 1, continuity: 1, reasons: %{mention: :eligible}}}
    }

    {claim, identity, proof}
  end

  defp evidence(recipient, attempt) do
    %{
      owner: "worker",
      request_ref: "request",
      channel_enabled: true,
      continuous_eligibility: true,
      first_call_valid: true,
      message: attempt.message,
      continuity: attempt.continuity,
      routes: Map.new(attempt.items, &{&1, {recipient, 1, :private}})
    }
  end

  defp read(id), do: Repo.transact_result(fn -> Route.current_in_transaction(id) end)

  defp change(id, email) do
    assert {1, nil} = Repo.update_all(from(u in User, where: u.id == ^id), set: [email: email])
  end

  defp proof(id) do
    Repo.one(
      from(p in "email_route_proofs",
        prefix: "messaging",
        where: p.recipient_id == ^id,
        select: %{address_revision: p.address_revision, verified_at: p.verified_at}
      )
    )
  end
end
