defmodule GroupherServerWeb.WorkspaceAdmissionTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer
  alias GroupherServer.Accounts
  alias Accounts.Profiles.BrowserSessions

  @admission """
  query WorkspaceAdmission($slug: String!) {
    community(slug: $slug, incViews: false) { ref }
    currentGlobalPassport { isRoot permissions }
    sessionState {
      isValid
      user {
        login nickname avatar bio shortbio geoCity location
        social { github twitter company blog }
        subscribedCommunitiesCount
        achievement { reputation articlesUpvotesCount articlesCollectsCount }
      }
    }
  }
  """
  @membership """
  query CurrentCommunityGateFacts($communityRef: String!) {
    currentCommunityAdmin(communityRef: $communityRef) { isLord permissions }
  }
  """

  test "authenticated Workspace admission reads owner and ordinary viewer facts independently" do
    {:ok, owner} = db_insert(:user)
    {:ok, visitor} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, owner_session} = BrowserSessions.create(owner)
    {:ok, visitor_session} = BrowserSessions.create(visitor)

    for {identity, session} <- [{owner, owner_session}, {visitor, visitor_session}] do
      {admission, admission_count, admission_time} =
        observe_request(session, @admission, %{slug: community.slug})

      assert admission["community"]["ref"] == community.ref
      assert admission["sessionState"]["isValid"] == true
      assert admission["sessionState"]["user"]["login"] == identity.login
      refute admission["currentGlobalPassport"]["isRoot"]

      {membership, membership_count, membership_time} =
        observe_request(session, @membership, %{communityRef: community.ref})

      if identity.id == owner.id do
        assert membership["currentCommunityAdmin"]["isLord"]
      else
        assert membership["currentCommunityAdmin"] == nil
      end

      IO.puts(
        "workspace_admission kind=#{if identity.id == owner.id, do: "owner", else: "viewer"} " <>
          "admission_sql=#{admission_count} admission_us=#{admission_time} " <>
          "membership_sql=#{membership_count} membership_us=#{membership_time}"
      )
    end
  end

  defp observe_request(session, query, variables) do
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(ref, event, &__MODULE__.observe_sql/4, {self(), ref})

    try do
      {elapsed, response} =
        :timer.tc(fn ->
          build_conn()
          |> Phoenix.ConnTest.put_req_cookie("groupher-auth.token", session.access_token)
          |> post("/graphql", %{query: query, variables: variables})
          |> json_response(200)
        end)

      refute Map.has_key?(response, "errors")
      {response["data"], drain_queries(ref, 0), elapsed}
    after
      :telemetry.detach(ref)
    end
  end

  @doc false
  def observe_sql(_event, _measurements, _metadata, {owner, ref}) do
    if self() == owner or owner in Process.get(:"$callers", []) do
      send(owner, {:workspace_query, ref})
    end
  end

  defp drain_queries(ref, count) do
    receive do
      {:workspace_query, ^ref} -> drain_queries(ref, count + 1)
    after
      0 -> count
    end
  end
end
