defmodule GroupherServer.Test.Monitor.LogsLifecycleRound3Test do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{CMS, Monitor}
  alias Monitor.Findings
  alias Monitor.Findings.Model.Finding
  alias CMS.Model.CommandReceipt

  test "已恢复A经过不足窗口不能在新B发布时复活，B确认后应恢复" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    scope = {:community, community.id}
    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -31, :day)
    a = receipt(old, DateTime.add(old, 1200), DateTime.add(now, -1))
    {:ok, event_a} = log(community.id, old, a)

    Repo.update_all(from(e in Monitor.Logs.Model.Event, where: e.event_id == ^event_a.event_id),
      set: [inserted_at: DateTime.add(old, 1)]
    )

    scan(scope, DateTime.add(old, -300), DateTime.add(old, 600), DateTime.add(old, 601))

    finding =
      Repo.get_by!(Finding, scope_key: "community:#{community.id}", detector: "command_pending")

    assert finding.active
    a |> Ecto.Changeset.change(confirmation: %{"version" => 1}) |> Repo.update!()
    scan(scope, DateTime.add(old, -300), DateTime.add(old, 900), DateTime.add(old, 901))
    refute Repo.get!(Finding, finding.finding_id).active
    scan(scope, DateTime.add(old, 900), DateTime.add(old, 1200), DateTime.add(old, 1201))

    assert %{active: false, evaluation_status: "insufficient"} =
             Repo.get!(Finding, finding.finding_id)

    b = receipt(DateTime.add(now, -601), DateTime.add(now, 3600), DateTime.add(now, 86400))
    assert {:ok, event_b} = log(community.id, DateTime.add(now, -600), b)
    scan(scope, DateTime.add(now, -900), now, DateTime.add(event_b.inserted_at, 1, :second))
    assert Repo.get!(Finding, finding.finding_id).active

    assert {:ok, %{entries: [_]}} =
             Findings.evidence(scope, finding.finding_id, %{
               receipt_outcomes: &CMS.command_receipt_outcomes/2
             })

    b |> Ecto.Changeset.change(confirmation: %{"version" => 1}) |> Repo.update!()
    scan(scope, DateTime.add(now, -600), DateTime.add(now, 300), DateTime.add(now, 301))
    current = Repo.get!(Finding, finding.finding_id)
    refute current.active
    refute event_a.event_id in current.evidence_refs
  end

  defp scan(scope, from, until, cutoff) do
    assert {:ok, _} =
             Findings.scan(scope, :command_pending, %{
               from: from,
               until: until,
               ingested_before: cutoff,
               receipt_outcomes: &CMS.command_receipt_outcomes/2,
               coverage: fn _, _ -> {:ok, :pass} end
             })
  end

  defp receipt(at, expires, identity) do
    Repo.insert!(%CommandReceipt{
      initiator_type: "user",
      initiator_key: "7",
      command_id: Ecto.UUID.generate(),
      command: "article.update",
      resource_type: "post",
      resource_id: "100",
      intent_params: %{},
      expires_at: expires,
      identity_expires_at: identity,
      inserted_at: DateTime.add(at, -1)
    })
  end

  defp log(id, at, receipt) do
    Monitor.record_log(%{
      community_id: id,
      component: "command",
      event: "command.unknown",
      outcome: "unknown",
      level: "warning",
      phase: "confirmation",
      occurred_at: at,
      initiator_type: "user",
      initiator_key: "7",
      command_id: receipt.command_id
    })
  end
end
