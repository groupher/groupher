defmodule GroupherServerWeb.CredentialActionsTest do
  use GroupherServer.TestMate, async: false

  import Plug.Conn
  alias GroupherServer.{Accounts, Auth}
  alias Accounts.Profiles.BrowserSessions

  @analysis "analysis.web.read"
  @unopened "article.insights.read"
  @options """
  query CredentialGrantOptions($mode: CredentialMode!, $community: String!) {
    credentialGrantOptions(mode: $mode, community: $community) { action requires }
  }
  """
  @create """
  mutation CreateCredential($mode: CredentialMode!, $expires: DateTime!, $grants: [CredentialGrantInput!]!) {
    createCredential(mode: $mode, name: "actions", expiresAt: $expires, grants: $grants) {
      credential { id }
    }
  }
  """

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    ~m(owner community)a
  end

  test "browser management lists each channel's actions and rejects unopened selections",
       ~m(owner community)a do
    {:ok, session} = BrowserSessions.create(owner)

    conn =
      build_conn()
      |> put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-groupher-csrf", "1")
      |> put_req_header("origin", "https://ws.groupher.localhost")

    for mode <- ["API", "MCP"] do
      options =
        post(conn, "/graphql", %{
          query: @options,
          variables: %{mode: mode, community: community.slug}
        })

      assert %{"data" => %{"credentialGrantOptions" => grants}} = json_response(options, 200)
      assert %{"action" => @analysis, "requires" => []} in grants
      refute Enum.any?(grants, &(&1["action"] == @unopened))

      for action <- [@unopened, "not.registered"] do
        response =
          post(conn, "/graphql", %{
            query: @create,
            variables: %{
              mode: mode,
              expires: DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 3600)),
              grants: [
                %{community: community.slug, permissions: Jason.encode!(%{action => true})}
              ]
            }
          })

        assert %{"errors" => [%{"extensions" => %{"code" => 4363}}]} =
                 json_response(response, 200)
      end
    end
  end

  test "open actions remain constrained by Catalog and the user's community authority",
       ~m(owner community)a do
    open_actions = ["admin.invite", "not.registered", "article.mirror", @analysis]

    assert {:ok, [%{action: @analysis, requires: []}]} =
             Auth.credential_grant_options(community.slug, owner, open_actions)

    for action <- open_actions -- [@analysis] do
      args = %{
        mode: :api,
        name: "restricted",
        expires_at: DateTime.add(DateTime.utc_now(), 3600),
        grants: [%{community: community.slug, permissions: %{action => true}}]
      }

      assert {:error, _} = Auth.create_credential(owner, args, open_actions)
    end

    {:ok, other} = db_insert(:user)

    assert {:error, %{reason: :permission_denied}} =
             Auth.credential_grant_options(community.slug, other, open_actions)
  end

  test "grant writes select the locked credential's channel without another lookup",
       ~m(owner community)a do
    actions = %{api: [@analysis], mcp: [@unopened]}
    {:ok, initial_community} = mock_community(owner)

    for {mode, [action]} <- actions do
      {:ok, %{credential: credential}} =
        Accounts.create_credential(
          mode,
          owner,
          "typed",
          [%{community_id: initial_community.id, permissions: %{action => true}}],
          DateTime.add(DateTime.utc_now(), 3600),
          Ecto.UUID.generate()
        )

      args = %{id: credential.id, community: community.slug, permissions: %{action => true}}

      for mutation <- [&Auth.add_credential_grant/3, &Auth.update_credential_grant/3] do
        observe_credential_reads(fn ->
          assert {:ok, %{grants: grants}} = mutation.(owner, args, actions)

          assert Enum.find(grants, &(&1.community.id == community.id)).permissions == %{
                   action => true
                 }
        end)
      end

      [other] = Map.fetch!(actions, if(mode == :api, do: :mcp, else: :api))

      assert {:error, _} =
               Auth.update_credential_grant(
                 owner,
                 %{args | permissions: %{other => true}},
                 actions
               )
    end
  end

  defp observe_credential_reads(fun) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]

    observer = fn _, _, meta, caller ->
      if self() == caller and String.contains?(meta.query, ~s(FROM "accounts"."credentials" AS)) do
        send(caller, {id, String.contains?(meta.query, "FOR UPDATE")})
      end
    end

    :ok = :telemetry.attach(id, event, observer, self())

    try do
      fun.()
      assert_received {^id, false}
      assert_received {^id, true}
      refute_received {^id, _}
    after
      :telemetry.detach(id)
    end
  end
end
