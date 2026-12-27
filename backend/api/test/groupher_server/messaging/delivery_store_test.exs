defmodule GroupherServer.Test.Messaging.DeliveryStoreTest do
  use ExUnit.Case, async: false

  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.Repo
  alias GroupherServer.Messaging.DeliveryStore, as: Store

  setup do
    {:ok, user} =
      run(fn ->
        db_insert(:user, %{login: "msg_" <> String.slice(Ecto.UUID.generate(), 0, 8)})
      end)

    {:ok, ledger} = Agent.start_link(fn -> [] end)

    on_exit(fn ->
      run(fn ->
        Repo.transaction(fn ->
          for {table, condition} <- [
                {"email_attempt_items", "delivery_id IN"},
                {"email_deliveries", "delivery_id IN"},
                {"notice_deliveries", "id IN"}
              ] do
            sql(
              "DELETE FROM messaging.#{table} WHERE #{condition} (SELECT d.id FROM messaging.notice_deliveries d JOIN messaging.notice_facts n ON n.id=d.notice_id WHERE n.recipient_id=$1)",
              [user.id]
            )
          end

          sql("DELETE FROM messaging.notice_facts WHERE recipient_id=$1", [user.id])
          sql("DELETE FROM messaging.email_attempts WHERE account=$1", [account(user.id)])
        end)
      end)
    end)

    %{recipient: user.id, ledger: ledger, route: {user.id, 1, :private}}
  end

  test "并发分配、重排、领取和冻结只保留一个身份", ctx do
    notice = fact(ctx)
    [id] = race(fn -> Store.plan(notice, "shared", 1, ctx.route, %{weekly: 10}) end)
    assert {:ok, old} = run(fn -> Store.claim([id], "old", 10, true) end)

    assert {:ok, ^id} =
             run(fn -> Store.plan(notice, "shared", 2, ctx.route, %{immediate: 10}) end)

    assert {:error, :stale_claim} = run(fn -> freeze(ctx, old) end)
    [claim] = race(fn -> Store.claim([id], "worker", 10, true) end)
    [%{attempt: attempt}] = race(fn -> freeze(ctx, claim) end)
    assert attempt.items == [id]

    assert {:error, :frozen} =
             run(fn -> Store.plan(notice, "shared", 3, ctx.route, %{daily: 20}) end)

    assert {:ok, %{state: :unknown}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:ok, %{state: :released}} =
             run(fn ->
               Store.observe({attempt.identity, {:never_accepted, :key_permanently_closed}})
             end)

    assert {:ok, ^id} = run(fn -> Store.plan(notice, "shared", 3, ctx.route, %{daily: 20}) end)

    assert {:ok, %{state: :released}} =
             run(fn -> Store.observe({attempt.identity, {:accepted, "late"}}) end)
  end

  test "受理后丢失确认，独立连接只调用一次，原键对账结清整包", ctx do
    attempt = package(ctx, 2)
    [true] = race(fn -> invoke(ctx, attempt) end)
    assert [message] = Agent.get(ctx.ledger, & &1)
    assert message == attempt.message

    assert {:ok, %{state: :unknown, started: true}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Store.observe({attempt.identity, {:accepted, "receipt"}}) end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Store.observe({attempt.identity, :response_lost}) end)

    assert [["accepted", 2]] =
             run(fn ->
               sql(
                 "SELECT state,count(*) FROM messaging.notice_deliveries WHERE id=ANY($1) AND accepted_at IS NOT NULL GROUP BY state",
                 [attempt.items]
               ).rows
             end)
  end

  test "领取提交后资格中断，整包零调用且无法接管", ctx do
    attempt = package(ctx, 50)
    {:ok, checks} = Agent.start_link(fn -> 0 end)

    current = fn ->
      count = Agent.get_and_update(checks, &{&1, &1 + 1})
      proof = evidence(ctx, attempt)

      if count == 0 do
        proof
      else
        %{proof | continuity: Map.put(proof.continuity, hd(attempt.items), 2)}
      end
    end

    assert {:error, :reconcile_only} =
             run(fn ->
               Store.invoke(attempt.identity, current, fn _ -> flunk("unexpected") end)
             end)

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)
    assert [] == Agent.get(ctx.ledger, & &1)

    assert {:ok, %{started: true, state: :unknown}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)
  end

  test "原请求变化、领取后退出、查无记录和迟到封键", ctx do
    attempt = package(ctx, 1)
    changed = %{evidence(ctx, attempt) | message: %{attempt.message | body: "changed"}}

    assert {:error, :reconcile_only} =
             run(fn ->
               Store.invoke(attempt.identity, fn -> changed end, fn _ -> flunk("unexpected") end)
             end)

    assert catch_exit(
             run(fn ->
               Store.invoke(attempt.identity, fn -> evidence(ctx, attempt) end, fn _ ->
                 exit(:lost)
               end)
             end)
           ) == :lost

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)

    assert {:ok, %{state: :unknown, started: true}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:ok, %{state: :released}} =
             run(fn ->
               Store.observe({attempt.identity, {:never_accepted, :key_permanently_closed}})
             end)
  end

  test "未知整包不影响独立项目，错误代次拒绝对账", ctx do
    attempt = package(ctx, 2)
    other = package(ctx, 1)
    assert {:ok, true} = run(fn -> invoke(ctx, other) end)

    assert {:ok, %{state: :confirmed}} =
             run(fn -> Store.observe({other.identity, {:accepted, "ok"}}) end)

    assert {:ok, %{state: :unknown}} =
             run(fn -> Store.observe({attempt.identity, :not_found}) end)

    assert {:error, :attempt_mismatch} =
             run(fn ->
               {channel, account, key, _} = attempt.identity
               Store.observe({{channel, account, key, 2}, {:accepted, "ok"}})
             end)

    assert {:ok, %{state: :unknown, outcome: {:rate_limited, 60}}} =
             run(fn -> Store.observe({attempt.identity, {:rate_limited, 60}}) end)

    assert {:error, :reconcile_only} = run(fn -> invoke(ctx, attempt) end)
  end

  test "同窗失效和未决独立分流，冲突请求不占用原项目", ctx do
    original = package(ctx, 1)

    ids =
      for _ <- 1..3 do
        notice = fact(ctx)
        {:ok, id} = run(fn -> Store.plan(notice, "shared", 1, ctx.route, %{daily: 10}) end)
        id
      end

    [valid, invalid, waiting] = ids
    {:ok, claim} = run(fn -> Store.claim(ids, "worker", 10, true) end)
    proof = fn reasons -> %{revision: 1, continuity: 1, reasons: reasons} end

    current = fn ->
      %{
        channel_enabled: true,
        now: 10,
        proofs: %{
          valid => proof.(%{mention: :eligible}),
          invalid => proof.(%{mention: :invalid, interaction: :invalid, subscription: :invalid}),
          waiting => proof.(%{})
        }
      }
    end

    assert {:error, :stale_claim} =
             run(fn -> Store.freeze(claim, original.identity, "request", current) end)

    identity = {:email, account(ctx.recipient), String.replace(Ecto.UUID.generate(), "-", ""), 1}

    assert {:ok, %{attempt: %{items: [^valid]}, outcomes: outcomes}} =
             run(fn -> Store.freeze(claim, identity, "request", current) end)

    assert outcomes[invalid] == {:error, :invalid}
    assert outcomes[waiting] == {:error, :deferred}
    assert {:error, :not_claimable} = run(fn -> Store.claim([waiting], "worker", 10, true) end)
  end

  defp package(ctx, size) do
    ids =
      for _ <- 1..size do
        notice = fact(ctx)
        {:ok, id} = run(fn -> Store.plan(notice, "shared", 1, ctx.route, %{daily: 10}) end)
        id
      end

    {:ok, claim} = run(fn -> Store.claim(ids, "worker", 10, true) end)
    {:ok, %{attempt: attempt}} = run(fn -> freeze(ctx, claim) end)
    attempt
  end

  defp freeze(ctx, claim) do
    identity = {:email, account(ctx.recipient), String.replace(Ecto.UUID.generate(), "-", ""), 1}

    proofs =
      Map.new(claim.revisions, fn {id, revision} ->
        {id, %{revision: revision, continuity: 1, reasons: %{mention: :eligible}}}
      end)

    Store.freeze(claim, identity, "request", fn ->
      %{channel_enabled: true, now: 10, proofs: proofs}
    end)
  end

  defp invoke(ctx, attempt) do
    Store.invoke(attempt.identity, fn -> evidence(ctx, attempt) end, fn message ->
      Agent.update(ctx.ledger, &[message | &1])
      true
    end)
  end

  defp evidence(ctx, attempt) do
    %{
      owner: "worker",
      request_ref: "request",
      channel_enabled: true,
      continuous_eligibility: true,
      first_call_valid: true,
      message: attempt.message,
      continuity: attempt.continuity,
      routes: Map.new(attempt.items, &{&1, ctx.route})
    }
  end

  defp fact(ctx) do
    [[id]] =
      run(fn ->
        sql(
          """
          INSERT INTO messaging.notice_facts
            (recipient_id,scope_type,scope_ref,occurrence_type,occurrence_ref,occurred_at,inserted_at,updated_at)
          VALUES ($1,'shared',0,'publication',$2,now(),now(),now()) RETURNING id
          """,
          [ctx.recipient, Ecto.UUID.generate()]
        ).rows
      end)

    id
  end

  defp race(fun) do
    results =
      1..2
      |> Task.async_stream(fn _ -> run(fun) end, timeout: 10_000)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &match?({:error, _}, &1)) == 1
    for {:ok, value} <- results, do: value
  end

  defp account(id), do: "fixture_#{id}"
  defp run(fun), do: Sandbox.unboxed_run(Repo, fun)
  defp sql(query, params), do: Ecto.Adapters.SQL.query!(Repo, query, params)
end
