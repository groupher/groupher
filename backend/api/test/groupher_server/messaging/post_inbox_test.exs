defmodule GroupherServer.Test.Messaging.PostInboxTest do
  @moduledoc "按 07 的四元组渠道结果与 08 的 Match 证据联验站内归因。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Messaging, Performance}
  alias CMS.Model.{Mentions.Receipt, PostPublication}
  alias Messaging.{NotificationRead, NotificationStore}
  alias Performance.SqlCapture

  setup do
    key = :post_publication_joint
    previous = Application.get_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:groupher_server, key)
      else
        Application.put_env(:groupher_server, key, previous)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user)

    fact = %PostPublication{
      author_id: actor.id,
      scope_ref: 19,
      selection_ref: Ecto.UUID.generate(),
      target_ref: Ecto.UUID.generate(),
      occurred_at: DateTime.utc_now(:second),
      occurrence_ref: Ecto.UUID.generate()
    }

    direct = {fact.occurrence_ref, fact.scope_ref, Ecto.UUID.generate(), owner.id}
    match = Ecto.UUID.generate()

    subscriptions = %{
      {:subscription, match} => %{
        role: :proven,
        authorized: true,
        revoked: false,
        inbox: {3, 3},
        email: nil
      }
    }

    %{fact: fact, owner: owner.id, direct: direct, match: match, subscriptions: subscriptions}
  end

  test "未知不抢发，完整证据后单行换流、阅读和逐条终止", ctx do
    assert {:error, :direct_evidence_pending} = project(ctx, :pending)
    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)

    {result, sql} =
      SqlCapture.capture("post-inbox", "joint-mention", fn ->
        project(ctx, {:enabled, {9, 9}})
      end)

    assert {:ok, :mention} = result

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({SqlCapture.counts(sql.queries), sql.elapsedUs}, label: sql.operation)
    end

    assert {:ok, [%{id: id}]} = NotificationStore.page(ctx.owner, 10, "mention")
    assert {:ok, :notification} = project(ctx, :terminated)
    assert {:ok, [%{id: ^id, unread: true}]} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, %{mention: 0, notification: 1}} = NotificationRead.summary(ctx.owner)
    assert {:ok, :notification} = project(ctx, {:enabled, {9, 9}})
    verify = fn ids -> {:ok, 1, MapSet.new(ids)} end
    assert {:ok, ref} = NotificationRead.reference(ctx.owner, id, verify)
    assert {:ok, 1} = NotificationRead.confirm(ctx.owner, ref, verify)

    event = %{
      recipient_id: ctx.owner,
      actor_id: ctx.fact.author_id,
      scope: {:binding, ctx.fact.scope_ref},
      occurred_at: ctx.fact.occurred_at,
      source: {:publication, ctx.fact.occurrence_ref, %{}},
      proof: :subscription_withdrawn
    }

    assert {:ok, :withdrawn} = NotificationStore.withdraw_subscription(event, ctx.match)
    assert {:ok, :notification} = project(ctx, :terminated)
    assert {:ok, [%{id: ^id, unread: false}]} = NotificationStore.page(ctx.owner, 10)
    assert {:ok, %{mention: 0, notification: 0}} = NotificationRead.summary(ctx.owner)
  end

  test "不接受错绑、代次断开或事务外投影", ctx do
    assert {:error, :direct_evidence_pending} =
             project(%{ctx | direct: put_elem(ctx.direct, 1, 20)}, :terminated)

    assert {:error, :direct_evidence_pending} =
             project(%{ctx | direct: put_elem(ctx.direct, 3, ctx.owner + 1)}, :terminated)

    assert {:error, :invalid_post_inbox} = project(ctx, {:enabled, {9, 10}})

    assert {:error, :invalid_post_inbox} =
             Messaging.reconcile_isolated_post_in_transaction(
               ctx.fact,
               ctx.owner,
               direct(ctx, :terminated),
               ctx.subscriptions
             )

    assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
  end

  test "空映射和漏查一个 R 都不可降级为订阅，已证空集合才允许", ctx do
    proof = direct(ctx, :terminated)
    key = {ctx.fact.occurrence_ref, ctx.fact.scope_ref, ctx.owner}
    [receipt] = Map.fetch!(proof.receipts, key)
    another = %{receipt | instance_id: Ecto.UUID.generate()}
    missing = %{proof | receipts: %{key => [receipt, another]}}

    stale = direct(ctx, {:enabled, {9, 9}})
    ended = %{stale | receipts: %{key => [%{receipt | revoked_at: ctx.fact.occurred_at}]}}

    for incomplete <- [%{}, %{proof | receipts: %{}}, %{proof | evidence: %{}}, missing, ended] do
      assert {:error, :direct_evidence_pending} = submit(ctx, incomplete)
      assert {:ok, []} = NotificationStore.page(ctx.owner, 10)
    end

    assert {:ok, :notification} = submit(ctx, %{receipts: %{key => []}, evidence: %{}})
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.owner)
  end

  defp direct(ctx, state) do
    key = {ctx.fact.occurrence_ref, ctx.fact.scope_ref, ctx.owner}

    receipt = %Receipt{
      scope_type: :binding,
      scope_ref: ctx.fact.scope_ref,
      occurrence_type: :publication,
      occurrence_ref: ctx.fact.occurrence_ref,
      source_type: :post,
      source_ref: ctx.fact.target_ref,
      selection_ref: ctx.fact.selection_ref,
      occurred_at: ctx.fact.occurred_at,
      instance_id: elem(ctx.direct, 2),
      recipient_id: ctx.owner
    }

    %{receipts: %{key => [receipt]}, evidence: %{ctx.direct => state}}
  end

  defp project(ctx, state), do: submit(ctx, direct(ctx, state))

  defp submit(ctx, proof) do
    Repo.transact_result(fn ->
      Messaging.reconcile_isolated_post_in_transaction(
        ctx.fact,
        ctx.owner,
        proof,
        ctx.subscriptions
      )
    end)
  end
end
