defmodule GroupherServer.Test.Observer.RetentionTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.Observer
  alias Observer.API.Model.Request
  alias Observer.Logs.Model.{Event, ReadAudit}
  alias Observer.Mcp.Model.{Call, Feedback, FeedbackQuota}

  test "留存清理仅删除本环境的过期事件、访问决定、读取审计及关联反馈" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    environment = Observer.Findings.Window.environment()
    cutoff = DateTime.utc_now(:second)
    expired = DateTime.add(cutoff, -4, :day)

    for tag <- [environment, "other-env"] do
      {:ok, event} =
        Observer.diagnostic_record(%{
          community_id: community.id,
          occurred_at: expired,
          component: "command",
          event: "command.completed",
          level: "info",
          outcome: "committed"
        })

      event |> Ecto.Changeset.change(environment: tag) |> Repo.update!()

      {:ok, audit} =
        Observer.diagnostic_read_audit(community.id, owner.id, :list, %{}, "allowed")

      audit |> Ecto.Changeset.change(environment: tag, occurred_at: expired) |> Repo.update!()

      assert {:ok, :pass} =
               Observer.record_api_request(%{
                 request_id: "retention-#{tag}",
                 occurred_at: expired,
                 status: 200,
                 duration_ms: 1
               })

      from(request in Request, where: request.request_id == ^"retention-#{tag}")
      |> Repo.update_all(set: [environment: tag])

      {:ok, decision} =
        Observer.record_credential_access(%{
          mode: :api,
          transport: :http,
          result: "deny",
          reason: "test",
          request_id: "retention-#{tag}"
        })

      decision |> Ecto.Changeset.change(environment: tag, inserted_at: expired) |> Repo.update!()

      call_id = Ecto.UUID.generate()
      time_usec = DateTime.from_unix!(DateTime.to_unix(expired, :microsecond), :microsecond)

      Repo.insert!(%Call{
        call_id: call_id,
        occurred_at: time_usec,
        environment: tag,
        tool: "community_analysis_pages",
        transport: "http",
        result: "success",
        duration_ms: 1
      })

      Repo.insert!(%Feedback{
        call_id: call_id,
        category: "missing_capability",
        inserted_at: time_usec
      })

      Repo.insert!(%FeedbackQuota{
        environment: tag,
        subject: "same",
        window_start: expired,
        used: 1
      })
    end

    assert {:ok, %{events: 1, audits: 1}} = Observer.diagnostics_prune(cutoff, cutoff, 10)
    assert {:ok, %{removed: 1}} = Observer.mcp_calls_prune(cutoff, 10)
    assert {:ok, %{more?: false}} = Observer.prune_api_events(cutoff, 10)

    for schema <- [Event, ReadAudit, Request, Call, FeedbackQuota, Observer.Access.Model.Event] do
      refute Repo.exists?(from(row in schema, where: row.environment == ^environment))
      assert Repo.exists?(from(row in schema, where: row.environment == "other-env"))
    end

    assert [remaining] = Repo.all(Feedback)
    assert Repo.get!(Call, remaining.call_id).environment == "other-env"
  end
end
