defmodule GroupherServer.Test.CMS.Interactions.InteractionWorkTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{Analysis, CMS, EventHub, Performance, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Outbox.{InteractionDispatcher, InteractionQueue, InteractionWork}
  alias Performance.SqlCapture

  setup do
    scopes = Application.get_env(:groupher_server, :event_hub_live_scopes, [])

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:interaction])
    EventHub.install_registry!()
    :ok
  end

  setup tags do
    if tags[:other_interactions] do
      {_, other, _, actor} = mock_article(:post)
      assert {:ok, _} = CMS.Interactions.upvote(other, actor, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.undo_upvote(other, actor, Ecto.UUID.generate())
    end

    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())

    events = Repo.all(from(e in InteractionEvent, where: e.article_ref == ^article.id and e.type == :upvote))
    assert Enum.sort(Enum.map(events, & &1.action)) == [:add, :remove]
    event_ids = Enum.map(events, & &1.id)
    dispatch_fixture(event_ids)

    todos = Repo.all(from(t in ConsumerTodo, where: t.event_id in ^event_ids and t.consumer == "analysis"))
    assert Enum.sort(Enum.map(todos, & &1.event_id)) == Enum.sort(event_ids)
    assert Enum.all?(todos, &(&1.target_ref == article.id and &1.status == :pending))
    %{article: article, event_ids: event_ids}
  end

  @tag :other_interactions
  test "正式 Analysis 领取只交付一次，重复派发和消费不增加原动作", %{article: article, event_ids: event_ids} do
    alias Analysis.Model.{InteractionAction, InteractionHour}
    consume_analysis_fixture(event_ids)
    assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)
    assert {:ok, _} = InteractionDispatcher.dispatch()

    assert 2 ==
             Repo.aggregate(
               from(t in ConsumerTodo,
                 where:
                   t.event_id in ^event_ids and
                     t.consumer == "analysis" and t.status == :done
               ),
               :count
             )

    assert 2 ==
             Repo.aggregate(
               from(a in InteractionAction, where: a.article_id == ^article.id),
               :count
             )

    assert %{adds: 1, removes: 1, net: 0} = Repo.get_by!(InteractionHour, article_id: article.id)
  end

  test "领取身份、结果与代次严格一一对应，拒绝混入迟到、缺失或重复结果", %{event_ids: event_ids} do
    assert [first, second] = claims = fixture_claims("analysis", event_ids)
    assert {:error, :transaction_required} = InteractionWork.confirm(claims, [])
    ok = %{claim: first.claim, result: {:ok, :completed}}
    other = %{claim: second.claim, result: {:ok, :completed}}
    late = %{other | claim: %{other.claim | generation: other.claim.generation + 1}}

    for reports <- [[ok], [ok, ok], [ok, late], [ok, %{other | result: {:ok, {:covered, 1}}}]] do
      assert {:error, _} =
               Repo.transact_result(fn -> InteractionWork.confirm(claims, reports) end)

      assert Enum.all?(claims, &(Repo.get!(ConsumerTodo, &1.row.id).status == :claimed))
    end

    assert {:error, :forced} =
             Repo.transact_result(fn ->
               assert {:ok, 2} = InteractionWork.confirm(claims, [other, ok])
               {:error, :forced}
             end)

    assert {:ok, 2} = Repo.transact_result(fn -> InteractionWork.confirm(claims, [other, ok]) end)

    assert {:error, :stale_interaction_claim} =
             Repo.transact_result(fn -> InteractionWork.confirm(claims, [other, ok]) end)
  end

  test "失效后同代次不能再确认，重新领取不丢失原来源", %{event_ids: event_ids} do
    assert [first | _] = fixture_claims("ticket", event_ids)

    Repo.update_all(from(t in ConsumerTodo, where: t.id == ^first.row.id),
      set: [lease_until: DateTime.add(DateTime.utc_now(:second), -1, :second)]
    )

    assert {:ok, _} = InteractionWork.recover(:todo, "ticket", 500)
    assert %{status: :pending, lease_until: nil} = Repo.get!(ConsumerTodo, first.row.id)
    assert [next] = fixture_claims("ticket", [first.row.event_id])

    assert next.claim.identity == first.claim.identity and
             next.claim.generation > first.claim.generation

    report = %{claim: first.claim, result: {:ok, :completed}}

    assert {:error, :stale_interaction_claim} =
             Repo.transact_result(fn -> InteractionWork.confirm([first], [report]) end)

    assert Repo.get!(ConsumerTodo, next.row.id).status == :claimed
  end

  test "合并请求新增后仅能确认捕获上限，后来请求保留最早等待", %{article: article} do
    original = Repo.get_by!(ConsumerProgress, target_ref: article.id, consumer: "preview")
    progress = Repo.update!(Ecto.Changeset.change(original, consumer: "cache"))
    assert {:ok, claims} = InteractionWork.claim(:progress, "cache", 25)
    assert claim = Enum.find(claims, &(&1.row.id == progress.id))
    assert claim.claim.requested == 1
    Repo.update_all(from(p in ConsumerProgress, where: p.id == ^progress.id), inc: [requested: 1])
    report = %{claim: claim.claim, result: {:ok, {:covered, 2}}}

    assert {:error, :invalid_coverage} =
             Repo.transact_result(fn -> InteractionWork.confirm([claim], [report]) end)

    report = %{report | result: {:ok, {:covered, 1}}}

    assert {:ok, :confirmed} =
             Repo.transact_result(fn -> InteractionWork.confirm([claim], [report]) end)

    assert %{requested: 2, applied: 1, status: :pending, oldest_pending_at: age} =
             Repo.get!(ConsumerProgress, progress.id)

    assert age == original.oldest_pending_at
  end

  test "批量 SQL 窗口保持集合领取和集合确认", %{event_ids: event_ids} do
    {{:ok, issued_claims}, issued} =
      SqlCapture.capture(Ecto.UUID.generate(), "interaction_claim", fn ->
        InteractionWork.claim(:todo, "analysis", 500)
      end)

    claims = match_fixture_claims(issued_claims, event_ids)
    assert length(claims) == 2
    reports = Enum.map(claims, &%{claim: &1.claim, result: {:ok, :completed}})

    {{:ok, 2}, confirmed} =
      SqlCapture.capture(Ecto.UUID.generate(), "interaction_confirm", fn ->
        Repo.transact_result(fn -> InteractionWork.confirm(claims, reports) end)
      end)

    for row <- [issued, confirmed],
        do: assert(row.status == "collected" and row.unattributed == 0)

    assert length(issued.queries) == 1
    assert Enum.count(confirmed.queries, &(&1.source == "interaction_todos")) == 2
    assert {:error, :invalid_interaction_role} = InteractionWork.claim(:todo, "analysis", 501)
    assert {:error, :invalid_interaction_role} = InteractionWork.claim(:progress, "cache", 26)
  end

  test "过期失败需要授权，清理默认关闭且不得清理未交付来源", %{event_ids: event_ids} do
    assert [claim | _] = fixture_claims("analysis", event_ids)
    Repo.update_all(from(t in ConsumerTodo, where: t.id == ^claim.row.id), set: [attempts: 7])
    assert {:ok, :failed} = InteractionQueue.fail(claim.row, :injected)
    failed = Repo.get!(ConsumerTodo, claim.row.id)
    {:ok, user} = db_insert(:user)

    assert {:error, :permission_denied} =
             InteractionWork.retry(:todo, failed.id, failed.generation, user, "test")

    Repo.insert!(
      GroupherServer.Passport.Model.GlobalPassport.changeset(
        %GroupherServer.Passport.Model.GlobalPassport{},
        %{user_id: user.id, is_root: true}
      )
    )

    assert {:ok, %{outcome: :requeued, retry: retry}} =
             InteractionWork.retry(:todo, failed.id, failed.generation, user, "test")

    assert {:ok, %{outcome: :already_retried, retry: ^retry}} =
             InteractionWork.retry(:todo, failed.id, failed.generation, user, "test")

    assert {:ok, _} = InteractionWork.prune(DateTime.utc_now(:second), 1)
    assert Repo.get!(InteractionEvent, failed.event_id)
  end

  defp dispatch_fixture(event_ids) do
    pending =
      from(e in InteractionEvent, where: e.id in ^event_ids and e.wakeup_pending)

    for _ <- 1..3, Repo.exists?(pending) do
      assert {:ok, _} = InteractionDispatcher.dispatch()
    end

    refute Repo.exists?(pending)
  end

  defp consume_analysis_fixture(event_ids) do
    unfinished =
      from(t in ConsumerTodo,
        where: t.event_id in ^event_ids and t.consumer == "analysis" and t.status != :done
      )

    for _ <- 1..3, Repo.exists?(unfinished) do
      assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)
    end

    refute Repo.exists?(unfinished)
  end

  defp fixture_claims(consumer, event_ids) do
    assert {:ok, claimed} = InteractionWork.claim(:todo, consumer, 500)
    match_fixture_claims(claimed, event_ids)
  end

  defp match_fixture_claims(claimed, event_ids) do
    rows = Enum.filter(claimed, &(&1.row.event_id in event_ids))
    assert Enum.sort(Enum.map(rows, & &1.row.event_id)) == Enum.sort(event_ids)
    rows
  end

end
