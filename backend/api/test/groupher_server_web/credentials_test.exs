defmodule GroupherServerWeb.CredentialsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  import Plug.Conn

  alias GroupherServer.{Accounts, CMS, Monitor, Test}
  alias Accounts.Profiles.BrowserSessions
  alias GroupherServerWeb.GraphQL.ComplexityReplay

  @public_reads Map.new(
                  ~w(community.read community_tag.stats.read post.read blog.read changelog.read doc.read article.stats.read comment.read ticket.read ticket.feedback.read),
                  &{&1, true}
                )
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
  query PagedCredentials($mode: CredentialMode, $pagi: OffsetPagiInput, $community: String) {
    pagedCredentials(mode: $mode, pagi: $pagi, community: $community) {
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

  test "credential pagination preserves browser identity and clamps sizes", ~m(conn community)a do
    for name <- ["Reporting", "Monitoring"] do
      assert %{"credential" => %{"id" => _}} =
               gq_query(conn, @create, %{
                 mode: "API",
                 name: name,
                 expiresAt: DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601(),
                 grants: [
                   %{
                     community: community.slug,
                     permissions: Jason.encode!(%{"analysis.web.read" => true})
                   }
                 ]
               })
    end

    assert {:ok, %{score: _}} =
             measure_graphql_sql(:credential_complexity, fn ->
               ComplexityReplay.analyze(@paged, %{}, "PagedCredentials")
             end)

    for {size, expected} <- [{nil, 2}, {-1, 1}, {1, 1}, {20, 2}, {100, 2}, {101, 2}] do
      assert %{"totalCount" => 2, "entries" => entries} =
               measure_graphql_sql({:credential_page, size}, fn ->
                 gq_query(conn, @paged, %{mode: "API", pagi: %{size: size}})
               end)

      assert length(entries) == expected
    end

    assert %{"errors" => [_ | _]} =
             build_conn()
             |> post("/graphql", query: @paged)
             |> json_response(200)

    {:ok, outsider} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(outsider)

    outsider_conn =
      build_conn()
      |> put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-groupher-csrf", "1")
      |> put_req_header("origin", "https://ws.groupher.localhost")

    assert %{"totalCount" => 0, "entries" => []} =
             gq_query(outsider_conn, @paged, %{mode: "API", community: community.slug})
  end

  test "每个正式社区根按同一 Passport 声明裁决，Lord 缺 Grant 也拒绝", ~m(community owner)a do
    alias GroupherServer.Auth
    alias Accounts.Model.{Credential, CredentialGrant}
    alias GroupherServerWeb.{Schema, Middleware.Passport}

    operations = Schema.PublicContract.operations(Schema)
    roots = Enum.reject(operations, fn {_, operation} -> operation.experiment end)
    assert length(roots) == 60

    for {{root, name}, operation} <- roots do
      field = Absinthe.Schema.lookup_type(Schema, root).fields[name]

      chain =
        case field.middleware do
          [{{Absinthe.Middleware, :shim}, _}] ->
            Absinthe.Middleware.unshim(field.middleware, Schema)

          chain ->
            chain
        end

      [opts] = for {{Passport, :call}, opts} <- chain, do: opts
      credential = %Credential{id: 1, user_id: owner.id, type: :manual, mode: :mcp}
      actor = %Auth.Actor{user: owner, credential: credential, grants: []}
      resolution = %Absinthe.Resolution{context: %{actor: actor}, arguments: %{}}

      if operation.scope == :identity do
        assert Passport.call(resolution, opts).context.cur_user == owner
        wrong = put_in(resolution.context.actor.credential.user_id, owner.id + 1)
        assert Passport.call(wrong, opts).errors != []
      else
        arguments =
          Enum.reduce(Enum.reverse(operation.locator), community.slug, fn key, value ->
            %{key => value}
          end)

        arguments =
          if name == :article_stats, do: Map.put(arguments, :thread, :post), else: arguments

        resolution = %{resolution | arguments: arguments}
        assert Passport.call(resolution, opts).errors != []

        grant = %CredentialGrant{
          credential_id: credential.id,
          community: community,
          community_id: community.id,
          permissions: Map.put(%{"post.read" => true}, operation.action, true)
        }

        allowed = Passport.call(put_in(resolution.context.actor.grants, [grant]), opts)
        assert allowed.errors == [], inspect(name)
        assert Passport.scope(allowed, :community).community_id == community.id
      end
    end
  end

  test "分析选集按真实字段校验", ~m(conn community)a do
    %{"token" => token} = issue(conn, community, "MCP")

    for selection <- ["status", "aliasStatus: status range { days }", "...Info"] do
      fragment =
        if selection == "...Info",
          do: "fragment Info on AnalysisTrendsOverview { status }",
          else: ""

      query =
        "query Arbitrary($slug: String!) { result: analysisTrendsOverview(community: $slug) { #{selection} } } #{fragment}"

      assert %{"data" => %{"result" => result}} =
               json_response(
                 mcp_request(token, %{query: query, variables: %{slug: community.slug}}),
                 200
               )

      assert is_map(result)
    end

    for query <- [
          "{ analysisTrendsOverview(community: \"#{community.slug}\", days: 91) { status } }",
          "{ analysisTrendsOverview(community: \"#{community.slug}\") { status } sessionState { isValid } }",
          "{ analysisTrendsOverview(community: \"#{community.slug}\") { missing } }",
          "{ __schema { types { name } } }"
        ] do
      response = mcp_request(token, %{query: query})
      assert %{"errors" => [_ | _]} = json_response(response, response.status)
    end
  end

  test "API 与 MCP 独立授权、撤销和实时权限", ~m(conn community owner)a do
    %{"token" => api, "credential" => %{"id" => api_id}} = issue(conn, community, "API")

    %{"token" => mcp, "credential" => %{"id" => mcp_id}} =
      gq_query(conn, @create, %{
        mode: "MCP",
        name: "identity",
        grants: [],
        expiresAt: DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 3600))
      })

    request = %{query: @overview, variables: %{community: community.slug}}

    read = fn token, path ->
      build_conn() |> put_req_header("authorization", "Bearer " <> token) |> post(path, request)
    end

    allowed = fn token, path ->
      assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
               json_response(read.(token, path), 200)
    end

    denied = fn token, path ->
      response = read.(token, path)
      assert response.status in [200, 401, 403]
      assert %{"errors" => [_ | _]} = json_response(response, response.status)
    end

    allowed.(api, "/graphql")
    denied.(mcp, "/mcp/graphql")
    denied.(api, "/mcp/graphql")
    denied.(mcp, "/graphql")

    assert %{"id" => ^mcp_id} =
             gq_query(conn, @add, %{
               id: mcp_id,
               community: community.slug,
               permissions: Jason.encode!(%{"analysis.web.read" => true})
             })

    allowed.(mcp, "/mcp/graphql")
    allowed.(api, "/graphql")

    assert %{"grants" => []} =
             gq_query(conn, @revoke_grant, %{id: api_id, community: community.slug})

    denied.(api, "/graphql")
    allowed.(mcp, "/mcp/graphql")
    %{"token" => second} = issue(conn, community, "API")
    allowed.(second, "/graphql")
    denied.(api, "/graphql")
    {:ok, other} = mock_community(owner)
    assert mcp_request(mcp, %{request | variables: %{community: other.slug}}).status == 403

    Repo.get_by!(CMS.Model.CommunityAdmin, user_id: owner.id, community_id: community.id)
    |> Ecto.Changeset.change(is_lord: false, permissions: %{})
    |> Repo.update!()

    denied.(mcp, "/mcp/graphql")
    denied.(second, "/graphql")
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

  test "public markdown is bounded without changing browser reads" do
    resolver = GroupherServerWeb.Resolvers.CMS.Articles
    body = %{markdown: String.duplicate("文", 20_001)}
    external = %{context: %{public_operations: %{"post" => %{scope: :public}}}}
    assert {:ok, value} = resolver.markdown(body, %{}, external)
    assert String.length(value) == 20_000
    assert {:ok, true} = resolver.truncated(body, %{}, external)
    assert {:ok, whole} = resolver.markdown(body, %{}, %{context: %{}})
    assert whole == body.markdown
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

    variables = %{article: %{community: community.slug, thread: "POST", innerId: "1"}}
    query = public_document("post", variables, "id")

    assert %{"errors" => [_]} =
             json_response(mcp_request(token, %{query: query, variables: variables}), 403)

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
             mcp_request(mcp, %{query: "query Unregistered { me { login } }"}),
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
      query: public_document("analysisTrendSources", %{community: "", dimension: ""}, "status"),
      variables: %{community: community.slug, dimension: "CHANNEL"}
    }

    assert %{"data" => %{"analysisTrendSources" => %{"status" => _}}} =
             measure_graphql_sql(:allowed, fn -> mcp_request(mcp, sources) end)
             |> json_response(200)

    for {route, token, grant} <- [
          {"/graphql", api, api_grant},
          {"/mcp/graphql", mcp, mcp_grant}
        ] do
      result =
        measure_graphql_sql({:overview, route}, fn ->
          credential_request(route, token, analysis)
        end)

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
    assert json_response(result, 200)["data"]["sessionState"]["isValid"]
    assert_event(result, "allow", "identity", "identity.read", api_grant.credential_id, nil)
    result = credential_request("/graphql", api, other)
    assert_denied_field(result)
    assert_event(result, "deny", "grant_missing", action, api_grant.credential_id, nil)
    result = mcp_request(mcp, other)
    assert json_response(result, 403)
    assert_event(result, "deny", "community_mismatch", action, mcp_grant.credential_id, nil)

    result =
      mcp_request(mcp, %{
        query: "query Invented { me { login } }",
        operationName: "Invented"
      })

    assert json_response(result, 403)
    assert_event(result, "deny", "operation_not_allowed", nil, mcp_grant.credential_id, nil)

    Repo.update!(Ecto.Changeset.change(api_grant, permissions: %{}))
    result = credential_request("/graphql", api, analysis)
    assert_denied_field(result)
    assert_event(result, "deny", "passport_denied", action, api_grant.credential_id, api_grant)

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
      query: "{ authorizedCommunities { slug title capabilities } }"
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

    assert %{"data" => %{"authorizedCommunities" => []}} =
             measure_graphql_sql(:communities_identity, fn -> mcp_request(identity, request) end)
             |> json_response(200)

    token = issue_grants.([community, other])

    assert %{"data" => %{"authorizedCommunities" => actual}} =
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

    assert %{"data" => %{"authorizedCommunities" => [remaining]}} =
             mcp_request(token, request) |> json_response(200)

    assert remaining["slug"] == other.slug

    Repo.get_by!(CMS.Model.CommunityAdmin, user_id: owner.id, community_id: other.id)
    |> Ecto.Changeset.change(is_lord: false, permissions: %{})
    |> Repo.update!()

    assert {:ok, %{grants: [_]}} = Accounts.verify_mcp_credential(token)

    assert %{"data" => %{"authorizedCommunities" => []}} =
             mcp_request(token, request) |> json_response(200)
  end

  test "MCP content reads only published articles in the granted community",
       ~m(conn community owner)a do
    {:ok, other} = mock_community(owner)
    {_, foreign, _, _} = mock_article(:post, other, owner)

    public =
      for thread <- [:post, :blog, :changelog, :doc], into: %{} do
        {_, article, _, _} = mock_article(thread, community, owner)
        {thread, article}
      end

    json =
      Jason.encode!([
        %{
          "id" => Ecto.UUID.generate(),
          "type" => "p",
          "children" => [%{"text" => "Private draft"}]
        }
      ])

    body = %{
      json: json,
      markdown: "Private draft",
      html: "<p>Private draft</p>",
      toc: [],
      plain_text: "Private draft",
      digest: "Private draft",
      body_hash: :crypto.hash(:sha256, json) |> Base.encode16(case: :lower),
      schema_version: 2,
      thumbnail: %{version: 1, blocks: [%{type: "paragraph", text: "Private draft"}]}
    }

    assert {:ok, %{article: draft}} =
             CMS.create_article(
               community,
               :post,
               %{title: "Private draft", body_bag: body},
               owner,
               command_id: Ecto.UUID.generate()
             )

    binding =
      Repo.get_by!(CMS.Model.ArticleBinding, article_id: draft.id, community_id: community.id)

    {:ok, %{token: token}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "public content",
        [%{community_id: community.id, permissions: @public_reads}],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    request = fn name, variables ->
      %{query: public_document(name, variables, selection(name)), variables: variables}
    end

    info = request.("community", %{slug: community.slug, incViews: false})

    assert %{
             "data" => %{
               "community" => %{"slug" => slug, "title" => title, "threads" => threads}
             }
           } =
             measure_graphql_sql(:mcp_public_community, fn -> mcp_request(token, info) end)
             |> json_response(200)

    assert slug == community.slug
    assert title == community.title
    assert "POST" in threads

    assert %{"data" => %{"community" => %{"slug" => ^slug}}} =
             conn |> post("/graphql", info) |> json_response(200)

    for {thread, article} <- public do
      variables = %{
        community: community.slug,
        thread: thread |> Atom.to_string() |> String.upcase()
      }

      root = Atom.to_string(thread)
      page_root = root <> "Page"

      page =
        request.(page_root, %{filter: %{community: community.slug}, pagi: %{offset: %{size: 10}}})

      detail =
        request.(root, %{article: Map.put(variables, :innerId, to_string(article.inner_id))})

      assert %{"data" => %{^page_root => %{"entries" => [summary]}}} =
               measure_graphql_sql({:mcp_public_list, thread}, fn -> mcp_request(token, page) end)
               |> json_response(200)

      assert summary["title"] == article.title
      assert summary["innerId"] == to_string(article.inner_id)

      assert %{"data" => %{^root => item}} =
               measure_graphql_sql({:mcp_public_detail, thread}, fn ->
                 mcp_request(token, detail)
               end)
               |> json_response(200)

      assert item["title"] == article.title
      assert item["innerId"] == summary["innerId"]
      assert is_binary(item["body"]["markdown"])

      assert mcp_request(token, put_in(page.variables.filter.community, other.slug)).status == 403

      assert mcp_request(token, put_in(detail.variables.article.community, other.slug)).status ==
               403
    end

    assert json_response(mcp_request(token, put_in(info.variables.slug, other.slug)), 403)

    assert is_nil(binding.inner_id)

    draft_request =
      request.("post", %{article: %{community: community.slug, thread: "POST", innerId: draft.id}})

    assert %{"errors" => [_ | _]} = json_response(mcp_request(token, draft_request), 200)

    for id <- [foreign.inner_id + 100_000] do
      missing =
        request.("post", %{
          article: %{community: community.slug, thread: "POST", innerId: to_string(id)}
        })

      assert %{"errors" => [_ | _]} =
               mcp_request(token, missing) |> json_response(200)
    end

    %{"token" => analysis_only} = issue(conn, community, "MCP")
    assert_denied_field(mcp_request(analysis_only, info))

    oversized =
      request.("postPage", %{
        filter: %{community: community.slug},
        pagi: %{offset: %{size: 21}}
      })

    assert %{"errors" => [_ | _]} = json_response(mcp_request(token, oversized), 200)
  end

  test "MCP exposes public comment paths and published User Tickets", ~m(community owner)a do
    {:ok, other} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article.inner_id,
        mock_comment("Public comment"),
        owner,
        Ecto.UUID.generate()
      )

    {:ok, replier} = db_insert(:user)

    {:ok, reply} =
      CMS.Comments.reply_comment(
        comment,
        mock_comment("Public reply"),
        replier,
        Ecto.UUID.generate()
      )

    {:ok, ticket} =
      CMS.create_ticket_from_post(
        community,
        article.id,
        %{title: "Public ticket", digest: "Published summary"},
        owner,
        Ecto.UUID.generate()
      )

    {:ok, %{token: token}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "public comments and tickets",
        [
          %{
            community_id: community.id,
            permissions: Map.put(@public_reads, "ticket.read_internal", true)
          }
        ],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    request = fn name, variables ->
      %{query: public_document(name, variables, selection(name)), variables: variables}
    end

    read = fn name, variables ->
      measure_graphql_sql(name, fn -> mcp_request(token, request.(name, variables)) end)
      |> json_response(200)
    end

    base = %{community: community.slug, thread: "POST", innerId: to_string(article.inner_id)}
    comment_vars = %{comment: %{article: base, innerId: to_string(comment.inner_id)}}

    assert %{"data" => %{"articleStats" => [%{"innerId" => stats_id}]}} =
             read.("articleStats", %{
               community: community.slug,
               thread: "POST",
               innerIds: [base.innerId]
             })

    assert stats_id == base.innerId

    assert %{"data" => %{"commentPage" => %{"entries" => [entry]}}} =
             read.("commentPage", %{article: base, mode: "REPLIES"})

    assert entry["innerId"] == to_string(comment.inner_id)
    assert_default_selection(token, "commentPage", %{article: base})

    assert %{
             "data" => %{
               "commentBody" => %{
                 "innerId" => comment_id,
                 "body" => %{"markdown" => markdown}
               }
             }
           } =
             read.("commentBody", comment_vars)

    assert comment_id == to_string(comment.inner_id)
    assert markdown =~ "Public comment"

    assert %{"data" => %{"commentReplyPage" => %{"entries" => [entry]}}} =
             read.("commentReplyPage", comment_vars)

    assert entry["innerId"] == to_string(reply.inner_id)

    for {name, vars} <- [{"commentPage", %{article: base}}, {"commentReplyPage", comment_vars}] do
      vars = Map.put(vars, :pagi, %{offset: %{size: 10}})

      fields =
        "entries { innerId } pageInfo { groupherType: __typename hasNextPage ... on CursorPageInfo { endCursor } }"

      query = public_document(name, vars, fields)

      assert %{
               "data" => %{
                 ^name => %{"entries" => [_], "pageInfo" => %{"groupherType" => "OffsetPageInfo"}}
               }
             } =
               mcp_request(token, %{query: query, variables: vars}) |> json_response(200)

      stale = put_in(vars, [:pagi, :offset, :configRevision], 999_999)
      assert %{"errors" => [_ | _]} = read.(name, stale)
    end

    assert json_response(
             mcp_request(
               token,
               request.("commentBody", put_in(comment_vars.comment.article.community, other.slug))
             ),
             403
           )

    assert %{"data" => %{"ticketPage" => %{"entries" => []}}} =
             read.("ticketPage", %{community: community.slug})

    {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, owner)

    assert {:ok, _} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Reviewed for public release",
               draft.working_copy_revision,
               draft.lifecycle_version,
               draft.workflow_version,
               owner,
               Ecto.UUID.generate(),
               CMS.Tickets.Publication.preview_anchor(community, ticket.id)
             )

    {:ok, published} = CMS.Tickets.internal_ticket(community, ticket.id, owner)

    assert {:ok, _} =
             CMS.Tickets.ensure_draft(
               community,
               ticket.id,
               published.lifecycle_version,
               owner,
               Ecto.UUID.generate()
             )

    {:ok, current} = CMS.Tickets.internal_ticket(community, ticket.id, owner)

    assert {:ok, _} =
             CMS.Tickets.save_draft(
               community,
               ticket.id,
               %{
                 title: "Private edit",
                 body_bag: mock_body_bag(mock_rich_text("Private draft body"))
               },
               current.working_copy_revision,
               current.lifecycle_version,
               owner,
               Ecto.UUID.generate()
             )

    variables = %{community: community.slug, id: ticket.id}

    query =
      public_document(
        "ticketInternal",
        variables,
        "draftContent { title } publicationPreview plainText"
      )

    assert %{
             "data" => %{
               "ticketInternal" => %{
                 "draftContent" => %{"title" => "Private edit"},
                 "publicationPreview" => preview,
                 "plainText" => private_body
               }
             }
           } =
             json_response(mcp_request(token, %{query: query, variables: variables}), 200)

    assert is_binary(preview)
    assert private_body =~ "Private draft body"

    assert %{"data" => %{"ticketPage" => %{"entries" => [entry]}}} =
             read.("ticketPage", %{community: community.slug})

    assert entry["title"] == "Public ticket"

    assert %{"data" => %{"ticket" => %{"innerId" => number, "title" => "Public ticket"}}} =
             measure_graphql_sql(:public_ticket, fn ->
               mcp_request(token, %{
                 query:
                   "query($community: String!, $innerId: Int!) { ticket(community: $community, innerId: $innerId) { innerId title digest status plainText } }",
                 variables: %{community: community.slug, innerId: published.inner_id}
               })
             end)
             |> json_response(200)

    assert %{"data" => %{"ticket" => %{"plainText" => public_body}}} =
             read.("ticket", %{community: community.slug, innerId: number})

    refute public_body =~ "Private draft body"

    {:ok, %{token: api}} =
      Accounts.create_credential(
        :api,
        owner,
        "mixed",
        [
          %{
            community_id: community.id,
            permissions: %{"ticket.read" => true, "ticket.read_internal" => true}
          }
        ],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    public = "published: ticket(community: $community, innerId: $number) { ...Summary }"
    private = "working: ticketInternal(community: $community, id: $id) { ...Summary ...Details }"
    identity = "self: sessionState { user { login } }"

    for roots <- [[public, private, identity], [identity, private, public]] do
      mixed = """
      query($community: String!, $number: Int!, $id: UUID!) {
        #{Enum.join(roots, " ")}
        forbidden: ticket(community: $community, innerId: $number) { ...Details @skip(if: true) }
      }
      fragment Summary on Ticket { title plainText }
      fragment Details on Ticket { draftContent { title } }
      """

      response =
        credential_request("/graphql", api, %{
          query: mixed,
          variables: Map.put(variables, :number, number)
        })

      assert %{
               "data" => %{
                 "published" => %{"title" => "Public ticket", "plainText" => ^public_body},
                 "working" => %{"draftContent" => %{"title" => "Private edit"}},
                 "self" => %{"user" => %{"login" => login}},
                 "forbidden" => nil
               },
               "errors" => [%{"path" => ["forbidden"]}]
             } = json_response(response, 200)

      assert login == owner.login

      assert Enum.sort(Enum.map(request_events(response), & &1.result)) == [
               "allow",
               "allow",
               "allow",
               "deny"
             ]
    end

    assert_transition_body_boundary(community, owner, ticket.id)

    for selection <- [
          "draftContent { title }",
          "preview: publicationPreview",
          "assignees { user { login } }",
          "sources { id }",
          "... on Ticket { draftContent { title } }"
        ] do
      query =
        "query($community: String!, $innerId: Int!) { ticket(community: $community, innerId: $innerId) { #{selection} } }"

      assert %{"errors" => [_ | _]} =
               json_response(
                 mcp_request(token, %{
                   query: query,
                   variables: %{community: community.slug, innerId: published.inner_id}
                 }),
                 200
               )
    end

    query = """
    query($community: String!, $innerId: Int!) {
      ticket(community: $community, innerId: $innerId) { ...Private }
    }
    fragment Private on Ticket { preview: publicationPreview }
    """

    variables = %{community: community.slug, innerId: published.inner_id}

    assert %{"errors" => [_ | _]} =
             json_response(mcp_request(token, %{query: query, variables: variables}), 200)

    assert %{"data" => %{"ticketKanban" => columns}} =
             read.("ticketKanban", %{community: community.slug})

    assert Enum.any?(columns, fn {_column, %{"entries" => entries}} ->
             Enum.any?(entries, &(&1["innerId"] == number))
           end)

    assert %{"data" => %{"ticketBoardFeedback" => %{"ticketsCount" => 1}}} =
             read.("ticketBoardFeedback", %{community: community.slug})

    assert %{"data" => %{"ticketTimeline" => %{"entries" => [%{"id" => row_id}]}}} =
             read.("ticketTimeline", %{
               community: community.slug,
               windowStart: "2026-01-01T00:00:00Z",
               windowEnd: "2026-01-02T00:00:00Z",
               unscheduled: true
             })

    assert row_id == to_string(number)

    for name <- ["ticketKanban", "ticketKanbanInternal"] do
      assert_default_selection(token, name, %{community: community.slug})
    end

    assert_default_selection(token, "ticketTimeline", %{
      community: community.slug,
      windowStart: "2026-01-01T00:00:00Z",
      windowEnd: "2026-01-02T00:00:00Z",
      unscheduled: true
    })

    assert %{"data" => %{"ticketFeedbackSources" => %{"entries" => [source]}}} =
             read.("ticketFeedbackSources", %{
               community: community.slug,
               ticketNumber: number,
               pagi: %{offset: %{size: 10}}
             })

    assert %{"sourceType" => "POST", "parentNumber" => article_number} = source
    assert article_number == article.inner_id

    assert %{
             "data" => %{
               "ticketFeedbackSourceTickets" => %{"entries" => [%{"innerId" => ^number}]}
             }
           } =
             read.("ticketFeedbackSourceTickets", %{
               community: community.slug,
               source: Map.take(source, ["sourceType", "sourceRef"]),
               pagi: %{offset: %{size: 10}}
             })

    assert number == published.inner_id
  end

  test "MCP analysis extensions use the current analysis Grant", ~m(conn community owner)a do
    %{"token" => analysis} = issue(conn, community, "MCP")

    {:ok, %{token: content}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "public only",
        [%{community_id: community.id, permissions: @public_reads}],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    assert_default_selection(analysis, "analysisTrendsOverview", %{community: community.slug})

    assert_default_selection(analysis, "analysisTrendPages", %{
      community: community.slug,
      dimension: "PATH"
    })

    for {name, field, dimension} <- [
          {"McpAnalysisWebSummary", "analysisWebSummary", nil},
          {"McpAnalysisActiveVisitors", "analysisActiveVisitors", nil},
          {"McpAnalysisTrendEnvironment", "analysisTrendEnvironment", "BROWSER"},
          {"McpAnalysisTrendLocation", "analysisTrendLocation", "COUNTRY"}
        ] do
      variables = %{community: community.slug}
      variables = if dimension, do: Map.put(variables, :dimension, dimension), else: variables

      request = %{
        query:
          public_document(
            field,
            variables,
            if(field == "analysisActiveVisitors", do: "visitors", else: "status")
          ),
        variables: variables
      }

      result = measure_graphql_sql(name, fn -> mcp_request(analysis, request) end)
      assert %{"data" => %{^field => _}} = json_response(result, 200)
      refute Map.has_key?(json_response(result, 200), "errors")
      assert_denied_field(mcp_request(content, request))
    end
  end

  test "私有文档仅允许有效浏览器成员，公开 API 凭据不继承成员权限",
       ~m(community owner)a do
    alias CMS.Model.DocsTreeNode
    alias GroupherServer.Repo

    {site, doc, _, _} = mock_article(:doc, community, owner)
    page = Repo.get_by!(DocsTreeNode, doc_id: doc.id, stage: :public)
    {:ok, member} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(member)
    browser = put_req_cookie(build_conn(), "groupher-auth.token", session.access_token)

    {:ok, %{token: token}} =
      Accounts.create_credential(
        :api,
        owner,
        "Docs read",
        [%{community_id: site.id, permissions: @public_reads}],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    api = put_req_header(build_conn(), "authorization", "Bearer #{token}")
    vars = %{community: site.slug, collectionId: site.docs_collection_id}

    requests = [
      {"docsCollections", Map.take(vars, [:community]), selection("docsCollections")},
      {"docPublicTree", vars, selection("docPublicTree")},
      {"docCover", vars, selection("docCover")},
      {"docPublicNode", Map.put(vars, :nodeId, page.node_id), "id docId"}
    ]

    read = fn conn, {root, variables, fields} ->
      body = %{query: public_document(root, variables, fields), variables: variables}
      conn |> post("/graphql", body) |> json_response(200)
    end

    for {root, _, _} = request <- Enum.take(requests, 3) do
      assert %{"data" => %{^root => payload}} = read.(api, request)
      assert is_map(payload)
    end

    Repo.insert_all(
      "private_communities",
      [%{community_id: site.id, boundary: 1, operation_ref: Ecto.UUID.bingenerate()}],
      prefix: "cms"
    )

    Repo.insert_all(
      "private_community_members",
      [
        %{
          community_id: site.id,
          user_id: member.id,
          opened_boundary: 1,
          opened_operation_ref: Ecto.UUID.bingenerate()
        }
      ],
      prefix: "cms"
    )

    for {root, _, _} = request <- requests do
      assert %{"data" => %{^root => payload}} = read.(browser, request)
      assert is_map(payload)

      for denied <- [build_conn(), api] do
        response = read.(denied, request)
        assert is_nil(get_in(response, ["data", root]))
        assert response["errors"] != nil or response["data"] == %{root => nil}
      end
    end

    assert {1, nil} =
             Repo.update_all(
               from(m in "private_community_members",
                 prefix: "cms",
                 where: m.community_id == ^site.id and m.user_id == ^member.id
               ),
               set: [closed_boundary: 2, closed_operation_ref: Ecto.UUID.bingenerate()]
             )

    for {root, _, _} = request <- requests do
      response = read.(browser, request)
      assert is_nil(get_in(response, ["data", root]))
      assert response["errors"] != nil or response["data"] == %{root => nil}
    end
  end

  test "MCP Docs reads only published navigation in the granted community",
       ~m(community owner)a do
    alias CMS.Model.{CommunityTag, CommunityTagGroup, DocCoverCard, DocsTreeNode}
    alias GroupherServer.Repo
    alias Test.DocsPublicReadFixture

    {_, doc, _, _} = mock_article(:doc, community, owner)
    {:ok, peer} = mock_community(owner)
    {:ok, peer} = CMS.Docs.Collections.ensure_default(peer)
    binding = DocsPublicReadFixture.publish_peer(doc, peer)

    group =
      Repo.get_by!(DocsTreeNode,
        community_id: peer.id,
        collection_id: peer.docs_collection_id,
        stage: :public,
        type: :group
      )

    Repo.insert!(
      DocCoverCard.changeset(%DocCoverCard{}, %{
        community_id: peer.id,
        collection_id: peer.docs_collection_id,
        group_node_id: group.id,
        index: 0,
        appearance: %{"private_fixture" => true}
      })
    )

    tag_group =
      Repo.insert!(
        CommunityTagGroup.changeset(%CommunityTagGroup{}, %{
          thread: :doc,
          title: "Docs labels",
          community_id: peer.id
        })
      )

    tag =
      Repo.insert!(
        CommunityTag.changeset(%CommunityTag{}, %{
          thread: :doc,
          title: "Example tag",
          slug: "example-tag",
          color: :red,
          author_id: doc.author_id,
          community_id: peer.id,
          group_id: tag_group.id
        })
      )

    {:ok, %{token: token}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "Docs publication read",
        [%{community_id: peer.id, permissions: @public_reads}],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    for {operation, field, variables, expected} <- [
          {"docsCollections", "docsCollections", %{},
           %{
             "defaultCollectionId" => peer.docs_collection_id,
             "collections" => [
               %{"id" => peer.docs_collection_id, "slug" => "docs", "title" => "Docs"}
             ]
           }},
          {"communityTagGroups", "communityTagGroups", %{thread: "DOC"},
           [
             %{
               "title" => tag_group.title,
               "tags" => [%{"slug" => tag.slug, "title" => tag.title}]
             }
           ]},
          {"communityTagStats", "communityTagStats", %{thread: "DOC", slug: tag.slug},
           %{"contentsCount" => 0, "todayContentsCount" => 0}}
        ] do
      request = %{
        query:
          public_document(field, Map.put(variables, :community, peer.slug), selection(field)),
        variables: Map.put(variables, :community, peer.slug)
      }

      assert %{"data" => %{^field => ^expected}} =
               measure_graphql_sql(operation, fn -> mcp_request(token, request) end)
               |> json_response(200)

      assert json_response(
               mcp_request(token, put_in(request.variables.community, community.slug)),
               403
             )
    end

    variables = %{community: peer.slug, collectionId: peer.docs_collection_id}

    for root <- ["docPublicTree", "docCover"] do
      request = %{query: public_document(root, variables, selection(root)), variables: variables}

      assert %{"data" => %{^root => payload}} =
               measure_graphql_sql(root, fn -> mcp_request(token, request) end)
               |> json_response(200)

      path = "/#{peer.slug}/doc/#{binding.inner_id}"

      case root do
        "docPublicTree" ->
          assert %{"tabs" => [%{"groups" => [%{"pages" => [page]} = group_row]} = tab]} = payload
          assert group_row["parentNodeId"] == tab["id"]
          assert page["parentNodeId"] == group_row["id"]
          assert String.starts_with?(page["href"], path)

        "docCover" ->
          assert %{"cards" => [%{"items" => [%{"href" => href}]}]} =
                   payload

          assert String.starts_with?(href, path)
          refute Jason.encode!(payload) =~ "private_fixture"
      end

      assert json_response(
               mcp_request(token, put_in(request.variables.community, community.slug)),
               403
             )
    end
  end

  test "MCP internal Ticket reads require an independent Grant and current Passport",
       ~m(conn community owner)a do
    alias Accounts.Model.CredentialGrant
    alias CMS.Model.CommunityAdmin

    {:ok, author} = db_insert(:user)
    {_, post, _, _} = mock_article(:post, community, author)

    {:ok, ticket} =
      CMS.create_ticket_from_post(
        community,
        post.id,
        %{title: "Private workflow fixture"},
        owner,
        Ecto.UUID.generate()
      )

    {:ok, %{token: internal, credential: credential}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "Private ticket reads",
        [%{community_id: community.id, permissions: %{"ticket.read_internal" => true}}],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    %{"token" => analysis} = issue(conn, community, "MCP")

    for selection <- [
          "entries { id title }",
          "entries { id assignees { user { login } } } pageInfo { ... on OffsetPageInfo { size } }"
        ] do
      query =
        "query($community: String!) { result: ticketPageInternal(community: $community) { #{selection} } }"

      request = %{query: query, variables: %{community: community.slug}}
      result = measure_graphql_sql(:internal_page, fn -> mcp_request(internal, request) end)

      assert %{"data" => %{"result" => %{"entries" => [%{"id" => id}]}}} =
               json_response(result, 200)

      assert id == ticket.id
      assert_denied_field(mcp_request(analysis, request))
    end

    for args <- [
          "filter: {priority: 1}",
          "pagi: {offset: {size: 21}}",
          "pagi: {cursor: {first: 5}}"
        ] do
      query =
        "{ ticketPageInternal(community: \"#{community.slug}\", #{args}) { entries { id } } }"

      assert %{"errors" => [_ | _]} = json_response(mcp_request(internal, %{query: query}), 200)
    end

    for {operation, root, variables} <- [
          {"ticketInternal", "ticketInternal", %{id: ticket.id}},
          {"ticketSearch", "ticketSearch", %{query: "Private"}},
          {"ticketKanbanInternal", "ticketKanbanInternal", %{}},
          {"ticketDependenciesInternal", "ticketDependenciesInternal", %{id: ticket.id}}
        ] do
      request = %{
        query:
          public_document(
            operation,
            Map.put(variables, :community, community.slug),
            selection(operation)
          ),
        variables: Map.put(variables, :community, community.slug)
      }

      result = measure_graphql_sql(operation, fn -> mcp_request(internal, request) end)
      assert %{"data" => %{^root => payload}} = json_response(result, 200)
      refute Map.has_key?(json_response(result, 200), "errors")

      if operation == "ticketDependenciesInternal" do
        assert [] = payload
      else
        assert Jason.encode!(payload) =~ ticket.id
      end

      assert_denied_field(mcp_request(analysis, request))
    end

    Repo.get_by!(CommunityAdmin, user_id: owner.id, community_id: community.id)
    |> Ecto.Changeset.change(is_lord: false, permissions: %{})
    |> Repo.update!()

    grant =
      Repo.get_by!(CredentialGrant, credential_id: credential.id, community_id: community.id)

    assert grant.permissions == %{"ticket.read_internal" => true}

    request = %{
      query: public_document("ticketInternal", %{community: community.slug, id: ticket.id}, "id"),
      variables: %{community: community.slug, id: ticket.id}
    }

    assert_denied_field(mcp_request(internal, request))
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
  end

  test "44 个正式查询使用生成工具默认选集，API 与手动 MCP 返回一致", ~m(community owner)a do
    catalog = Path.expand("../../../../packages/contracts/mcp/tools.contract.json", __DIR__)
    tools = catalog |> File.read!() |> Jason.decode!() |> Map.fetch!("tools")
    reads = Enum.filter(tools, &(&1["effect"] == "read"))
    assert length(reads) == 44

    permissions = Map.new(Enum.flat_map(reads, & &1["requiredActions"]), &{&1, true})

    tokens =
      for mode <- [:api, :mcp] do
        {:ok, credential} =
          Accounts.create_credential(
            mode,
            owner,
            "reads",
            [%{community_id: community.id, permissions: permissions}],
            DateTime.add(DateTime.utc_now(), 3600),
            Ecto.UUID.generate()
          )

        credential.token
      end

    articles =
      for thread <- [:post, :blog, :doc, :changelog], into: %{} do
        {_, article, _, _} = mock_article(thread, community, owner)
        {to_string(thread), article}
      end

    {:ok, site} = CMS.Docs.Collections.default(community)
    post = articles["post"]
    {:ok, tag} = db_insert(:community_tag, %{community: community, thread: :post})

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        post.inner_id,
        mock_comment("Public comment"),
        owner,
        Ecto.UUID.generate()
      )

    {:ok, ticket} =
      CMS.create_ticket_from_post(
        community,
        post.id,
        %{title: "Public ticket"},
        owner,
        Ecto.UUID.generate()
      )

    {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, owner)

    {:ok, _} =
      CMS.Tickets.publish(
        community,
        ticket.id,
        "Review",
        draft.working_copy_revision,
        draft.lifecycle_version,
        draft.workflow_version,
        owner,
        Ecto.UUID.generate(),
        CMS.Tickets.Publication.preview_anchor(community, ticket.id)
      )

    {:ok, ticket} = CMS.Tickets.internal_ticket(community, ticket.id, owner)

    for tool <- reads do
      name = tool["title"]
      thread = if Map.has_key?(articles, name), do: name, else: "post"

      path = %{
        community: community.slug,
        thread: String.upcase(thread),
        innerId: to_string(articles[thread].inner_id)
      }

      dimension =
        case name do
          "analysisTrendPages" -> "PATH"
          "analysisTrendSources" -> "REFERRER"
          "analysisTrendEnvironment" -> "BROWSER"
          "analysisTrendLocation" -> "COUNTRY"
          _ -> nil
        end

      params = %{
        "collectionId" => site.docs_collection_id,
        "community" => community.slug,
        "slug" => if(name == "community", do: community.slug, else: tag.slug),
        "thread" => "POST",
        "innerIds" => [path.innerId],
        "dimension" => dimension,
        "article" => path,
        "comment" => %{article: path, innerId: to_string(comment.inner_id)},
        "filter" => %{community: community.slug},
        "query" => "Public",
        "innerId" => ticket.inner_id,
        "id" => ticket.id,
        "postId" => post.id,
        "source" => %{sourceType: "POST", sourceRef: to_string(post.inner_id)},
        "from" => "2026-01-01T00:00:00Z",
        "until" => "2026-01-02T00:00:00Z",
        "windowStart" => "2026-01-01T00:00:00Z",
        "windowEnd" => "2026-01-02T00:00:00Z"
      }

      variables = Map.take(params, tool["inputSchema"]["required"] || [])

      variables =
        if name == "community", do: Map.put(variables, "incViews", false), else: variables

      query = public_document(name, variables, tool["defaultSelection"])

      results =
        for {route, token} <- Enum.zip(["/graphql", "/mcp/graphql"], tokens) do
          result =
            credential_request(route, token, %{query: query, variables: variables})
            |> json_response(200)

          refute result["errors"], "#{route} #{name}: #{inspect(result["errors"])}"
          assert %{"data" => %{^name => value}} = result
          if name != "analysisActiveVisitors", do: refute(is_nil(value), name)
          value
        end

      case results do
        [%{"range" => first} = api, %{"range" => second} = mcp] ->
          assert Map.delete(api, "range") == Map.delete(mcp, "range"), name
          assert first["days"] == second["days"]

          assert String.to_integer(first["endAt"]) - String.to_integer(first["startAt"]) ==
                   String.to_integer(second["endAt"]) - String.to_integer(second["startAt"])

        [api, mcp] ->
          assert api == mcp, name
      end
    end
  end

  test "正式写根在 API 与手动 MCP 逐项检验授权、重放和副作用", ~m(community owner)a do
    alias CMS.Model.CommandReceipt
    previous = Application.get_env(:groupher_server, :mcp_manual_commands_enabled)
    Application.put_env(:groupher_server, :mcp_manual_commands_enabled, true)

    on_exit(fn ->
      Application.put_env(:groupher_server, :mcp_manual_commands_enabled, previous)
    end)

    operations = GroupherServerWeb.Schema.PublicContract.operations(GroupherServerWeb.Schema)
    writes = for {{:mutation, _}, op} <- operations, do: op.action
    assert length(writes) == 16

    for {mode, route} <- [api: "/graphql", mcp: "/mcp/graphql"] do
      create = fn permissions ->
        {:ok, result} =
          Accounts.create_credential(
            mode,
            owner,
            "writes",
            [%{community_id: community.id, permissions: permissions}],
            DateTime.add(DateTime.utc_now(), 3600),
            Ecto.UUID.generate()
          )

        result.token
      end

      writer = create.(Map.new(writes, &{&1, true}))
      reader = create.(%{"post.read" => true})
      {_, post, _, _} = mock_article(:post, community, owner)
      {_, extra, _, _} = mock_article(:post, community, owner)
      {:ok, tag} = db_insert(:community_tag, %{community: community, thread: :post})

      execute = fn name, input, selection ->
        id = Ecto.UUID.generate()
        vars = Map.merge(input, %{community: community.slug, commandId: id})
        receipt = from(r in CommandReceipt, where: r.command_id == ^id)
        request = %{query: public_document(name, vars, selection), variables: vars}
        assert_denied_field(credential_request(route, reader, request))
        refute Repo.exists?(receipt)
        response = credential_request(route, writer, request) |> json_response(200)

        assert %{"data" => %{^name => result}, "extensions" => %{"command" => "committed"}} =
                 response

        assert %{"data" => %{^name => ^result}, "extensions" => %{"command" => "committed"}} =
                 credential_request(route, writer, request) |> json_response(200)

        assert Repo.aggregate(receipt, :count) == 1
        result
      end

      ticket =
        execute.(
          "createTicketFromPost",
          %{postId: post.id, title: "Common contract"},
          "id workflowVersion"
        )

      id = ticket["id"]
      {:ok, before} = CMS.internal_ticket(community, id, owner)

      {:ok, _} =
        CMS.Tickets.publish(
          community,
          id,
          "Review",
          before.working_copy_revision,
          before.lifecycle_version,
          before.workflow_version,
          owner,
          Ecto.UUID.generate(),
          CMS.Tickets.Publication.preview_anchor(community, id)
        )

      {:ok, current} = CMS.internal_ticket(community, id, owner)

      execute.(
        "ensureTicketDraft",
        %{id: id, expectedLifecycleVersion: current.lifecycle_version},
        "id"
      )

      {:ok, second} =
        CMS.Tickets.create_from_post(
          community,
          extra.id,
          %{title: "Dependency"},
          owner,
          Ecto.UUID.generate()
        )

      case_body = mock_body_bag(mock_rich_text("Case details"))

      {:ok, case_ticket} =
        CMS.Tickets.create_case(
          community,
          %{title: "Shared fix", body_bag: case_body},
          owner,
          Ecto.UUID.generate()
        )

      member = %{
        caseId: case_ticket.id,
        ticketId: id,
        expectedWorkflowVersion: case_ticket.workflow_version
      }

      added = execute.("addTicketCaseMember", member, "id workflowVersion")

      version = fn id ->
        {:ok, ticket} = CMS.internal_ticket(community, id, owner)
        ticket.workflow_version
      end

      worker =
        execute.(
          "createWorkerTicket",
          %{parentId: id, title: "Worker", expectedWorkflowVersion: version.(id)},
          "id"
        )

      linked =
        execute.(
          "addTicketCaseWorker",
          %{
            caseId: case_ticket.id,
            workerId: worker["id"],
            expectedWorkflowVersion: added["workflowVersion"]
          },
          "id workflowVersion"
        )

      execute.(
        "removeTicketCaseMember",
        %{member | expectedWorkflowVersion: linked["workflowVersion"]},
        "id"
      )

      for {name, arguments} <- [
            {"transitionTicket", %{id: id, status: "WIP"}},
            {"moveTicket", %{id: id, rank: 450}},
            {"updateTicket", %{id: id, priority: 2}},
            {"setTicketDependency",
             %{
               id: id,
               predecessorId: second.id,
               predecessorEndpoint: "START",
               successorEndpoint: "FINISH",
               present: true
             }},
            {"setTicketAssignees", %{ticketId: id, assigneeLogins: [owner.login]}},
            {"setTicketTags", %{ticketId: id, tagIds: [tag.id]}},
            {"setTicketFacets", %{ticketId: id, facets: [%{key: "module", value: "search"}]}},
            {"addTicketUpdate", %{id: id, body: "Internal progress", visibility: "INTERNAL"}}
          ] do
        execute.(
          name,
          Map.put(arguments, :expectedWorkflowVersion, version.(id)),
          "id workflowVersion"
        )
      end

      source = %{parentThread: "POST", parentNumber: extra.inner_id}

      execute.(
        "linkTicketSource",
        %{ticketId: id, type: "POST", sourcePath: source, expectedWorkflowVersion: version.(id)},
        "id"
      )

      {:ok, current} = CMS.internal_ticket(community, id, owner)
      source_link = Enum.find(current.sources, &(&1.parent_number == extra.inner_id))

      execute.(
        "unlinkTicketSource",
        %{ticketId: id, sourceId: source_link.id, expectedWorkflowVersion: version.(id)},
        "id"
      )
    end
  end

  test "API 写入只接受单个有效响应键，重新选择字段不重复提交", ~m(conn community owner)a do
    alias CMS.Model.CommandReceipt
    {_, post, _, _} = mock_article(:post, community, owner)

    %{"token" => token} =
      gq_query(conn, @create, %{
        mode: "API",
        name: "write",
        expiresAt: DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 3600)),
        grants: [
          %{community: community.slug, permissions: Jason.encode!(%{"ticket.create" => true})}
        ]
      })

    id = Ecto.UUID.generate()
    variables = %{community: community.slug, postId: post.id, commandId: id, skip: true}
    receipt = from(r in CommandReceipt, where: r.command_id == ^id)

    call = fn selection, values ->
      query =
        "mutation($community: String!, $postId: UUID!, $commandId: UUID!, $skip: Boolean!) { " <>
          selection <> " }"

      credential_request("/graphql", token, %{query: query, variables: values})
      |> json_response(200)
    end

    field = "createTicketFromPost(community: $community, postId: $postId, commandId: $commandId)"

    for selection <- [
          "a: #{field} { id } b: #{field} @skip(if: $skip) { title }",
          "a: #{field} @skip(if: $skip) { id }",
          "a: #{field} { id } b: #{field} @skip(if: $skip) { plainText }"
        ] do
      input =
        if String.contains?(selection, "b:") and not String.contains?(selection, "plainText"),
          do: %{variables | skip: false},
          else: variables

      assert %{"errors" => [_ | _], "extensions" => %{"command" => "rejected"}} =
               call.(selection, input)

      refute Repo.exists?(receipt)
    end

    assert %{
             "data" => %{"a" => %{"id" => ticket_id, "title" => _}},
             "extensions" => %{"command" => "committed"}
           } =
             call.(
               "a: #{field} { id } ... on RootMutationType { a: #{field} @include(if: $skip) { title } }",
               variables
             )

    assert %{
             "data" => %{"a" => %{"id" => ^ticket_id}},
             "extensions" => %{"command" => "committed"}
           } =
             call.("a: #{field} @include(if: $skip) { id publicationState }", variables)

    assert Repo.aggregate(receipt, :count) == 1

    assert %{"errors" => [_ | _], "extensions" => %{"command" => "rejected"}} =
             call.("a: #{field} @include(if: $skip) { id plainText }", variables)

    assert Repo.aggregate(receipt, :count) == 1
  end

  test "manual MCP draft command is opt-in, scoped and replayable", ~m(conn community owner)a do
    alias CMS.Model.CommandReceipt

    key = :mcp_manual_commands_enabled
    original = Application.fetch_env(:groupher_server, key)

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    {:ok, author} = db_insert(:user)
    {_, post, _, _} = mock_article(:post, community, author)
    {:ok, other} = mock_community(owner)
    command_id = Ecto.UUID.generate()

    {:ok, %{token: reader}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "public to internal chain",
        [
          %{
            community_id: community.id,
            permissions: Map.put(@public_reads, "ticket.read_internal", true)
          }
        ],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    article_variables = %{
      article: %{community: community.slug, thread: "POST", innerId: to_string(post.inner_id)}
    }

    assert %{"data" => %{"post" => %{"id" => post_id}}} =
             json_response(
               mcp_request(reader, %{
                 query:
                   "query($article: ArticlePathInput!) { post(article: $article) { id title } }",
                 variables: article_variables
               }),
               200
             )

    assert post_id == post.id

    request = %{
      query:
        "mutation($community: String!, $postId: UUID!, $commandId: UUID!, $title: String) { createTicketFromPost(community: $community, postId: $postId, commandId: $commandId, title: $title) { id publicationState } }",
      variables: %{
        community: community.slug,
        postId: post_id,
        commandId: command_id,
        title: "MCP draft"
      }
    }

    Application.put_env(:groupher_server, key, true)

    {:ok, %{token: writer}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "draft writer",
        [
          %{
            community_id: community.id,
            permissions: %{
              "ticket.create" => true,
              "ticket.transition" => true,
              "ticket.update" => true,
              "ticket.assign" => true,
              "ticket.link_source" => true
            }
          }
        ],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    Application.put_env(:groupher_server, key, false)
    assert json_response(mcp_request(writer, request), 403)
    refute Repo.exists?(from(receipt in CommandReceipt, where: receipt.command_id == ^command_id))

    Application.put_env(:groupher_server, key, true)
    %{"token" => analysis} = issue(conn, community, "MCP")
    assert_denied_field(mcp_request(analysis, request))

    assert json_response(
             mcp_request(writer, put_in(request.variables.community, other.slug)),
             403
           )

    for forbidden <- ["updates { body }", "assignees { user { login } }", "sources { id }"] do
      hidden = %{request | query: String.replace(request.query, "id publicationState", forbidden)}

      assert %{"errors" => [_ | _], "extensions" => %{"command" => "rejected"}} =
               json_response(mcp_request(writer, hidden), 200)
    end

    refute Repo.exists?(from(receipt in CommandReceipt, where: receipt.command_id == ^command_id))

    first = measure_graphql_sql(:mcp_ticket_draft, fn -> mcp_request(writer, request) end)

    assert %{"data" => %{"createTicketFromPost" => %{"id" => id, "publicationState" => "DRAFT"}}} =
             json_response(first, 200)

    assert %{"extensions" => %{"command" => "committed"}} = json_response(first, 200)

    assert %{"errors" => [_ | _], "extensions" => %{"command" => "failed"}} =
             json_response(
               mcp_request(writer, put_in(request.variables.title, "Different title")),
               200
             )

    assert %{"errors" => [_ | _], "extensions" => %{"command" => "rejected"}} =
             json_response(
               mcp_request(writer, %{
                 request
                 | query:
                     String.replace(
                       request.query,
                       "id publicationState",
                       "draftContent { title }"
                     )
               }),
               200
             )

    changed = %{request | query: String.replace(request.query, "id publicationState", "title")}

    assert %{
             "data" => %{"createTicketFromPost" => %{"title" => "MCP draft"}},
             "extensions" => %{"command" => "committed"}
           } =
             json_response(mcp_request(writer, changed), 200)

    assert %{"data" => %{"postTicketLinksInternal" => [%{"id" => ^id}]}} =
             json_response(
               mcp_request(reader, %{
                 query:
                   "query($community: String!, $postId: UUID!) { postTicketLinksInternal(community: $community, postId: $postId) { id } }",
                 variables: %{community: community.slug, postId: post_id}
               }),
               200
             )

    replay = measure_graphql_sql(:mcp_ticket_draft_replay, fn -> mcp_request(writer, request) end)
    assert %{"data" => %{"createTicketFromPost" => %{"id" => ^id}}} = json_response(replay, 200)

    assert Repo.aggregate(
             from(receipt in CommandReceipt, where: receipt.command_id == ^command_id),
             :count
           ) == 1

    update =
      "mutation($community: String!, $id: UUID!, $commandId: UUID!, $visibility: TicketUpdateVisibilityEnum!, $expectedWorkflowVersion: Int!) { addTicketUpdate(community: $community, id: $id, commandId: $commandId, body: \"internal\", visibility: $visibility, expectedWorkflowVersion: $expectedWorkflowVersion) { workflowVersion } }"

    invalid_id = Ecto.UUID.generate()

    invalid = %{
      query: update,
      variables: %{
        community: community.slug,
        id: id,
        commandId: invalid_id,
        visibility: "PUBLIC",
        expectedWorkflowVersion: 1
      }
    }

    for attempt <- [
          invalid,
          %{
            invalid
            | query:
                update
                |> String.replace("$visibility: TicketUpdateVisibilityEnum!, ", "")
                |> String.replace("visibility: $visibility", "visibility: PUBLIC"),
              variables: Map.delete(invalid.variables, :visibility)
          }
        ] do
      assert %{"errors" => [_ | _], "extensions" => %{"command" => "rejected"}} =
               json_response(mcp_request(writer, attempt), 200)

      refute Repo.exists?(
               from(receipt in CommandReceipt, where: receipt.command_id == ^invalid_id)
             )
    end

    for {operation, root, type, variables} <- [
          {"McpCreateWorkerTicket", "createWorkerTicket", "WORKER",
           %{parentId: id, expectedWorkflowVersion: 1, title: "Private worker"}}
        ] do
      variables =
        Map.merge(variables, %{community: community.slug, commandId: Ecto.UUID.generate()})

      request = %{query: public_document(root, variables, selection(root)), variables: variables}

      first = measure_graphql_sql(operation, fn -> mcp_request(writer, request) end)

      assert %{"data" => %{^root => %{"id" => created, "type" => ^type}}} =
               json_response(first, 200)

      assert %{"data" => %{^root => %{"id" => ^created}}} =
               mcp_request(writer, request) |> json_response(200)

      assert_denied_field(mcp_request(analysis, request))
    end

    for {operation, root, variables, expected} <- [
          {"McpTransitionTicket", "transitionTicket", %{status: "WIP"}, %{"status" => "WIP"}},
          {"McpMoveTicket", "moveTicket", %{rank: 450}, %{"rank" => 450}},
          {"McpUpdateTicket", "updateTicket", %{priority: 2}, %{"priority" => 2}},
          {"McpUpdateTicket", "updateTicket",
           %{plannedStartAt: "2030-01-01T00:00:00Z", plannedEndAt: "2030-01-02T00:00:00Z"},
           %{"plannedStartAt" => "2030-01-01T00:00:00Z", "plannedEndAt" => "2030-01-02T00:00:00Z"}},
          {"McpUpdateTicket", "updateTicket", %{plannedStartAt: nil, plannedEndAt: nil},
           %{"plannedStartAt" => nil, "plannedEndAt" => nil, "priority" => 2}}
        ] do
      {:ok, current} = CMS.internal_ticket(community, id, owner)

      variables =
        Map.merge(variables, %{
          id: id,
          community: community.slug,
          commandId: Ecto.UUID.generate(),
          expectedWorkflowVersion: current.workflow_version
        })

      request = %{query: public_document(root, variables, selection(root)), variables: variables}

      updated = measure_graphql_sql(operation, fn -> mcp_request(writer, request) end)

      assert %{"data" => %{^root => %{"id" => ^id, "workflowVersion" => version} = ticket}} =
               json_response(updated, 200)

      assert Map.take(ticket, Map.keys(expected)) == expected
      assert version > current.workflow_version

      assert %{"data" => %{^root => %{"id" => ^id, "workflowVersion" => ^version}}} =
               mcp_request(writer, request) |> json_response(200)

      stale = put_in(request.variables.commandId, Ecto.UUID.generate())
      assert %{"errors" => [_ | _]} = mcp_request(writer, stale) |> json_response(200)
      assert_denied_field(mcp_request(analysis, request))
    end

    {:ok, tag} = db_insert(:community_tag, %{community: community, thread: :post})
    {:ok, wrong_thread_tag} = db_insert(:community_tag, %{community: community, thread: :blog})
    {:ok, foreign_tag} = db_insert(:community_tag, %{community: other, thread: :post})

    for invalid <- [wrong_thread_tag, foreign_tag] do
      {:ok, current} = CMS.internal_ticket(community, id, owner)
      command_id = Ecto.UUID.generate()

      request = %{
        query:
          public_document(
            "setTicketTags",
            %{community: "", commandId: "", ticketId: "", expectedWorkflowVersion: 1, tagIds: []},
            "id"
          ),
        variables: %{
          community: community.slug,
          commandId: command_id,
          ticketId: id,
          expectedWorkflowVersion: current.workflow_version,
          tagIds: [invalid.id]
        }
      }

      assert %{"errors" => [_ | _]} = mcp_request(writer, request) |> json_response(200)

      refute Repo.exists?(
               from(receipt in CommandReceipt, where: receipt.command_id == ^command_id)
             )
    end

    for {operation, _tool, root, target, changes, expected} <- [
          {"McpSetTicketAssignees", "set_ticket_assignees", "setTicketAssignees", :ticketId,
           %{assigneeLogins: [owner.login]},
           %{"assignees" => [%{"user" => %{"login" => owner.login}}]}},
          {"McpSetTicketTags", "set_ticket_tags", "setTicketTags", :ticketId, %{tagIds: [tag.id]},
           %{"tags" => [%{"id" => tag.id, "slug" => tag.slug}]}},
          {"McpSetTicketFacets", "set_ticket_facets", "setTicketFacets", :ticketId,
           %{facets: [%{key: "module", value: "search"}]},
           %{"facets" => [%{"key" => "module", "value" => "search"}]}},
          {"McpAddInternalTicketUpdate", "add_ticket_update", "addTicketUpdate", :id,
           %{body: "Internal progress for review"}, nil}
        ] do
      {:ok, current} = CMS.internal_ticket(community, id, owner)
      command_id = Ecto.UUID.generate()

      variables =
        Map.merge(changes, %{
          target => id,
          community: community.slug,
          commandId: command_id,
          expectedWorkflowVersion: current.workflow_version
        })

      {document, variables} =
        if operation == "McpAddInternalTicketUpdate" do
          {String.replace(
             update,
             ["body: \"internal\""],
             "body: \"Internal progress for review\""
           )
           |> String.replace(
             "{ workflowVersion }",
             "{ id workflowVersion updates { id body visibility supersedesId } }"
           ), variables |> Map.delete(:body) |> Map.put(:visibility, "INTERNAL")}
        else
          {public_document(root, variables, selection(root)), variables}
        end

      command = %{query: document, variables: variables}

      update = measure_graphql_sql(operation, fn -> mcp_request(writer, command) end)
      payload = json_response(update, 200)

      assert %{^root => %{"id" => ^id, "workflowVersion" => version} = first} =
               payload["data"]

      assert version > current.workflow_version

      expected =
        if expected do
          expected
        else
          assert [
                   %{
                     "id" => update_id,
                     "body" => "Internal progress for review",
                     "visibility" => "INTERNAL",
                     "supersedesId" => nil
                   }
                 ] = first["updates"]

          %{
            "updates" => [
              %{
                "id" => update_id,
                "body" => "Internal progress for review",
                "visibility" => "INTERNAL",
                "supersedesId" => nil
              }
            ]
          }
        end

      assert Map.take(first, Map.keys(expected)) == expected

      assert %{"data" => %{^root => ^first}} = json_response(mcp_request(writer, command), 200)

      assert Repo.aggregate(
               from(receipt in CommandReceipt, where: receipt.command_id == ^command_id),
               :count
             ) == 1

      assert %{"data" => %{"ticketInternal" => readback}} =
               json_response(
                 mcp_request(reader, %{
                   query:
                     public_document(
                       "ticketInternal",
                       %{community: community.slug, id: id},
                       "id workflowVersion assignees { user { login } } tags { id slug } facets { key value } updates { id body visibility supersedesId }"
                     ),
                   variables: %{community: community.slug, id: id}
                 }),
                 200
               )

      assert Map.take(readback, Map.keys(expected)) == expected
      assert_denied_field(mcp_request(analysis, command))
    end

    {_, source, _, _} = mock_article(:post, community, author)
    {:ok, current} = CMS.internal_ticket(community, id, owner)

    link = %{
      query:
        public_document(
          "linkTicketSource",
          %{
            community: "",
            commandId: "",
            ticketId: "",
            expectedWorkflowVersion: 1,
            type: "",
            sourcePath: %{}
          },
          "sources { id parentNumber } workflowVersion"
        ),
      variables: %{
        community: community.slug,
        ticketId: id,
        type: "POST",
        sourcePath: %{parentThread: "POST", parentNumber: source.inner_id},
        expectedWorkflowVersion: current.workflow_version,
        commandId: Ecto.UUID.generate()
      }
    }

    assert %{
             "data" => %{
               "linkTicketSource" => %{"sources" => sources, "workflowVersion" => linked_version}
             }
           } =
             measure_graphql_sql(:mcp_ticket_link, fn -> mcp_request(writer, link) end)
             |> json_response(200)

    linked = Enum.find(sources, &(&1["parentNumber"] == source.inner_id))
    assert %{"id" => linked_id} = linked

    unlink = %{
      query:
        public_document(
          "unlinkTicketSource",
          %{community: "", commandId: "", ticketId: "", expectedWorkflowVersion: 1, sourceId: ""},
          "workflowVersion"
        ),
      variables: %{
        community: community.slug,
        ticketId: id,
        sourceId: linked_id,
        expectedWorkflowVersion: linked_version,
        commandId: Ecto.UUID.generate()
      }
    }

    assert %{"data" => %{"unlinkTicketSource" => %{"workflowVersion" => version}}} =
             measure_graphql_sql(:mcp_ticket_unlink, fn -> mcp_request(writer, unlink) end)
             |> json_response(200)

    assert version > linked_version
    {:ok, reloaded} = CMS.internal_ticket(community, id, owner)
    refute Enum.any?(reloaded.sources, &(to_string(&1.id) == linked_id))

    changed = put_in(request.variables.title, "Different intent")
    assert %{"errors" => [_ | _]} = mcp_request(writer, changed) |> json_response(200)

    CMS.Model.CommunityAdmin
    |> Repo.get_by!(user_id: owner.id, community_id: community.id)
    |> Ecto.Changeset.change(is_lord: false, permissions: %{})
    |> Repo.update!()

    assert {:ok, %{grants: [grant]}} = Accounts.verify_mcp_credential(writer)
    assert grant.permissions["ticket.create"]
    rejected_id = Ecto.UUID.generate()
    assert_denied_field(mcp_request(writer, put_in(request.variables.commandId, rejected_id)))
    refute Repo.get_by(CommandReceipt, command_id: rejected_id)
  end

  test "MCP monitor summaries require the matching community grant", ~m(conn community owner)a do
    %{"token" => analysis} = issue(conn, community, "MCP")
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    first = DateTime.add(now, -86400)

    for {operation, field, permission} <- [
          {"McpCommunityLogsSummary", "communityLogsSummary", "logger.read"},
          {"McpCommunityApiOverview", "communityApiSummary", "api.monitor.read"},
          {"McpCommunityMcpOverview", "communityMcpSummary", "mcp.community.read"}
        ] do
      {:ok, %{token: token}} =
        Accounts.create_credential(
          :mcp,
          owner,
          operation,
          [%{community_id: community.id, permissions: %{permission => true}}],
          DateTime.add(now, 3600),
          Ecto.UUID.generate()
        )

      request = %{
        query:
          public_document(
            field,
            %{community: "", from: "", until: ""},
            "activeTotal sourceHealth { verified }"
          ),
        variables: %{
          community: community.slug,
          from: DateTime.to_iso8601(first),
          until: DateTime.to_iso8601(now)
        }
      }

      result = measure_graphql_sql(operation, fn -> mcp_request(token, request) end)

      assert %{"data" => %{^field => %{"activeTotal" => count, "sourceHealth" => health}}} =
               json_response(result, 200)

      assert is_integer(count) and is_boolean(health["verified"])
      assert_denied_field(mcp_request(analysis, request))
    end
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
          {:field_denied, %{query: "{ me { login } }"}, 200, "errors"},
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

  test "credential routes enforce token budget before resolution",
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

      assert Enum.any?(errors, &(&1["message"] == "Token limit exceeded"))
      assert request_events(response) == []
    end

    response = mcp_request(mcp, oversized)
    assert %{"errors" => [_]} = json_response(response, 403)
    assert_event(response, "deny", "operation_not_allowed", nil, String.to_integer(mcp_id), nil)
  end

  test "API 与 MCP 只读权限按资源区分，测试凭据撤销后不能恢复", ~m(community owner)a do
    {:ok, author} = db_insert(:user)
    {_, post, _, _} = mock_article(:post, community, author)
    path = %{community: community.slug, thread: "POST", innerId: to_string(post.inner_id)}
    variables = %{article: path}
    post_request = %{query: public_document("post", variables, "title"), variables: variables}

    comments = %{
      query: public_document("commentPage", variables, "entries { innerId }"),
      variables: variables
    }

    for {mode, route} <- [api: "/graphql", mcp: "/mcp/graphql"] do
      create = fn action ->
        {:ok, result} =
          Accounts.create_credential(
            mode,
            owner,
            "scoped",
            [%{community_id: community.id, permissions: %{action => true}}],
            DateTime.add(DateTime.utc_now(), 3600),
            Ecto.UUID.generate()
          )

        result
      end

      first = create.("post.read")
      second = create.("comment.read")

      assert json_response(credential_request(route, first.token, post_request), 200)["data"][
               "post"
             ]

      assert json_response(credential_request(route, second.token, comments), 200)["data"][
               "commentPage"
             ]

      assert_denied_field(credential_request(route, second.token, post_request))
      assert_denied_field(credential_request(route, first.token, comments))

      assert {:ok, _} =
               Accounts.revoke_credential(first.credential, owner.id, Ecto.UUID.generate())

      assert credential_request(route, first.token, post_request).status == 401

      assert json_response(credential_request(route, second.token, comments), 200)["data"][
               "commentPage"
             ]
    end
  end

  test "API 按响应键隔离社区和选集，拒绝的别名不进入业务读取", ~m(conn community owner)a do
    %{"token" => token} = issue(conn, community, "API")
    {:ok, other} = mock_community(owner)

    request = %{
      query: """
      query Mixed($slug: String!, $other: String!, $skip: Boolean!) {
        good: analysisTrendsOverview(community: $slug) { status }
        ...More
        bad: analysisTrendsOverview(community: $other) { status }
        invalid: analysisTrendsOverview(community: $slug, days: 91) { status }
        hidden: analysisTrendsOverview(community: $slug) @skip(if: $skip) { status }
      }
      fragment More on RootQueryType {
        good: analysisTrendsOverview(community: $slug) { range { days } }
      }
      """,
      variables: %{slug: community.slug, other: other.slug, skip: true}
    }

    response = credential_request("/graphql", token, request)

    assert %{
             "data" => %{"good" => %{"status" => _, "range" => _}, "bad" => nil, "invalid" => nil},
             "errors" => errors
           } = json_response(response, 200)

    assert Enum.sort(Enum.map(errors, & &1["path"])) == [["bad"], ["invalid"]]
    events = request_events(response)

    assert Enum.sort(Enum.map(events, & &1.reason)) == [
             "field_not_allowed",
             "grant_missing",
             "ok"
           ]

    assert Enum.sort(Enum.map(events, & &1.response_key)) ==
             Enum.sort(
               for key <- ~w(good bad invalid),
                   do: Base.encode16(:crypto.hash(:sha256, key), case: :lower)
             )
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
        me { login }
      }
      """,
      variables: %{community: community.slug}
    }

    response = credential_request("/graphql", token, body)

    assert %{
             "data" => %{
               "analysisTrendsOverview" => %{"status" => _},
               "sessionState" => %{"isValid" => true},
               "me" => nil
             },
             "errors" => [%{"path" => ["me"], "extensions" => %{"code" => 4353}}]
           } = json_response(response, 200)

    assert [denied, identity, allowed] = Enum.sort_by(request_events(response), & &1.reason)
    assert identity.action == "identity.read"
    assert identity.result == "allow"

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
            {%{query: "query Unknown { me { login } }"}, 403}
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
          assert_denied_field(credential_request("/graphql", api, %{query: "{ me { login } }"}))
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
      if scenario == :credential_complexity, do: assert(queries == [])

      if scenario in [
           "McpAnalysisActiveVisitors",
           "McpAnalysisWebSummary",
           "McpCommunityLogsSummary"
         ] or
           match?({:overview, _}, scenario) do
        for table <- ["global_passports", "communities_admins"] do
          assert Enum.count(queries, fn {query, _} -> query =~ table end) == 1
        end
      end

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

  defp selection("community"), do: "slug title threads"
  defp selection("communityTagGroups"), do: "title tags { slug title }"
  defp selection("communityTagStats"), do: "contentsCount todayContentsCount"

  defp selection("docsCollections"), do: "defaultCollectionId collections { id slug title }"

  defp selection("docPublicTree") do
    "tabs { id groups { id parentNodeId pages { parentNodeId href } } }"
  end

  defp selection("docCover"), do: "cards { items { href } }"
  defp selection("articleStats"), do: "innerId"
  defp selection("commentBody"), do: "innerId body { markdown }"
  defp selection("commentPage"), do: "entries { innerId }"
  defp selection("commentReplyPage"), do: "entries { innerId }"

  defp selection(name) when name in ["post", "blog", "changelog", "doc"] do
    "title innerId body { markdown }"
  end

  defp selection(name) when name in ["postPage", "blogPage", "changelogPage", "docPage"] do
    "entries { title innerId }"
  end

  defp selection("ticket"), do: "plainText"
  defp selection("ticketPage"), do: "entries { title }"

  defp selection("ticketKanban") do
    "todo { entries { innerId } } wip { entries { innerId } } done { entries { innerId } }"
  end

  defp selection("ticketKanbanInternal") do
    "todo { entries { id } } wip { entries { id } } done { entries { id } }"
  end

  defp selection("ticketSearch"), do: "entries { id }"
  defp selection("ticketInternal"), do: "id"
  defp selection("ticketDependenciesInternal"), do: "predecessorId"
  defp selection("ticketBoardFeedback"), do: "ticketsCount"
  defp selection("ticketTimeline"), do: "entries { id }"
  defp selection("ticketFeedbackSources"), do: "entries { sourceType sourceRef parentNumber }"
  defp selection("ticketFeedbackSourceTickets"), do: "entries { innerId }"
  defp selection("setTicketAssignees"), do: "id workflowVersion assignees { user { login } }"
  defp selection("setTicketTags"), do: "id workflowVersion tags { id slug }"
  defp selection("setTicketFacets"), do: "id workflowVersion facets { key value }"

  defp selection(_) do
    "id type title status priority workflowVersion publicationState rank plannedStartAt plannedEndAt"
  end

  defp assert_default_selection(token, name, variables) do
    catalog = Path.expand("../../../../packages/contracts/mcp/tools.contract.json", __DIR__)
    tools = catalog |> File.read!() |> Jason.decode!() |> Map.fetch!("tools")
    tool = Enum.find(tools, &(&1["title"] == name))
    query = public_document(name, variables, tool["defaultSelection"])
    response = mcp_request(token, %{query: query, variables: variables}) |> json_response(200)
    assert %{"data" => %{^name => value}} = response
    refute Map.has_key?(response, "errors")
    refute is_nil(value)
  end

  defp assert_transition_body_boundary(community, owner, id) do
    alias CMS.Model.CommandReceipt
    key = :mcp_manual_commands_enabled
    previous = Application.get_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)
    on_exit(fn -> Application.put_env(:groupher_server, key, previous) end)

    {:ok, %{token: writer}} =
      Accounts.create_credential(
        :mcp,
        owner,
        "transition only",
        [%{community_id: community.id, permissions: %{"ticket.transition" => true}}],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    {:ok, before} = CMS.internal_ticket(community, id, owner)
    command_id = Ecto.UUID.generate()

    variables = %{
      community: community.slug,
      id: id,
      commandId: command_id,
      expectedWorkflowVersion: before.workflow_version,
      rank: 450
    }

    receipts = from(r in CommandReceipt, where: r.command_id == ^command_id)

    call = fn fields ->
      query = public_document("moveTicket", variables, fields)
      mcp_request(writer, %{query: query, variables: variables}) |> json_response(200)
    end

    reject = fn ->
      for fields <- [
            "id ... on Ticket { text: plainText }",
            "id plainText @skip(if: true)",
            "id ... on Ticket @include(if: false) { plainText }"
          ] do
        assert %{"errors" => [_ | _], "extensions" => %{"command" => "rejected"}} = call.(fields)
      end

      document = public_document("moveTicket", variables, "id ...Hidden")
      document = String.replace(document, "(", "($hide: Boolean!, ", global: false)
      document = document <> " fragment Hidden on Ticket { plainText @skip(if: $hide) }"

      assert %{"errors" => [_ | _], "extensions" => %{"command" => "rejected"}} =
               mcp_request(writer, %{query: document, variables: Map.put(variables, :hide, true)})
               |> json_response(200)
    end

    reject.()
    refute Repo.exists?(receipts)
    assert {:ok, %{workflow_version: version}} = CMS.internal_ticket(community, id, owner)
    assert version == before.workflow_version

    assert %{
             "data" => %{"moveTicket" => %{"workflowVersion" => committed}},
             "extensions" => %{"command" => "committed"}
           } = call.("workflowVersion")

    assert committed > version
    reject.()

    assert %{
             "data" => %{"moveTicket" => %{"id" => ^id, "rank" => 450}},
             "extensions" => %{"command" => "committed"}
           } = call.("id rank")

    assert Repo.aggregate(receipts, :count) == 1
    assert {:ok, %{workflow_version: ^committed}} = CMS.internal_ticket(community, id, owner)
  end

  defp public_document(name, variables, selection) when map_size(variables) == 0 do
    "query { #{name} { #{selection} } }"
  end

  defp public_document(name, variables, selection) do
    schema = GroupherServerWeb.Schema
    id = Macro.underscore(name)

    {root, field} =
      Enum.find_value([:query, :mutation], fn root ->
        fields = Absinthe.Schema.lookup_type(schema, root).fields

        if field =
             Enum.find_value(fields, fn {key, field} -> if to_string(key) == id, do: field end) do
          {root, field}
        end
      end)

    args =
      for key <- Map.keys(variables) do
        name = to_string(key)
        arg = Map.fetch!(field.args, name |> Macro.underscore() |> String.to_existing_atom())
        {name, Absinthe.Type.name(arg.type, schema)}
      end

    declarations = Enum.map_join(args, ", ", fn {key, type} -> "$#{key}: #{type}" end)
    values = Enum.map_join(args, ", ", fn {key, _} -> "#{key}: $#{key}" end)
    "#{root}(#{declarations}) { #{name}(#{values}) { #{selection} } }"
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
