defmodule GroupherServer.Test.Observer.RetentionTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Observer
  alias Observer.API.Model.Request
  alias Observer.Mcp.Model.{Call, Feedback, FeedbackQuota}

  test "留存清理仅删除本环境的过期事件、访问决定、读取审计及关联反馈" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    environment = Observer.Findings.Window.environment()
    cutoff = DateTime.utc_now(:second)
    expired = DateTime.add(cutoff, -4, :day)

    subject = Ecto.UUID.generate()
    local = insert_records(community, owner, environment, expired, subject)
    other = insert_records(community, owner, "other-env", expired, subject)

    assert {:ok, %{events: events, audits: audits}} = Observer.prune_logs(cutoff, cutoff, 10)
    assert events >= 1 and audits >= 1
    assert {:ok, %{removed: removed}} = Observer.mcp_calls_prune(cutoff, 10)
    assert removed >= 1
    assert {:ok, _} = Observer.prune_api_events(cutoff, 10)

    for record <- local do
      refute Repo.get_by(record.__struct__, Ecto.primary_key!(record))
    end

    for record <- other do
      assert Repo.get_by(record.__struct__, Ecto.primary_key!(record))
    end
  end

  defp insert_records(community, owner, tag, expired, subject) do
    request_id = Ecto.UUID.generate()

    {:ok, event} =
      Observer.record_log(%{
        community_id: community.id,
        occurred_at: expired,
        component: "command",
        event: "command.completed",
        level: "info",
        outcome: "committed"
      })

    event |> Ecto.Changeset.change(environment: tag) |> Repo.update!()

    {:ok, audit} =
      Observer.record_log_read_audit(community.id, owner.id, :list, %{}, "allowed")

    audit |> Ecto.Changeset.change(environment: tag, occurred_at: expired) |> Repo.update!()

    assert {:ok, :pass} =
             Observer.record_api_request(%{
               request_id: request_id,
               occurred_at: expired,
               status: 200,
               duration_ms: 1
             })

    request = Repo.get_by!(Request, request_id: request_id)
    request |> Ecto.Changeset.change(environment: tag) |> Repo.update!()

    {:ok, decision} =
      Observer.record_credential_access(%{
        mode: :api,
        transport: :http,
        result: "deny",
        reason: "test",
        request_id: request_id
      })

    decision |> Ecto.Changeset.change(environment: tag, inserted_at: expired) |> Repo.update!()

    call_id = Ecto.UUID.generate()
    time_usec = DateTime.from_unix!(DateTime.to_unix(expired, :microsecond), :microsecond)

    call =
      Repo.insert!(%Call{
        call_id: call_id,
        occurred_at: time_usec,
        environment: tag,
        tool: "community_analysis_pages",
        transport: "http",
        result: "success",
        duration_ms: 1
      })

    feedback =
      Repo.insert!(%Feedback{
        call_id: call_id,
        category: "missing_capability",
        inserted_at: time_usec
      })

    quota =
      Repo.insert!(%FeedbackQuota{
        environment: tag,
        subject: subject,
        window_start: expired,
        used: 1
      })

    [event, audit, request, decision, call, feedback, quota]
  end
end
