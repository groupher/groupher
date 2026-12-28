defmodule GroupherServerWeb.CredentialsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  import Plug.Conn

  alias GroupherServer.{Accounts, CMS, Monitor}
  alias Accounts.Profiles.BrowserSessions

  @create """
  mutation CreateCredential(
    $mode: CredentialMode!,
    $name: String!,
    $expiresAt: DateTime!,
    $grants: [CredentialGrantInput!]!
  ) {
    createCredential(mode: $mode, name: $name, expiresAt: $expiresAt, grants: $grants) {
      token
      credential {
        id
        mode
        prefix
        type
        grants { community { slug } permissions }
        canRevokeCredential
        unmanagedGrantCount
      }
    }
  }
  """

  @paged """
  query PagedCredentials($mode: CredentialMode) {
    pagedCredentials(mode: $mode) {
      totalCount
      entries { id mode prefix status isOwner grants { community { slug } permissions } canRevokeCredential unmanagedGrantCount }
    }
  }
  """

  @add """
  mutation AddGrant($id: ID!, $community: String!, $permissions: Json!) {
    addCredentialGrant(id: $id, community: $community, permissions: $permissions) {
      id
      grants { community { slug } permissions }
      canRevokeCredential
    }
  }
  """

  @update """
  mutation UpdateGrant($id: ID!, $community: String!, $permissions: Json!) {
    updateCredentialGrant(id: $id, community: $community, permissions: $permissions) {
      id
      grants { community { slug } permissions }
    }
  }
  """

  @revoke_grant """
  mutation RevokeGrant($id: ID!, $community: String!) {
    revokeCredentialGrant(id: $id, community: $community) {
      id
      grants { community { slug } }
    }
  }
  """

  @rotate """
  mutation RotateCredential($id: ID!) {
    rotateCredential(id: $id) {
      token
      credential { id prefix }
    }
  }
  """

  @revoke """
  mutation RevokeCredential($id: ID!) {
    revokeCredential(id: $id) { id revokedAt canRevokeCredential }
  }
  """

  @identity "query CurrentUser { sessionState { isValid user { login } } }"
  @overview """
  query McpAnalysisTrendsOverview($community: String!, $days: Int) {
    analysisTrendsOverview(community: $community, days: $days) {
      status range { days startAt endAt } summary { pageviews { value } visitors { value } }
    }
  }
  """

  setup do
    previous_mcp = Application.fetch_env!(:groupher_server, :mcp_graphql_enabled)
    Application.put_env(:groupher_server, :mcp_graphql_enabled, true)
    on_exit(fn -> Application.put_env(:groupher_server, :mcp_graphql_enabled, previous_mcp) end)

    previous_enabled = Application.get_env(:groupher_server, :community_api_enabled)
    previous_origin = Application.get_env(:groupher_server, :api_token_origin_secret)
    Application.put_env(:groupher_server, :community_api_enabled, true)
    Application.put_env(:groupher_server, :api_token_origin_secret, :local)

    on_exit(fn ->
      if previous_enabled == nil do
        Application.delete_env(:groupher_server, :community_api_enabled)
      else
        Application.put_env(:groupher_server, :community_api_enabled, previous_enabled)
      end

      if previous_origin == nil do
        Application.delete_env(:groupher_server, :api_token_origin_secret)
      else
        Application.put_env(:groupher_server, :api_token_origin_secret, previous_origin)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, session} = BrowserSessions.create(owner)

    conn =
      build_conn()
      |> put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-groupher-csrf", "1")
      |> put_req_header("origin", "https://ws.groupher.localhost")

    ~m(owner community conn)a
  end

  test "owner creates, lists, updates and revokes an API credential", ~m(conn community)a do
    alias Accounts.Model.CredentialManagementAudit

    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    result =
      gq_query(conn, @create, %{
        mode: "API",
        name: "Reporting",
        expiresAt: expires_at,
        grants: [
          %{community: community.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
        ]
      })

    assert %{
             "token" => token,
             "credential" => %{
               "id" => id,
               "mode" => "API",
               "prefix" => prefix,
               "type" => "MANUAL",
               "grants" => [%{"community" => %{"slug" => slug}, "permissions" => permissions}],
               "canRevokeCredential" => true,
               "unmanagedGrantCount" => 0
             }
           } = result

    assert token =~ ~r/^grp_/
    assert prefix =~ ~r/^grp_/
    assert slug == community.slug
    assert permissions == %{"analysis.web.read" => true}

    assert %{
             "totalCount" => 1,
             "entries" => [%{"id" => ^id, "mode" => "API", "canRevokeCredential" => true}]
           } = gq_query(conn, @paged, %{mode: "API"})

    assert %{
             "id" => ^id,
             "grants" => [%{"permissions" => %{"analysis.web.read" => true}}]
           } =
             gq_query(conn, @update, %{
               id: id,
               community: community.slug,
               permissions: Jason.encode!(%{"analysis.web.read" => true})
             })

    assert %{"id" => ^id, "grants" => []} =
             gq_query(conn, @revoke_grant, %{id: id, community: community.slug})

    assert %{"token" => rotated, "credential" => %{"id" => ^id}} =
             gq_query(conn, @rotate, %{id: id})

    assert rotated =~ ~r/^grp_/
    assert rotated != token

    assert %{"id" => ^id, "revokedAt" => revoked_at} =
             gq_query(conn, @revoke, %{id: id})

    assert is_binary(revoked_at)

    audits = Repo.all(from(a in CredentialManagementAudit, where: a.credential_id == ^id))

    assert Enum.sort(Enum.map(audits, & &1.event_type)) ==
             ~w(credential.create credential.revoke credential.rotate grant.create grant.revoke grant.update)

    assert Enum.all?(audits, &(&1.mode == :api and &1.type == :manual))
  end

  test "empty-capability credential is allowed and can be granted later", ~m(conn community)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    assert %{"token" => token, "credential" => %{"id" => id, "grants" => []}} =
             gq_query(conn, @create, %{
               mode: "MCP",
               name: "Agent",
               expiresAt: expires_at,
               grants: []
             })

    assert token =~ ~r/^mcp_/

    assert %{"entries" => [%{"id" => ^id, "status" => "ACTIVE"}]} =
             gq_query(conn, @paged, %{mode: "MCP"})

    assert %{"id" => ^id, "grants" => [grant]} =
             gq_query(conn, @add, %{
               id: id,
               community: community.slug,
               permissions: Jason.encode!(%{"analysis.web.read" => true})
             })

    assert grant["community"]["slug"] == community.slug
  end

  test "ordinary member cannot create an empty-capability credential", ~m()a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()
    {:ok, member} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(member)

    member_conn =
      build_conn()
      |> put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-groupher-csrf", "1")
      |> put_req_header("origin", "https://ws.groupher.localhost")

    response =
      post(member_conn, "/graphql", %{
        query: @create,
        variables: %{mode: "MCP", name: "Identity", expiresAt: expires_at, grants: []}
      })

    assert %{"errors" => [%{"extensions" => %{"code" => 4353}}]} =
             json_response(response, 200)
  end

  test "API credentials require at least one grant", ~m(conn)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    response =
      post(conn, "/graphql", %{
        query: @create,
        variables: %{
          mode: "API",
          name: "Empty",
          expiresAt: expires_at,
          grants: []
        }
      })

    assert %{"errors" => [_]} = json_response(response, 200)
  end

  test "expired credentials remain revocable by their owner", ~m(conn community)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    assert %{"credential" => %{"id" => id}} =
             gq_query(conn, @create, %{
               mode: "MCP",
               name: "Expired",
               expiresAt: expires_at,
               grants: []
             })

    expired_at = DateTime.add(DateTime.utc_now(), -60) |> DateTime.truncate(:second)

    GroupherServer.Repo.update_all(
      from(c in GroupherServer.Accounts.Model.Credential, where: c.id == ^id),
      set: [expires_at: expired_at]
    )

    assert %{
             "entries" => [
               %{"status" => "EXPIRED", "isOwner" => true, "canRevokeCredential" => true}
             ]
           } =
             gq_query(conn, @paged, %{mode: "MCP"})

    assert %{"id" => ^id, "revokedAt" => revoked_at} =
             gq_query(conn, @revoke, %{id: id})

    assert is_binary(revoked_at)
    refute community.slug == nil
  end

  test "non-owner cannot mutate another user's credential", ~m(conn community)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    assert %{"credential" => %{"id" => id}} =
             gq_query(conn, @create, %{
               mode: "API",
               name: "Reporting",
               expiresAt: expires_at,
               grants: [
                 %{
                   community: community.slug,
                   permissions: Jason.encode!(%{"analysis.web.read" => true})
                 }
               ]
             })

    {:ok, outsider} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(outsider)

    outsider_conn =
      build_conn()
      |> put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-groupher-csrf", "1")
      |> put_req_header("origin", "https://ws.groupher.localhost")
      |> post("/graphql", query: @revoke, variables: %{id: id})

    assert %{"errors" => [%{"extensions" => %{"code" => 4353}}]} =
             json_response(outsider_conn, 200)
  end

  test "rotation invalidates the previous secret", ~m(conn community)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    %{"token" => old_token, "credential" => %{"id" => id}} =
      gq_query(conn, @create, %{
        mode: "API",
        name: "Rotate",
        expiresAt: expires_at,
        grants: [
          %{
            community: community.slug,
            permissions: Jason.encode!(%{"analysis.web.read" => true})
          }
        ]
      })

    %{"token" => new_token} = gq_query(conn, @rotate, %{id: id})
    assert new_token != old_token

    old_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{old_token}")
      |> post("/graphql", %{
        query:
          "query($community: String!) { analysisTrendsOverview(community: $community, days: 7) { status } }",
        variables: %{community: community.slug}
      })

    assert json_response(old_conn, 401)

    new_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{new_token}")
      |> post("/graphql", %{
        query:
          "query($community: String!) { analysisTrendsOverview(community: $community, days: 7) { status } }",
        variables: %{community: community.slug}
      })

    assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
             json_response(new_conn, 200)
  end

  test "update preserves locked grant permissions", ~m(conn community)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    %{"credential" => %{"id" => credential_id}} =
      gq_query(conn, @create, %{
        mode: "MCP",
        name: "Locked",
        expiresAt: expires_at,
        grants: [
          %{community: community.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
        ]
      })

    alias Accounts.Model.CredentialGrant
    import Ecto.Query

    GroupherServer.Repo.update_all(
      from(g in CredentialGrant, where: g.credential_id == ^credential_id),
      set: [permissions: %{"analysis.web.read" => true, "legacy.read" => true}]
    )

    result =
      gq_query(conn, @update, %{
        id: credential_id,
        community: community.slug,
        permissions: Jason.encode!(%{"analysis.web.read" => true, "legacy.read" => true})
      })

    assert %{"grants" => [grant]} = result
    assert grant["permissions"]["legacy.read"] == true
    assert grant["permissions"]["analysis.web.read"] == true
  end

  test "update preserves a known but non-grantable permission", ~m(conn community)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    %{"credential" => %{"id" => credential_id}} =
      gq_query(conn, @create, %{
        mode: "MCP",
        name: "Known locked",
        expiresAt: expires_at,
        grants: [
          %{community: community.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
        ]
      })

    alias Accounts.Model.CredentialGrant

    GroupherServer.Repo.update_all(
      from(g in CredentialGrant, where: g.credential_id == ^credential_id),
      set: [permissions: %{"analysis.web.read" => true, "admin.invite" => true}]
    )

    result =
      gq_query(conn, @update, %{
        id: credential_id,
        community: community.slug,
        permissions: Jason.encode!(%{"analysis.web.read" => true, "admin.invite" => true})
      })

    assert %{"grants" => [grant]} = result
    assert grant["permissions"]["admin.invite"] == true
    assert grant["permissions"]["analysis.web.read"] == true
  end

  test "API update keeps a grant whose permissions are all locked", ~m(conn community)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    %{"credential" => %{"id" => credential_id}} =
      gq_query(conn, @create, %{
        mode: "API",
        name: "All locked",
        expiresAt: expires_at,
        grants: [
          %{community: community.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
        ]
      })

    alias Accounts.Model.CredentialGrant

    GroupherServer.Repo.update_all(
      from(g in CredentialGrant, where: g.credential_id == ^credential_id),
      set: [permissions: %{"admin.invite" => true}]
    )

    result =
      gq_query(conn, @update, %{
        id: credential_id,
        community: community.slug,
        permissions: Jason.encode!(%{"admin.invite" => true})
      })

    assert %{"grants" => [grant]} = result
    assert grant["permissions"]["admin.invite"] == true
  end

  test "update rejects newly submitted unknown and non-grantable permissions",
       ~m(conn community)a do
    alias Accounts.Model.CredentialGrant
    %{"credential" => %{"id" => id}} = issue(conn, community, "MCP")
    grant = Repo.get_by!(CredentialGrant, credential_id: id, community_id: community.id)

    for key <- ["does.not.exist", "admin.invite"] do
      response =
        post(conn, "/graphql", %{
          query: @update,
          variables: %{
            id: id,
            community: community.slug,
            permissions: Jason.encode!(%{key => true})
          }
        })

      assert %{"errors" => [%{"extensions" => %{"code" => 4363}}]} = json_response(response, 200)
      assert Repo.reload!(grant).permissions == %{"analysis.web.read" => true}
    end
  end

  for {scenario, locked, submitted} <- [
        {:mixed, %{"admin.invite" => true}, %{"admin.invite" => true}},
        {:omitted_locked, %{"admin.invite" => true}, %{}},
        {:empty, %{}, %{}}
      ] do
    @locked locked
    @submitted submitted
    test "removing the final editable MCP action: #{scenario}", ~m(conn community owner)a do
      alias Accounts.Model.CredentialGrant
      %{"token" => token, "credential" => %{"id" => id}} = issue(conn, community, "MCP")
      initial = Map.put(@locked, "analysis.web.read", true)
      grant = Repo.get_by!(CredentialGrant, credential_id: id, community_id: community.id)
      Repo.update!(Ecto.Changeset.change(grant, permissions: initial))
      body = %{query: @overview, variables: %{community: community.slug}}

      assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
               json_response(mcp_request(token, body), 200)

      assert %{"grants" => [%{"permissions" => @locked}]} =
               gq_query(conn, @update, %{
                 id: id,
                 community: community.slug,
                 permissions: Jason.encode!(@submitted)
               })

      assert Repo.reload!(grant).permissions == @locked

      assert %{"errors" => [%{"extensions" => %{"code" => 4353}}]} =
               json_response(mcp_request(token, body), 200)

      login = owner.login

      assert %{
               "data" => %{"sessionState" => %{"isValid" => true, "user" => %{"login" => ^login}}}
             } =
               json_response(mcp_request(token, %{query: @identity}), 200)
    end
  end

  test "empty API update requires explicit grant revocation", ~m(conn community)a do
    alias Accounts.Model.CredentialGrant
    %{"credential" => %{"id" => id}} = issue(conn, community, "API")
    grant = Repo.get_by!(CredentialGrant, credential_id: id, community_id: community.id)

    result =
      post(conn, "/graphql", %{
        query: @update,
        variables: %{id: id, community: community.slug, permissions: "{}"}
      })

    assert %{"errors" => [%{"extensions" => %{"code" => 4363}}]} = json_response(result, 200)
    assert Repo.reload!(grant).permissions == %{"analysis.web.read" => true}
  end

  test "disabled MCP origin halts before authentication or GraphQL and leaves other routes available",
       ~m(conn community)a do
    alias Accounts.Model.Credential
    %{"token" => mcp, "credential" => %{"id" => id}} = issue(conn, community, "MCP")
    %{"token" => api} = issue(conn, community, "API")
    assert json_response(mcp_request(api, %{query: @identity}), 401)

    assert json_response(
             mcp_request(mcp, %{query: "query Unregistered { sessionState { isValid } }"}),
             403
           )

    Application.put_env(:groupher_server, :mcp_graphql_enabled, false)
    last_used = Repo.get!(Credential, id).last_used_at
    request_id = Ecto.UUID.generate()
    tag = make_ref()
    pid = self()

    :ok =
      :telemetry.attach_many(
        tag,
        [
          [:absinthe, :execute, :operation, :start],
          Repo.config()[:telemetry_prefix] ++ [:query]
        ],
        fn event, _, _, _ ->
          if self() == pid, do: send(pid, {tag, event})
        end,
        nil
      )

    try do
      response =
        build_conn()
        |> put_req_header("x-request-id", request_id)
        |> put_req_header("authorization", "Bearer #{mcp}")
        |> post("/mcp/graphql", %{query: @identity})

      assert json_response(response, 503) == %{"errors" => [%{"message" => "MCP unavailable"}]}

      for path <- ["/mcp/authorization", "/mcp/authorization/issue"] do
        response =
          build_conn()
          |> put_req_header("authorization", "Bearer #{mcp}")
          |> post(path)

        assert response.status == 503
      end

      refute_received {^tag, _}
    after
      :telemetry.detach(tag)
    end

    refute Repo.get_by(Monitor.Access.Model.Event,
             request_id: request_id,
             credential_id: id
           )

    assert Repo.get!(Credential, id).last_used_at == last_used

    api_result =
      build_conn()
      |> put_req_header("authorization", "Bearer #{api}")
      |> post("/graphql", %{
        query:
          "query($community: String!) { analysisTrendsOverview(community: $community) { status } }",
        variables: %{community: community.slug}
      })

    assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
             json_response(api_result, 200)

    assert %{"data" => %{"sessionState" => %{"isValid" => true}}} =
             json_response(post(conn, "/graphql", %{query: @identity}), 200)
  end

  test "credential authentication samples last_used_at once per window", ~m(conn community)a do
    alias Accounts.Model.Credential
    %{"token" => token, "credential" => %{"id" => id}} = issue(conn, community, "MCP")
    card = Repo.get!(Credential, id)
    key = {Accounts.Credentials, :last_used, card.id}
    assert card.last_used_at == nil
    assert :persistent_term.get(key, nil) == nil
    observe_usage_sql()

    assert json_response(mcp_request(token, %{query: @identity}), 200)["data"]["sessionState"][
             "isValid"
           ]

    assert_received :credential_lookup
    assert_received {:last_used_update, 1}
    first = Repo.reload!(card).last_used_at
    assert %DateTime{} = first

    assert json_response(mcp_request(token, %{query: @identity}), 200)["data"]["sessionState"][
             "isValid"
           ]

    assert_received :credential_lookup
    refute_received {:last_used_update, _}
    assert Repo.reload!(card).last_used_at == first

    # Another node without a local sample attempts the UPDATE but affects no rows.
    :persistent_term.erase(key)
    assert {:ok, _} = Accounts.verify_mcp_credential(token)
    assert_received :credential_lookup
    assert_received {:last_used_update, 0}

    # Move both independent clocks outside the window without sleeping.
    Repo.update!(Ecto.Changeset.change(card, last_used_at: DateTime.add(first, -301)))
    assert_received {:last_used_update, 1}
    :persistent_term.put(key, System.monotonic_time(:second) - 301)
    assert {:ok, _} = Accounts.verify_mcp_credential(token)
    assert_received :credential_lookup
    assert_received {:last_used_update, 1}
    assert DateTime.diff(Repo.reload!(card).last_used_at, first) >= 0
    refute_received {:last_used_update, _}
  end

  defmodule FailedUsageRepo do
    def update_all(_, _), do: raise(DBConnection.ConnectionError, message: "test write failure")
  end

  test "negative monotonic samples retry an uncached first write after failure",
       ~m(conn community)a do
    alias Accounts.Model.Credential
    %{"credential" => %{"id" => id}} = issue(conn, community, "MCP")
    card = Repo.get!(Credential, id)
    key = {Accounts.Credentials, :last_used, card.id}
    assert :persistent_term.get(key, nil) == nil
    observe_usage_sql()

    assert {:error, DBConnection.ConnectionError} =
             Accounts.Credentials.touch_last_used(card.id, -900, FailedUsageRepo)

    assert Repo.reload!(card).last_used_at == nil
    assert :persistent_term.get(key, nil) == nil
    assert {:ok, _} = Accounts.Credentials.touch_last_used(card.id, -899)
    assert_received {:last_used_update, 1}
    assert {:ok, _} = Accounts.Credentials.touch_last_used(card.id, -600)
    refute_received {:last_used_update, _}
    assert %DateTime{} = Repo.reload!(card).last_used_at
  end

  test "wrong mode, expiry and revocation never sample last_used_at", ~m(conn community)a do
    alias Accounts.Model.Credential
    %{"token" => token, "credential" => %{"id" => id}} = issue(conn, community, "MCP")
    card = Repo.get!(Credential, id)
    observe_usage_sql()
    assert {:error, :invalid_token} = Accounts.verify_api_credential(token)

    Repo.update!(
      Ecto.Changeset.change(card,
        expires_at: DateTime.add(DateTime.utc_now(), -60, :second) |> DateTime.truncate(:second)
      )
    )

    assert {:error, :invalid_token} = Accounts.verify_mcp_credential(token)
    expired = Repo.reload!(card)

    Repo.update!(
      Ecto.Changeset.change(expired,
        expires_at: card.expires_at,
        revoked_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )
    )

    assert {:error, :invalid_token} = Accounts.verify_mcp_credential(token)
    for _ <- 1..3, do: assert_received(:credential_lookup)
    refute_received {:last_used_update, _}
    assert Repo.reload!(card).last_used_at == nil
  end

  defp observe_usage_sql do
    tag = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]

    :ok =
      :telemetry.attach(
        tag,
        event,
        fn _, _, meta, caller ->
          if self() == caller do
            cond do
              String.starts_with?(meta.query, "UPDATE") and
                  String.contains?(meta.query, ~s(SET "last_used_at")) ->
                {:ok, %{num_rows: rows}} = meta.result
                send(caller, {:last_used_update, rows})

              String.starts_with?(meta.query, "SELECT") and
                  String.contains?(meta.query, ~s(."secret_digest" =)) ->
                send(caller, :credential_lookup)

              true ->
                :ok
            end
          end
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(tag) end)
  end

  test "credential request events record one trusted decision per request",
       ~m(conn community owner)a do
    alias Accounts.Model.CredentialGrant
    alias CMS.Model.CommunityAdmin
    %{"token" => api, "credential" => %{"id" => api_id}} = issue(conn, community, "API")
    %{"token" => mcp, "credential" => %{"id" => mcp_id}} = issue(conn, community, "MCP")
    api_grant = Repo.get_by!(CredentialGrant, credential_id: api_id)
    mcp_grant = Repo.get_by!(CredentialGrant, credential_id: mcp_id)
    analysis = %{query: @overview, variables: %{community: community.slug}}
    other = %{analysis | variables: %{community: "unmatched"}}
    identity = %{query: @identity}
    action = "analysis.web.read"

    sources = %{
      query: GroupherServerWeb.McpGraphql.Operation.document("McpAnalysisTrendSources"),
      variables: %{community: community.slug, dimension: "CHANNEL"}
    }

    assert %{"data" => %{"analysisTrendSources" => %{"status" => _}}} =
             measure_graphql_sql(:allowed, fn -> mcp_request(mcp, sources) end)
             |> json_response(200)

    for {route, token, grant} <- [
          {"/graphql", api, api_grant},
          {"/mcp/graphql", mcp, mcp_grant}
        ] do
      result = credential_request(route, token, analysis)

      assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
               json_response(result, 200)

      assert_event(result, "allow", "ok", action, grant.credential_id, grant)

      invalid_token =
        if route == "/graphql", do: "grp_" <> String.duplicate("a", 43), else: "invalid"

      invalid = credential_request(route, invalid_token, identity)
      assert json_response(invalid, 401)
      assert_event(invalid, "deny", "invalid_secret", nil, nil, nil)
    end

    result = mcp_request(mcp, identity)
    assert json_response(result, 200)["data"]["sessionState"]["isValid"]
    assert_event(result, "allow", "identity", "identity.read", mcp_grant.credential_id, nil)
    result = credential_request("/graphql", api, identity)
    assert_denied_field(result)
    assert_event(result, "deny", "field_not_allowed", nil, api_grant.credential_id, nil)
    result = credential_request("/graphql", api, other)
    assert_denied_field(result)
    assert_event(result, "deny", "grant_missing", action, api_grant.credential_id, nil)
    result = mcp_request(mcp, other)
    assert json_response(result, 403)
    assert_event(result, "deny", "community_mismatch", action, mcp_grant.credential_id, nil)

    result =
      mcp_request(mcp, %{
        query: "query Invented { sessionState { isValid } }",
        operationName: "Invented"
      })

    assert json_response(result, 403)
    assert_event(result, "deny", "operation_not_allowed", nil, mcp_grant.credential_id, nil)

    Repo.update!(Ecto.Changeset.change(api_grant, permissions: %{}))
    result = credential_request("/graphql", api, analysis)
    assert_denied_field(result)
    assert_event(result, "deny", "permission_denied", action, api_grant.credential_id, api_grant)

    Repo.update!(Ecto.Changeset.change(mcp_grant, permissions: %{}))
    result = mcp_request(mcp, analysis)
    assert_denied_field(result)
    assert_event(result, "deny", "passport_denied", action, mcp_grant.credential_id, mcp_grant)

    for grant <- [api_grant, mcp_grant] do
      grant
      |> Repo.reload!()
      |> Ecto.Changeset.change(permissions: %{action => true})
      |> Repo.update!()
    end

    Repo.get_by!(CommunityAdmin, user_id: owner.id, community_id: community.id)
    |> Ecto.Changeset.change(is_lord: false, permissions: %{})
    |> Repo.update!()

    for {route, token, grant} <- [
          {"/graphql", api, api_grant},
          {"/mcp/graphql", mcp, mcp_grant}
        ] do
      result = credential_request(route, token, analysis)
      assert_denied_field(result)
      assert_event(result, "deny", "passport_denied", action, grant.credential_id, grant)
    end

    alias CMS.Gate.PassportAccess, as: Passport
    assert {:ok, scope} = Passport.community_scope(owner, community)
    assert {:ok, false} = GroupherServer.Passport.allowed?(owner, scope, action)
    assert Repo.reload!(mcp_grant).permissions == %{action => true}

    denied_sources = measure_graphql_sql(:revoked, fn -> mcp_request(mcp, sources) end)

    assert %{"data" => %{"analysisTrendSources" => nil}, "errors" => [_ | _]} =
             json_response(denied_sources, 200)

    assert_event(
      denied_sources,
      "deny",
      "passport_denied",
      action,
      mcp_grant.credential_id,
      mcp_grant
    )

    result = mcp_request(mcp, identity)

    assert %{"data" => %{"sessionState" => %{"isValid" => true, "user" => %{"login" => login}}}} =
             json_response(result, 200)

    assert login == owner.login
    assert_event(result, "allow", "identity", "identity.read", mcp_grant.credential_id, nil)
  end

  test "MCP lists only this credential's communities with live capabilities",
       ~m(conn community owner)a do
    {:ok, other} = mock_community(owner)
    {:ok, ungranted} = mock_community(owner)
    action = "analysis.web.read"

    request = %{
      query: GroupherServerWeb.McpGraphql.Operation.document("McpAuthorizedCommunities")
    }

    issue_grants = fn grants ->
      {:ok, %{token: token}} =
        Accounts.create_credential(
          :mcp,
          owner,
          "authorized communities",
          Enum.map(grants, &%{community_id: &1.id, permissions: %{action => true}}),
          DateTime.add(DateTime.utc_now(), 3600),
          Ecto.UUID.generate()
        )

      token
    end

    identity = issue_grants.([])

    assert %{"data" => %{"mcpAuthorizedCommunities" => []}} =
             measure_graphql_sql(:communities_identity, fn -> mcp_request(identity, request) end)
             |> json_response(200)

    token = issue_grants.([community, other])

    assert %{"data" => %{"mcpAuthorizedCommunities" => actual}} =
             measure_graphql_sql(:communities_two_grants, fn -> mcp_request(token, request) end)
             |> json_response(200)

    expected =
      [community, other]
      |> Enum.map(&%{"slug" => &1.slug, "title" => &1.title, "capabilities" => [action]})
      |> Enum.sort_by(& &1["slug"])

    assert actual == expected
    refute Enum.any?(actual, &(&1["slug"] == ungranted.slug))

    assert json_response(
             mcp_request(token, Map.put(request, :variables, %{userId: owner.id})),
             400
           )

    assert %{"errors" => [_ | _]} = conn |> post("/graphql", request) |> json_response(200)

    {:ok, credential} = Accounts.verify_mcp_credential(token)

    assert {:ok, _} =
             Accounts.revoke_credential_grant(
               credential,
               community,
               owner.id,
               Ecto.UUID.generate()
             )

    assert %{"data" => %{"mcpAuthorizedCommunities" => [remaining]}} =
             mcp_request(token, request) |> json_response(200)

    assert remaining["slug"] == other.slug

    Repo.get_by!(CMS.Model.CommunityAdmin, user_id: owner.id, community_id: other.id)
    |> Ecto.Changeset.change(is_lord: false, permissions: %{})
    |> Repo.update!()

    assert {:ok, %{grants: [_]}} = Accounts.verify_mcp_credential(token)

    assert %{"data" => %{"mcpAuthorizedCommunities" => []}} =
             mcp_request(token, request) |> json_response(200)
  end

  test "generated browser ticket mutation replays and stays closed to MCP",
       ~m(conn community owner)a do
    {^community, post, _, ^owner} = mock_article(:post, community, owner)
    {:ok, other} = mock_community(owner)

    {document, 0} =
      System.cmd(
        "bun",
        [
          "-e",
          """
          import { print } from "graphql"
          import { CreateTicketFromPostDocument } from "./frontend/core/lib/graphql/generated/graphql.ts"
          process.stdout.write(print(CreateTicketFromPostDocument))
          """
        ],
        cd: Path.expand("../../../..", __DIR__)
      )

    variables = %{
      community: community.slug,
      postId: to_string(post.id),
      commandId: Ecto.UUID.generate(),
      title: "Generated browser ticket"
    }

    request = %{query: document, variables: variables}

    first =
      measure_graphql_sql(:ticket_create, fn -> post(conn, "/graphql", request) end)
      |> json_response(200)

    assert %{"data" => %{"createTicketFromPost" => %{"id" => ticket_id}}} = first

    replay =
      measure_graphql_sql(:ticket_replay, fn -> post(conn, "/graphql", request) end)
      |> json_response(200)

    assert %{"data" => %{"createTicketFromPost" => %{"id" => ^ticket_id}}} = replay

    mismatched = %{
      request
      | variables: %{variables | community: other.slug, commandId: Ecto.UUID.generate()}
    }

    assert %{"errors" => [_ | _]} = conn |> post("/graphql", mismatched) |> json_response(200)

    assert %{"errors" => [_ | _]} =
             build_conn() |> post("/graphql", request) |> json_response(200)

    %{"token" => mcp} = issue(conn, community, "MCP")
    assert mcp_request(mcp, request) |> json_response(403)
    refute "CreateTicketFromPost" in GroupherServerWeb.McpGraphql.Operation.names()
  end

  test "the retired API path cannot execute a valid community credential",
       ~m(conn community)a do
    %{"token" => api} = issue(conn, community, "API")

    result =
      credential_request("/api/graphql", api, %{
        query: @overview,
        variables: %{community: community.slug}
      })

    assert result.status == 404
    refute Map.has_key?(result.private, :absinthe)
  end

  test "unified GraphQL counts each authenticated community request before admission",
       ~m(conn community)a do
    %{"token" => api, "credential" => %{"id" => api_id}} = issue(conn, community, "API")
    credential_id = String.to_integer(api_id)
    community_id = community.id
    analysis = %{query: @overview, variables: %{community: community.slug}}
    fields = Enum.map_join(1..3000, " ", &"candidate#{&1}: status")

    oversized = %{
      query: """
      query Oversized($community: String!) {
        analysisTrendsOverview(community: $community) { #{fields} }
      }
      """,
      variables: %{community: community.slug}
    }

    for {scenario, body, status, root} <- [
          {:success, analysis, 200, "data"},
          {:field_denied, %{query: @identity}, 200, "errors"},
          {:batch, %{"_json" => [analysis, analysis]}, 400, "errors"},
          {:complexity, oversized, 200, "errors"}
        ] do
      result =
        measure_usage_request(scenario, fn ->
          conn |> put_req_header("authorization", "bEaReR  " <> api) |> post("/graphql", body)
        end)

      assert %{^root => _} = json_response(result, status)
      [request_id] = get_resp_header(result, "x-request-id")

      assert [
               %{credential_id: ^credential_id, community_ids: [^community_id], status: ^status}
             ] =
               Repo.all(
                 from(r in Monitor.API.Model.Request,
                   where: r.request_id == ^request_id and ^community_id in r.community_ids
                 )
               )
    end

    invalid = "grp_" <> String.duplicate("a", 43)

    result =
      conn |> put_req_header("authorization", "Bearer " <> invalid) |> post("/graphql", analysis)

    assert %{"errors" => [%{"extensions" => %{"code" => "API_TOKEN_INVALID"}}]} =
             json_response(result, 401)

    [request_id] = get_resp_header(result, "x-request-id")

    assert %{credential_id: nil, community_ids: nil, status: 401} =
             Repo.get_by!(Monitor.API.Model.Request, request_id: request_id)
  end

  test "community API origin proof is required before authentication and metering",
       ~m(conn community)a do
    Application.put_env(:groupher_server, :api_token_origin_secret, "trusted-edge-proof")
    %{"token" => api} = issue(conn, community, "API")
    analysis = %{query: @overview, variables: %{community: community.slug}}

    for proof <- [nil, "forged-edge-proof", "trusted-edge-proof"] do
      request = put_req_header(conn, "authorization", "Bearer " <> api)

      request =
        if proof, do: put_req_header(request, "x-groupher-api-origin", proof), else: request

      result = post(request, "/graphql", analysis)
      [id] = get_resp_header(result, "x-request-id")

      usage =
        from(r in Monitor.API.Model.Request,
          where: r.request_id == ^id and not is_nil(r.credential_id)
        )

      if proof == "trusted-edge-proof" do
        assert %{"data" => %{"analysisTrendsOverview" => %{}}} = json_response(result, 200)
        assert Repo.aggregate(usage, :count) == 1
      else
        assert %{"errors" => [%{"extensions" => %{"code" => "API_ORIGIN_INVALID"}}]} =
                 json_response(result, 403)

        refute Repo.exists?(usage)
      end
    end
  end

  test "credential routes preserve complexity and fixed-operation rejection order",
       ~m(conn community)a do
    alias Accounts.Model.CredentialGrant
    alias GroupherServerWeb.GraphQL.Limits

    %{"token" => api, "credential" => %{"id" => api_id}} = issue(conn, community, "API")
    %{"token" => mcp, "credential" => %{"id" => mcp_id}} = issue(conn, community, "MCP")
    api_grant = Repo.get_by!(CredentialGrant, credential_id: api_id)
    maximum = Limits.max_complexity(:api)
    fields = Enum.map_join(1..maximum, " ", &"candidate#{&1}: status")

    oversized = %{
      query: """
      query Oversized($community: String!) {
        analysisTrendsOverview(community: $community) { #{fields} }
      }
      """,
      variables: %{community: community.slug}
    }

    for permissions <- [api_grant.permissions, %{}] do
      Repo.update!(Ecto.Changeset.change(api_grant, permissions: permissions))
      response = credential_request("/graphql", api, oversized)

      assert %{"errors" => errors} = json_response(response, 200)

      expected =
        "Field analysisTrendsOverview is too complex: complexity is #{maximum + 1} and maximum is #{maximum}"

      assert Enum.any?(errors, &(&1["message"] == expected))
      assert request_events(response) == []
    end

    response = mcp_request(mcp, oversized)
    assert %{"errors" => [_]} = json_response(response, 403)
    assert_event(response, "deny", "operation_not_allowed", nil, String.to_integer(mcp_id), nil)
  end

  test "credential audit tracks sibling fields independently and skips browser sessions",
       ~m(conn community)a do
    alias Accounts.Model.CredentialGrant
    %{"token" => token, "credential" => %{"id" => id}} = issue(conn, community, "API")
    grant = Repo.get_by!(CredentialGrant, credential_id: id)

    body = %{
      query: """
      query AuditFields($community: String!) {
        analysisTrendsOverview(community: $community) { status }
        sessionState { isValid }
      }
      """,
      variables: %{community: community.slug}
    }

    response = credential_request("/graphql", token, body)

    assert %{
             "data" => %{"analysisTrendsOverview" => %{"status" => _}, "sessionState" => nil},
             "errors" => [%{"path" => ["sessionState"], "extensions" => %{"code" => 4353}}]
           } = json_response(response, 200)

    assert [allowed, denied] = Enum.sort_by(request_events(response), & &1.result)

    assert {allowed.result, allowed.reason, allowed.action, allowed.credential_id,
            allowed.grant_id, allowed.community_id} ==
             {"allow", "ok", "analysis.web.read", grant.credential_id, grant.id,
              grant.community_id}

    assert {denied.result, denied.reason, denied.action, denied.credential_id, denied.grant_id,
            denied.community_id} ==
             {"deny", "field_not_allowed", nil, grant.credential_id, nil, nil}

    response = post(conn, "/graphql", body)

    assert %{
             "data" => %{
               "analysisTrendsOverview" => %{"status" => _},
               "sessionState" => %{"isValid" => true}
             }
           } = json_response(response, 200)

    assert request_events(response) == []
  end

  test "access audits use the route mode and bound optional client identifiers",
       ~m(conn community)a do
    %{"token" => token} = issue(conn, community, "API")
    body = %{query: @overview, variables: %{community: community.slug}}

    response =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("x-groupher-client", "reporter.cli")
      |> put_req_header("x-groupher-client-version", "1.2.3")
      |> post("/graphql", body)

    assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
             json_response(response, 200)

    assert [
             %{
               mode: :api,
               type: :manual,
               transport: :http,
               client: "reporter.cli",
               client_version: "1.2.3"
             }
           ] = request_events(response)

    response =
      build_conn()
      |> put_req_header("authorization", "Bearer invalid")
      |> put_req_header("x-groupher-client", token)
      |> put_req_header("x-groupher-client-version", String.duplicate("a", 41))
      |> post("/mcp/graphql", body)

    assert json_response(response, 401)

    assert [%{mode: :mcp, type: nil, transport: nil, client: nil, client_version: nil}] =
             request_events(response)
  end

  defmodule FailingRequestEvents do
    def insert(event, opts) do
      case Process.get(:event_failure) do
        :return -> {:error, :unavailable}
        :raise -> raise Postgrex.Error, message: "private database details"
        {:community, id} when id == event.community_id -> {:error, :unavailable}
        {:community, _id} -> GroupherServer.Repo.insert(event, opts)
      end
    end
  end

  test "audit storage errors never replace successful or denied responses", ~m(conn community)a do
    %{"token" => token} = issue(conn, community, "MCP")
    %{"token" => api} = issue(conn, community, "API")
    Application.put_env(:groupher_server, :credential_access_event_repo, FailingRequestEvents)
    on_exit(fn -> Application.delete_env(:groupher_server, :credential_access_event_repo) end)

    for mode <- [:return, :raise] do
      Process.put(:event_failure, mode)

      for {body, status} <- [
            {%{query: @identity}, 200},
            {%{query: "query Unknown { sessionState { isValid } }"}, 403}
          ] do
        log =
          ExUnit.CaptureLog.capture_log(fn ->
            response = mcp_request(token, body)

            if status == 200 do
              assert json_response(response, 200)["data"]["sessionState"]["isValid"]
            else
              assert json_response(response, 403)["errors"] == [
                       %{"message" => "MCP operation is outside the authorization scope"}
                     ]
            end
          end)

        assert log =~ "credential access event could not be recorded"
        refute log =~ token
        refute log =~ "private database details"
      end

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert_denied_field(credential_request("/graphql", api, %{query: @identity}))
        end)

      assert log =~ "credential access event could not be recorded"
    end
  end

  test "credential transports omit request documents and bearer values from debug logs",
       ~m(conn community)a do
    %{"token" => api} = issue(conn, community, "API")
    %{"token" => mcp} = issue(conn, community, "MCP")
    original = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: original) end)
    marker = "private-document-" <> Ecto.UUID.generate()

    log =
      ExUnit.CaptureLog.capture_log([level: :debug], fn ->
        body = %{query: "# #{marker}\n" <> @overview, variables: %{community: community.slug}}

        for {route, token} <- [{"/graphql", api}, {"/mcp/graphql", mcp}] do
          response = credential_request(route, token, body)
          assert json_response(response, 200)["data"]["analysisTrendsOverview"]
        end
      end)

    refute log =~ marker
    refute log =~ api
    refute log =~ mcp
  end

  test "API 传输请求只记录一次，准入决定按同一服务端请求 ID 关联", ~m(conn community)a do
    %{"token" => token} = issue(conn, community, "API")
    injected = Ecto.UUID.generate()

    response =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("x-request-id", injected)
      |> post("/graphql", %{
        query:
          "query($community: String!) { a: analysisTrendsOverview(community: $community) { status } b: analysisTrendsOverview(community: $community) { status } }",
        variables: %{community: community.slug}
      })

    assert %{"data" => %{"a" => %{}, "b" => %{}}} = json_response(response, 200)
    assert [assigned] = get_resp_header(response, "x-request-id")
    refute assigned == injected
    refute Repo.get_by(Monitor.API.Model.Request, request_id: injected)

    assert %{status: 200, duration_ms: elapsed, community_id: community_id} =
             Repo.get_by!(Monitor.API.Model.Request, request_id: assigned)

    assert community_id == community.id
    assert elapsed >= 0
    assert [first, second] = request_events(response)
    assert Enum.all?([first, second], &(&1.result == "allow" && &1.community_id == community.id))
  end

  test "API 请求归属使用全部字段的执行事实，即使一个社区的审计写入失败",
       ~m(conn community owner)a do
    {:ok, other} = mock_community(owner)

    grants =
      for target <- [community, other] do
        %{community: target.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
      end

    %{"token" => token} =
      gq_query(conn, @create, %{
        mode: "API",
        name: "cross-community-reporting",
        expiresAt: DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601(),
        grants: grants
      })

    Application.put_env(:groupher_server, :credential_access_event_repo, FailingRequestEvents)
    on_exit(fn -> Application.delete_env(:groupher_server, :credential_access_event_repo) end)
    Process.put(:event_failure, {:community, other.id})

    response =
      credential_request("/graphql", token, %{
        query: """
        query($first: String!, $second: String!) {
          a: analysisTrendsOverview(community: $first) { status }
          b: analysisTrendsOverview(community: $second) { status }
        }
        """,
        variables: %{first: community.slug, second: other.slug}
      })

    assert %{"data" => %{"a" => %{"status" => _}, "b" => %{"status" => _}}} =
             json_response(response, 200)

    assert [%{community_id: id, result: "allow"}] = request_events(response)
    assert id == community.id
    assert [request_id] = get_resp_header(response, "x-request-id")
    assert %{community_id: nil} = Repo.get_by!(Monitor.API.Model.Request, request_id: request_id)
  end

  defp credential_request(route, token, body) do
    build_conn() |> put_req_header("authorization", "Bearer #{token}") |> post(route, body)
  end

  defp assert_denied_field(response) do
    assert %{"errors" => [%{"extensions" => %{"code" => 4353}}]} = json_response(response, 200)
  end

  defp assert_event(response, result, reason, action, credential_id, grant) do
    assert [event] = request_events(response)
    assert event.mode == if(response.request_path == "/graphql", do: :api, else: :mcp)
    assert event.type == if(credential_id, do: :manual)

    assert {event.result, event.reason, event.action, event.credential_id, event.grant_id,
            event.community_id} ==
             {result, reason, action, credential_id, grant && grant.id,
              grant && grant.community_id}
  end

  defp measure_graphql_sql(scenario, request) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(id, event, &__MODULE__.observe_usage_query/4, {self(), id})

    try do
      {wall_us, result} = :timer.tc(request)
      queries = collect_usage_queries(id, [])

      if System.get_env("GRAPHQL_CONTRACT_SQL_EVIDENCE") == "1" do
        timings =
          Enum.map(queries, fn {query, duration} ->
            tables = Regex.scan(~r/(?:FROM|JOIN|INTO|UPDATE) ("[^"]+"(?:\."[^"]+")?)/i, query)

            {Enum.map(tables, &List.last/1),
             System.convert_time_unit(duration, :native, :microsecond)}
          end)

        IO.inspect(
          %{
            scenario: scenario,
            request_us: wall_us,
            sql_count: length(timings),
            sql_us: Enum.sum(Enum.map(timings, &elem(&1, 1))),
            queries: timings
          },
          label: "GRAPHQL_CONTRACT_SQL",
          limit: :infinity
        )
      end

      result
    after
      :telemetry.detach(id)
    end
  end

  defp measure_usage_request(scenario, operation) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(id, event, &__MODULE__.observe_usage_query/4, {self(), id})

    try do
      {elapsed_us, result} = :timer.tc(operation)
      queries = collect_usage_queries(id, [])

      inserts =
        Enum.filter(queries, fn {query, _} ->
          query =~ ~s(INSERT INTO "monitor"."api_requests")
        end)

      updates =
        Enum.filter(queries, fn {query, _} ->
          query =~ ~s(UPDATE "monitor"."api_requests")
        end)

      completion_updates =
        Enum.filter(updates, fn {query, _} -> String.contains?(query, "\"completed_at\"") end)

      target_updates = updates -- completion_updates
      assert length(inserts) == 1
      assert length(completion_updates) == 1
      assert length(target_updates) == if(scenario == :success, do: 1, else: 0)
      assert updates == target_updates ++ completion_updates
      assert Enum.filter(queries, &(&1 in inserts or &1 in updates)) == inserts ++ updates

      if System.get_env("GRAPHQL_API_USAGE_MEASURE") == "1" do
        sql_time =
          queries |> Enum.sum_by(&elem(&1, 1)) |> System.convert_time_unit(:native, :microsecond)

        IO.inspect(%{
          scenario: scenario,
          sql_queries: length(queries),
          sql_us: sql_time,
          request_us: elapsed_us
        })
      end

      result
    after
      :telemetry.detach(id)
    end
  end

  def observe_usage_query(_event, %{total_time: duration}, %{query: query}, {owner, id})
      when owner == self() do
    send(owner, {id, query, duration})
  end

  def observe_usage_query(_, _, _, _), do: :ok

  defp collect_usage_queries(id, queries) do
    receive do
      {^id, query, duration} -> collect_usage_queries(id, [{query, duration} | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  defp request_events(response) do
    [id] = get_resp_header(response, "x-request-id")
    Repo.all(from(e in Monitor.Access.Model.Event, where: e.request_id == ^id))
  end

  defp issue(conn, community, mode) do
    gq_query(conn, @create, %{
      mode: mode,
      name: "reporting",
      expiresAt: DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601(),
      grants: [
        %{community: community.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
      ]
    })
  end

  defp mcp_request(token, body) do
    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> post("/mcp/graphql", body)
  end

  test "MCP origin rejects denied grants and applies quota without charging API",
       ~m(conn community)a do
    previous = Application.get_env(:groupher_server, :mcp_channel_policy, %{})
    on_exit(fn -> Application.put_env(:groupher_server, :mcp_channel_policy, previous) end)
    %{"token" => api} = issue(conn, community, "API")
    %{"token" => mcp, "credential" => %{"id" => mcp_id}} = issue(conn, community, "MCP")
    body = %{query: @overview, variables: %{community: community.slug}}

    Application.put_env(:groupher_server, :mcp_channel_policy, %{
      allow_credentials: [String.to_integer(mcp_id)],
      deny_communities: [community.id],
      requests_per_minute: 1
    })

    assert mcp_request(mcp, body) |> json_response(403)

    Application.put_env(:groupher_server, :mcp_channel_policy, %{requests_per_minute: 1})

    assert %{"data" => %{"analysisTrendsOverview" => %{}}} =
             mcp_request(mcp, body) |> json_response(200)

    limited = mcp_request(mcp, body)
    assert json_response(limited, 429)
    assert [retry_after] = get_resp_header(limited, "retry-after")
    assert String.to_integer(retry_after) in 1..60

    assert %{"data" => %{"analysisTrendsOverview" => %{}}} =
             credential_request("/graphql", api, body) |> json_response(200)
  end

  test "API and MCP transports authenticate the unified credential", ~m(conn community)a do
    expires_at = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    %{"token" => api_token, "credential" => %{"id" => api_id}} =
      gq_query(conn, @create, %{
        mode: "API",
        name: "API",
        expiresAt: expires_at,
        grants: [
          %{community: community.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
        ]
      })

    api_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{api_token}")
      |> post("/graphql", %{
        query:
          "query($community: String!) { analysisTrendsOverview(community: $community, days: 7) { status } }",
        variables: %{community: community.slug}
      })

    assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
             json_response(api_conn, 200)

    %{"token" => mcp_token, "credential" => %{"id" => mcp_id}} =
      gq_query(conn, @create, %{
        mode: "MCP",
        name: "MCP",
        expiresAt: expires_at,
        grants: [
          %{community: community.slug, permissions: Jason.encode!(%{"analysis.web.read" => true})}
        ]
      })

    mcp_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{mcp_token}")
      |> post("/mcp/graphql", %{
        query: """
        query McpAnalysisTrendsOverview($community: String!, $days: Int) {
          analysisTrendsOverview(community: $community, days: $days) {
            status
            range {
              days
              startAt
              endAt
            }
            summary {
              pageviews {
                value
              }
              visitors {
                value
              }
            }
          }
        }
        """,
        variables: %{community: community.slug, days: 7}
      })

    assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
             json_response(mcp_conn, 200)

    batch =
      build_conn()
      |> put_req_header("authorization", "Bearer #{mcp_token}")
      |> post("/mcp/graphql", %{_json: []})

    assert json_response(batch, 400)

    malformed =
      build_conn()
      |> put_req_header("authorization", "Bearer #{mcp_token}")
      |> post("/mcp/graphql", %{query: ""})

    assert json_response(malformed, 400)

    events =
      GroupherServer.Repo.all(
        from(e in Monitor.Access.Model.Event,
          where: e.credential_id in ^[api_id, mcp_id],
          order_by: [asc: e.id]
        )
      )

    assert Enum.map(events, &{&1.mode, &1.type, &1.result, &1.action, &1.reason}) == [
             {:api, :manual, "allow", "analysis.web.read", "ok"},
             {:mcp, :manual, "allow", "analysis.web.read", "ok"},
             {:mcp, :manual, "deny", nil, "batch"},
             {:mcp, :manual, "deny", nil, "malformed"}
           ]

    %{"id" => ^mcp_id} = gq_query(conn, @revoke, %{id: mcp_id})

    revoked =
      build_conn()
      |> put_req_header("authorization", "Bearer #{mcp_token}")
      |> post("/mcp/graphql", %{query: "query CurrentUser { sessionState { isValid } }"})

    assert json_response(revoked, 401)
  end
end
