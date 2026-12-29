defmodule GroupherServer.Test.Query.CMS.CommunityFindingsTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Monitor}
  alias GroupherServerWeb.Schema

  @list """
  query Findings($community: String!) {
    pagedCommunityFindings(community: $community) {
      entries { findingId snapshotToken title occurrences metrics }
    }
  }
  """
  @detail """
  query Detail($community: String!, $id: ID!, $token: String!, $filter: CommunityFindingEvidenceFilter) {
    communityFinding(community: $community, findingId: $id) { findingId title occurrences }
    communityFindingEvidence(community: $community, findingId: $id, snapshotToken: $token, filter: $filter) {
      entries { eventId relatedEvents { eventId } detectedStatus currentStatus }
    }
  }
  """

  test "同社区读取发现与证据，外社区 ID 不可见，按人另需授权" do
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)

    Repo.insert!(
      CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
        community_id: community.id,
        user_id: reader.id,
        permissions: %{"logger.read" => true}
      })
    )

    now = DateTime.utc_now(:second)
    occurred = DateTime.add(now, -600, :second)
    command = Ecto.UUID.generate()
    initiator = Integer.to_string(owner.id)

    {:ok, event} =
      Monitor.record_log(%{
        community_id: community.id,
        component: "command",
        event: "command.unknown",
        outcome: "unknown",
        level: "warning",
        occurred_at: occurred,
        initiator_key: initiator,
        initiator_type: "user",
        command_id: command
      })

    {:ok, %{result: :applied}} =
      Monitor.finding_scan({:community, community.id}, :command_pending, %{
        until: now,
        ingested_before: DateTime.add(now, 1, :second),
        coverage: fn _, _ -> {:ok, :pass} end,
        receipt_outcomes: fn _, _ ->
          {:ok,
           %{
             {"user", initiator, command} => %{
               state: :unconfirmed,
               inserted_at: occurred,
               operation_ref: nil
             }
           }}
        end
      })

    assert {:ok, %{data: %{"pagedCommunityFindings" => %{"entries" => [finding]}}}} =
             run(@list, reader, %{"community" => community.slug})

    assert %{"findingId" => finding_id, "occurrences" => 1, "metrics" => %{"commands" => 1}} =
             finding

    variables = %{
      "community" => community.slug,
      "id" => finding_id,
      "token" => finding["snapshotToken"]
    }

    assert {:ok, %{data: %{"communityFindingEvidence" => %{"entries" => [evidence]}}}} =
             run(@detail, reader, variables)

    assert {:ok, %{errors: [_ | _], data: %{"communityFindingEvidence" => nil}}} =
             run(@detail, reader, %{variables | "token" => "obsolete"})

    assert evidence["eventId"] == event.event_id
    assert evidence["detectedStatus"] == "unconfirmed"
    assert evidence["currentStatus"] == "unverifiable"

    assert {:ok, %{data: %{"communityFinding" => nil, "communityFindingEvidence" => nil}}} =
             run(@detail, owner, %{variables | "community" => other.slug})

    assert {:ok, %{errors: [_ | _], data: %{"pagedCommunityFindings" => nil}}} =
             run(@list, outsider, %{"community" => community.slug})

    assert {:ok, %{errors: [_ | _], data: %{"communityFindingEvidence" => nil}}} =
             run(@detail, reader, Map.put(variables, "filter", %{"login" => owner.login}))

    assert {:ok, %{data: %{"communityFindingEvidence" => %{"entries" => [_]}}}} =
             run(@detail, owner, Map.put(variables, "filter", %{"login" => owner.login}))
  end

  defp run(query, user, variables) do
    Absinthe.run(query, Schema, variables: variables, context: %{cur_user: user})
  end
end
