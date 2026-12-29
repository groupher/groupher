defmodule GroupherServerWeb.ApiObservationQueryTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{CMS, Monitor, Passport}
  alias GroupherServerWeb.Schema

  @page """
  query PagedCommunityApiEvents($community:String!,$filter:ApiObservationFilter!,$cursor:String) {
    pagedCommunityApiEvents(community:$community,filter:$filter,first:1,cursor:$cursor) {
      total snapshotToken endCursor hasNextPage visibleUntil retainedAfter windowStart windowEnd
      entries { recordId recordType requestId occurredAt completedAt durationMs status executionStatus
        executionErrorCount executionErrorClasses operationType rootFieldCount accessComplete stage action result reason }
    }
  }
  """
  @detail """
  query CommunityApiObservation($community:String!,$type:ApiObservationType!,$id:ID!) {
    communityApiObservation(community:$community,recordType:$type,recordId:$id) {
      record { recordId recordType requestId status executionStatus stage }
      relatedRequest { recordId requestId }
      relatedDecisions { total entries { recordId requestId stage result } }
    }
  }
  """

  test "真实 Schema 显示 HTTP 200 部分失败与三决定，直接定位、双向跳转和跨社区隔离" do
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)

    Repo.insert!(
      CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
        community_id: community.id,
        user_id: reader.id,
        permissions: %{"api.monitor.read" => true}
      })
    )

    now = DateTime.utc_now(:second)
    id = "server-" <> String.duplicate("x", 110)

    assert {:ok, :pass} =
             Monitor.record_api_request(%{
               request_id: id,
               community_id: community.id,
               occurred_at: now,
               status: 200,
               duration_ms: 342,
               execution_status: "partial_failed",
               execution_error_count: 1,
               execution_error_classes: ["application"],
               operation_type: "mixed",
               root_field_count: 3,
               access_complete: true
             })

    for _ <- 1..3 do
      assert {:ok, _} =
               Monitor.record_credential_access(%{
                 request_id: id,
                 community_id: community.id,
                 mode: :api,
                 type: :manual,
                 credential_id: 9001,
                 transport: :http,
                 stage: "field_authorization",
                 action: "analysis.web.read",
                 result: "allow",
                 reason: "ok"
               })
    end

    filter = %{
      recordType: "REQUESTS",
      after: DateTime.add(now, -60) |> DateTime.to_iso8601(),
      before: DateTime.add(now, 60) |> DateTime.to_iso8601(),
      executionStatus: "PARTIAL_FAILED",
      operationType: "mixed"
    }

    vars = %{community: community.slug, filter: filter}
    assert {:ok, %{data: %{"pagedCommunityApiEvents" => page}}} = run(@page, reader, vars)
    assert page["total"] == 1

    assert [
             %{
               "requestId" => ^id,
               "status" => 200,
               "executionStatus" => "PARTIAL_FAILED",
               "rootFieldCount" => 3,
               "recordType" => "REQUESTS"
             }
           ] = page["entries"]

    detail_vars = %{community: community.slug, type: "REQUESTS", id: id}

    assert {:ok,
            %{
              data: %{
                "communityApiObservation" => %{
                  "relatedDecisions" => %{"total" => 3, "entries" => [decision | _]}
                }
              }
            }} = run(@detail, reader, detail_vars)

    assert {:ok,
            %{data: %{"communityApiObservation" => %{"relatedRequest" => %{"requestId" => ^id}}}}} =
             run(@detail, reader, %{detail_vars | type: "DECISIONS", id: decision["recordId"]})

    assert {:ok, %{errors: [_ | _], data: %{"communityApiObservation" => nil}}} =
             run(@detail, owner, %{detail_vars | community: other.slug})

    assert {:ok, %{errors: [_ | _], data: %{"pagedCommunityApiEvents" => nil}}} =
             run(@page, outsider, vars)

    assert {:ok, %{errors: [_ | _]}} =
             run(@page, reader, %{vars | filter: Map.put(filter, :login, owner.login)})
  end

  test "平台 API 读取不能替代社区授权或其他来源授权" do
    {:ok, platform} = db_insert(:user)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: platform.id,
      permissions: %{"api.monitor.platform.read" => true}
    })

    query = "{platformApiObservation(recordType:REQUESTS,recordId:\"missing\"){record{recordId}}}"

    assert {:ok, %{errors: [%{extensions: %{code: "api_record_not_found"}}]}} =
             run(query, platform, %{})

    {:ok, other_source} = db_insert(:user)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: other_source.id,
      permissions: %{"mcp.insights.read" => true}
    })

    assert {:ok, %{errors: [_ | _], data: %{"platformApiObservation" => nil}}} =
             run(query, other_source, %{})
  end

  defp run(query, user, variables) do
    Absinthe.run(query, Schema,
      variables: variables |> Jason.encode!() |> Jason.decode!(),
      context: %{cur_user: user}
    )
  end
end
