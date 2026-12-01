defmodule GroupherServerWeb.ApiTokensTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Profiles.BrowserSessions
  alias CMS.Model.{ApiToken, CommunityAdmin}
  alias CMS.Passport
  alias CMS.Passport.Actor
  alias GroupherServerWeb.Schema

  @issue """
  mutation($community: String!, $permissions: Json!, $expiry: DateTime!) {
    createApiToken(community: $community, name: "Reporting", permissions: $permissions, expiresAt: $expiry) {
      token apiToken { id userId }
    }
  }
  """
  @page """
  query($community: String!) {
    ticketPageInternal(community: $community) { entries { id } pageInfo { ... on OffsetPageInfo { totalCount } } }
  }
  """
  setup do
    {community, post, _, lord} = mock_article(:post)

    {:ok, _ticket} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: "Access fixture", digest: "Private"},
        lord,
        Ecto.UUID.generate()
      )

    {:ok, session} = BrowserSessions.create(lord)
    %{lord: lord, community: community, session: session}
  end

  test "management list accepts bounded offset pages", ctx do
    query =
      "query($p: OffsetPagiInput!) { pagedApiTokens(community: \"#{ctx.community.slug}\", pagi: $p) { totalCount entries { id } } }"

    issue(ctx, %{"ticket.read_internal" => true})

    assert %{"data" => %{"pagedApiTokens" => %{"totalCount" => 1, "entries" => []}}} =
             browser(ctx, query, %{"p" => %{"page" => 2, "size" => 1}})

    for invalid <- [%{"page" => 10_001}, %{"size" => 101}, %{"cursor" => %{"first" => 1}}] do
      assert %{"errors" => [_ | _]} = browser(ctx, query, %{"p" => invalid})
    end
  end

  test "API auth scheme is case insensitive and session bearer cannot manage credentials", ctx do
    secret = issue(ctx, %{"ticket.read_internal" => true})["token"]
    conn = build_conn() |> put_req_header("authorization", "bEaReR " <> secret)

    assert %{"data" => %{"ticketPageInternal" => %{"entries" => [_]}}} =
             conn
             |> post("/api/graphql", %{query: @page, variables: %{community: ctx.community.slug}})
             |> json_response(200)

    conn = build_conn() |> put_req_header("authorization", "Bearer " <> ctx.session.access_token)
    query = "{ me { login } apiTokenGrantOptions(community: \"#{ctx.community.slug}\") }"

    assert %{
             "errors" => [
               %{"path" => ["apiTokenGrantOptions"], "extensions" => %{"code" => 4353}}
             ]
           } =
             conn |> post("/graphql", %{query: query}) |> json_response(200)

    assert %{"data" => %{"me" => %{"login" => _}}} =
             conn |> post("/graphql", %{query: "{ me { login } }"}) |> json_response(200)
  end

  test "field declarations enumerate only the enabled grants" do
    assert GroupherServerWeb.Resolvers.ApiTokens.grant_options(Schema) == [
             "analysis.web.read",
             "ticket.read_internal"
           ]
  end

  test "browser issues, lists and revokes; API sees only its scoped fields", ctx do
    result = issue(ctx, %{"ticket.read_internal" => true})
    secret = result["token"]
    id = result["apiToken"]["id"]
    token = Repo.get!(ApiToken, id)
    assert token.token_digest == :crypto.hash(:sha256, secret)
    vars = %{"community" => ctx.community.slug}
    assert %{"data" => %{"ticketPageInternal" => page}} = api(secret, @page, vars)
    actor = %Actor{user: ctx.lord, api_token: token}
    assert {:ok, direct} = CMS.page_internal_tickets(ctx.community, actor, %{}, nil)
    assert length(direct.entries) == 1
    [entry] = direct.entries
    assert page["entries"] == [%{"id" => to_string(entry.id)}]
    assert direct.page_info.total_count == page["pageInfo"]["totalCount"]
    {:ok, other} = mock_community(ctx.lord)
    assert %{"errors" => [_ | _]} = api(secret, @page, %{"community" => other.slug})

    assert %{"errors" => [_ | _]} =
             api(
               secret,
               "query { analysisTrendsOverview(community: \"#{ctx.community.slug}\") { __typename } }",
               %{}
             )

    assert %{"errors" => [_ | _]} = api(secret, "{ me { login } }", %{})
    assert %{"data" => %{"me" => %{"login" => _}}} = browser(ctx, "{ me { login } }", %{})

    list =
      browser(
        ctx,
        "query($community: String!) { pagedApiTokens(community: $community) { entries { id prefix } totalCount } }",
        vars
      )

    assert [%{"id" => ^id}] = list["data"]["pagedApiTokens"]["entries"]
    second = issue(ctx, %{"ticket.read_internal" => true})

    assert %{"data" => %{"revokeApiToken" => %{"id" => ^id}}} =
             browser(
               ctx,
               "mutation($community: String!, $id: ID!) { revokeApiToken(community: $community, id: $id) { id } }",
               Map.put(vars, "id", id)
             )

    assert %{"errors" => [_]} = api(secret, @page, vars, 401)
    assert %{"data" => %{"ticketPageInternal" => ^page}} = api(second["token"], @page, vars)
  end

  test "loaded scope applies the credential cap before Lord and reflects lost membership", ctx do
    secret = issue(ctx, %{"ticket.read_internal" => true})["token"]
    {:ok, token} = CMS.authenticate_api_token(secret)
    actor = %Actor{user: ctx.lord, api_token: token}
    {:ok, scope} = Passport.load_community_scope(ctx.lord, ctx.community)
    assert {:ok, false} = Passport.allowed?(actor, scope, "analysis.web.read")
    assert {:ok, true} = Passport.allowed?(actor, scope, "ticket.read_internal")

    if root = Repo.get_by(CMS.Model.GlobalPassport, user_id: ctx.lord.id) do
      Repo.update!(Ecto.Changeset.change(root, is_root: false, permissions: %{}))
    end

    membership =
      Repo.get_by!(CommunityAdmin, community_id: ctx.community.id, user_id: ctx.lord.id)

    Repo.update!(Ecto.Changeset.change(membership, is_lord: false, permissions: %{}))
    {:ok, scope} = Passport.load_community_scope(ctx.lord, ctx.community)
    assert {:ok, false} = Passport.allowed?(actor, scope, "ticket.read_internal")

    assert {:ok, %{entries: [], page_info: %{total_count: 0}}} =
             CMS.page_internal_tickets(ctx.community, actor, %{}, nil)
  end

  test "API rejects session JWT and cookies; shared quota is isolated by credential", ctx do
    vars = %{"community" => ctx.community.slug}
    assert %{"errors" => [_]} = api(ctx.session.access_token, @page, vars, 401)

    cookie_only =
      build_conn()
      |> put_req_cookie("groupher-auth.token", ctx.session.access_token)
      |> post("/api/graphql", %{query: @page, variables: vars})

    assert cookie_only.status == 401
    first = issue(ctx, %{"ticket.read_internal" => true})["token"]
    second = issue(ctx, %{"ticket.read_internal" => true})["token"]
    {:ok, one} = CMS.authenticate_api_token(first)
    {:ok, two} = CMS.authenticate_api_token(second)

    assert {:ok, :pass} =
             Task.async(fn -> CMS.consume_api_token_quota(one, 1) end) |> Task.await()

    assert {:error, :limit} =
             Task.async(fn -> CMS.consume_api_token_quota(one, 1) end) |> Task.await()

    assert {:ok, :pass} = CMS.consume_api_token_quota(two, 1)

    batch =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> first)
      |> put_req_header("content-type", "application/json")
      |> post("/api/graphql", Jason.encode!([%{query: @page, variables: vars}]))

    assert batch.status == 400
    assert {:error, :limit} = CMS.consume_api_token_quota(one, 2)

    document =
      "query Product { me { login } } query Tickets($community: String!) { ticketPageInternal(community: $community) { entries { id } } }"

    selected =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> second)
      |> post("/api/graphql", %{query: document, operationName: "Tickets", variables: vars})
      |> json_response(200)

    assert %{"ticketPageInternal" => %{"entries" => [_]}} = selected["data"]
    refute Map.has_key?(selected["data"], "me")
    refute Map.has_key?(selected, "errors")
  end

  test "analytics grant respects the community, field declaration and error nullability", ctx do
    secret = issue(ctx, %{"analysis.web.read" => true})["token"]
    {:ok, other} = mock_community(ctx.lord)

    query =
      "query($community: String!) { analysisTrendsOverview(community: $community) { status } }"

    assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
             api(secret, query, %{"community" => ctx.community.slug})

    assert %{"errors" => [_]} = api(secret, query, %{"community" => other.slug})

    mixed =
      "query($community: String!) { analysisTrendsOverview(community: $community) { status } hidden: analysisWebSummary(community: $community) { __typename } }"

    assert %{
             "data" => %{"analysisTrendsOverview" => %{}, "hidden" => nil},
             "errors" => [%{"path" => ["hidden"]}]
           } =
             api(secret, mixed, %{"community" => ctx.community.slug})

    assert %{"data" => nil, "errors" => [_]} =
             api(secret, @page, %{"community" => ctx.community.slug})
  end

  test "nested ticket history consumes the requested page complexity", ctx do
    secret = issue(ctx, %{"ticket.read_internal" => true})["token"]

    query =
      "query($community: String!) {ticketPageInternal(community: $community, pagi: {offset: {page: 1, size: 100}}) {entries {activity(pagi: {offset: {page: 1, size: 100}}) { entries {id action} }}}}"

    assert %{"errors" => errors} = api(secret, query, %{"community" => ctx.community.slug})
    assert Enum.any?(errors, &String.contains?(&1["message"], "complex"))
  end

  test "quota responds with Retry-After and resets in a later window", ctx do
    token = issue(ctx, %{"ticket.read_internal" => true})["token"]
    {:ok, row} = CMS.authenticate_api_token(token)
    for _ <- 1..60, do: assert({:ok, :pass} = CMS.consume_api_token_quota(row, 60))

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> post("/api/graphql", %{query: @page, variables: %{community: ctx.community.slug}})

    assert conn.status == 429
    assert [seconds] = get_resp_header(conn, "retry-after")
    assert String.to_integer(seconds) in 1..60

    Repo.query!("UPDATE cms.api_tokens SET request_window = request_window - 1 WHERE id = $1", [
      row.id
    ])

    assert {:ok, :pass} = CMS.consume_api_token_quota(row, 60)

    Repo.update!(
      Ecto.Changeset.change(row, expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:error, :invalid_token} = CMS.authenticate_api_token(token)
  end

  test "management enforces the current Lord and audits issuer separately at handover", ctx do
    import ExUnit.CaptureLog
    previous_level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous_level) end)
    {:ok, other} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(other)

    args = %{
      "community" => ctx.community.slug,
      "expiry" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(:second), 3600)),
      "permissions" => Jason.encode!(%{"unknown" => true})
    }

    assert %{"errors" => [_]} = browser(ctx, @issue, args)
    assert %{"errors" => [_]} = browser(%{ctx | session: session}, @issue, args)
    issued = issue(ctx, %{"ticket.read_internal" => true})
    id = issued["apiToken"]["id"]
    old = Repo.get_by!(CommunityAdmin, community_id: ctx.community.id, user_id: ctx.lord.id)
    Repo.update!(Ecto.Changeset.change(old, is_lord: false))

    Repo.insert!(%CommunityAdmin{
      community_id: ctx.community.id,
      user_id: other.id,
      is_lord: true,
      permissions: %{}
    })

    q =
      "mutation($community: String!, $id: ID!) { revokeApiToken(community: $community, id: $id) { id } }"

    denied_log =
      capture_log([level: :info], fn ->
        assert %{"errors" => [_]} =
                 browser(ctx, q, %{"community" => ctx.community.slug, "id" => id})
      end)

    assert denied_log =~ "actor=#{ctx.lord.id} issuer=unknown token=#{id} result=error"

    log =
      capture_log([level: :info], fn ->
        assert %{"data" => %{"revokeApiToken" => %{"id" => ^id}}} =
                 browser(%{ctx | session: session}, q, %{
                   "community" => ctx.community.slug,
                   "id" => id
                 })
      end)

    assert log =~ "actor=#{other.id} issuer=#{ctx.lord.id} token=#{id} result=ok"
    refute log =~ issued["token"]
  end

  defp issue(ctx, permissions) do
    expiry = DateTime.utc_now(:second) |> DateTime.add(3600) |> DateTime.to_iso8601()

    result =
      browser(ctx, @issue, %{
        "community" => ctx.community.slug,
        "permissions" => Jason.encode!(permissions),
        "expiry" => expiry
      })

    assert %{"data" => %{"createApiToken" => issued}} = result
    issued
  end

  defp browser(ctx, query, variables) do
    build_conn()
    |> put_req_cookie("groupher-auth.token", ctx.session.access_token)
    |> put_req_header("origin", "https://groupher.localhost")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-groupher-csrf", "1")
    |> post("/graphql", %{query: query, variables: variables})
    |> json_response(200)
  end

  defp api(secret, query, variables, status \\ 200) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> secret)
    |> post("/api/graphql", %{query: query, variables: variables})
    |> json_response(status)
  end
end
