defmodule GroupherServerWeb.ApiTokensTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, Auth, CMS}
  alias Accounts.Profiles.BrowserSessions
  alias Accounts.Model.ApiToken
  alias CMS.Model.CommunityAdmin
  alias CMS.Passport
  alias Auth.Actor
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
  @analytics "query($community: String!) { analysisTrendsOverview(community: $community) { status } }"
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

    issue(ctx, %{"analysis.web.read" => true})

    assert %{"data" => %{"pagedApiTokens" => %{"totalCount" => 1, "entries" => []}}} =
             browser(ctx, query, %{"p" => %{"page" => 2, "size" => 1}})

    for invalid <- [%{"page" => 10_001}, %{"size" => 101}, %{"cursor" => %{"first" => 1}}] do
      assert %{"errors" => [_ | _]} = browser(ctx, query, %{"p" => invalid})
    end
  end

  test "API auth scheme is case insensitive and session bearer cannot manage credentials", ctx do
    secret = issue(ctx, %{"analysis.web.read" => true})["token"]
    conn = build_conn() |> put_req_header("authorization", "bEaReR " <> secret)

    assert %{"data" => %{"analysisTrendsOverview" => %{"status" => _}}} =
             conn
             |> post("/api/graphql", %{
               query: @analytics,
               variables: %{community: ctx.community.slug}
             })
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
    assert Schema.ApiFields.grant_options(Schema) == [
             "analysis.web.read"
           ]
  end

  test "browser issues, lists and revokes; API sees only its scoped fields", ctx do
    result = issue(ctx, %{"analysis.web.read" => true})
    secret = result["token"]
    id = result["apiToken"]["id"]
    token = Repo.get!(ApiToken, id)
    assert token.token_digest == :crypto.hash(:sha256, secret)
    vars = %{"community" => ctx.community.slug}
    assert %{"data" => %{"analysisTrendsOverview" => page}} = api(secret, @analytics, vars)
    assert %{"data" => %{"ticketPageInternal" => %{"entries" => [_]}}} = browser(ctx, @page, vars)

    assert %{"data" => nil, "errors" => [%{"path" => ["ticketPageInternal"]}]} =
             api(secret, @page, vars)

    {:ok, other} = mock_community(ctx.lord)
    assert %{"errors" => [_ | _]} = api(secret, @analytics, %{"community" => other.slug})

    assert %{"errors" => [_ | _]} = api(secret, "{ me { login } }", %{})
    assert %{"data" => %{"me" => %{"login" => _}}} = browser(ctx, "{ me { login } }", %{})

    list =
      browser(
        ctx,
        "query($community: String!) { pagedApiTokens(community: $community) { entries { id prefix } totalCount } }",
        vars
      )

    assert [%{"id" => ^id}] = list["data"]["pagedApiTokens"]["entries"]
    second = issue(ctx, %{"analysis.web.read" => true})

    assert %{"data" => %{"revokeApiToken" => %{"id" => ^id}}} =
             browser(
               ctx,
               "mutation($community: String!, $id: ID!) { revokeApiToken(community: $community, id: $id) { id } }",
               Map.put(vars, "id", id)
             )

    assert %{"errors" => [_]} = api(secret, @page, vars, 401)

    assert %{"data" => %{"analysisTrendsOverview" => ^page}} =
             api(second["token"], @analytics, vars)
  end

  test "a permitted browser can read an empty internal ticket page", ctx do
    document =
      String.replace(
        @page,
        "community: $community)",
        "community: $community, filter: {status: DONE})"
      )

    assert %{
             "data" => %{
               "ticketPageInternal" => %{"entries" => [], "pageInfo" => %{"totalCount" => 0}}
             }
           } =
             browser(ctx, document, %{"community" => ctx.community.slug})
  end

  test "loaded scope applies the credential cap before Lord and reflects lost membership", ctx do
    secret = issue(ctx, %{"analysis.web.read" => true})["token"]
    {:ok, token} = Auth.verify_api_token(secret)
    vars = %{"community" => ctx.community.slug}

    assert %{"data" => nil, "errors" => [%{"path" => ["ticketPageInternal"]}]} =
             api(secret, @page, vars)

    assert %{"data" => %{"analysisTrendsOverview" => %{}}} = api(secret, @analytics, vars)
    actor = %Actor{user: ctx.lord, api_token: token}
    {:ok, scope} = Passport.load_community_scope(ctx.lord, ctx.community)
    assert {:ok, false} = Passport.allowed?(actor, scope, "ticket.update")
    assert {:ok, false} = Passport.allowed?(actor, scope, "ticket.read_internal")
    assert {:ok, true} = Passport.allowed?(actor, scope, "analysis.web.read")

    assert {:error, %{namespace: {:cms, :gate}, reason: :permission_denied}} =
             CMS.page_internal_tickets(ctx.community, actor, %{}, nil)

    {:ok, other} = mock_community(ctx.lord)

    assert {:error, %{namespace: {:cms, :gate}, reason: :permission_denied}} =
             CMS.page_internal_tickets(other, actor, %{}, nil)

    if root = Repo.get_by(CMS.Model.GlobalPassport, user_id: ctx.lord.id) do
      Repo.update!(Ecto.Changeset.change(root, is_root: false, permissions: %{}))
    end

    membership =
      Repo.get_by!(CommunityAdmin, community_id: ctx.community.id, user_id: ctx.lord.id)

    Repo.update!(Ecto.Changeset.change(membership, is_lord: false, permissions: %{}))
    {:ok, scope} = Passport.load_community_scope(ctx.lord, ctx.community)
    assert {:ok, false} = Passport.allowed?(actor, scope, "ticket.read_internal")

    aliased =
      "query($community: String!) { me { login } tickets: ticketPageInternal(community: $community) { entries { id } } }"

    for {document, root} <- [{@page, "ticketPageInternal"}, {aliased, "tickets"}] do
      assert %{
               "data" => nil,
               "errors" => [%{"path" => [^root], "extensions" => %{"code" => 4353}}]
             } =
               browser(ctx, document, vars)
    end

    assert %{"errors" => [_]} = api(secret, @analytics, vars)

    assert {:ok, %{entries: [], page_info: %{total_count: 0}}} =
             CMS.page_internal_tickets(ctx.community, %Actor{user: ctx.lord}, %{}, nil)
  end

  test "API rejects session JWT, cookies and batching, and accepts a selected operation", ctx do
    vars = %{"community" => ctx.community.slug}
    assert %{"errors" => [_]} = api(ctx.session.access_token, @page, vars, 401)

    cookie_only =
      build_conn()
      |> put_req_cookie("groupher-auth.token", ctx.session.access_token)
      |> post("/api/graphql", %{query: @page, variables: vars})

    assert cookie_only.status == 401
    token = issue(ctx, %{"analysis.web.read" => true})["token"]

    batch =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> post("/api/graphql", Jason.encode!([%{query: @page, variables: vars}]))

    assert batch.status == 400

    document =
      "query Product { me { login } } query Analytics($community: String!) { analysisTrendsOverview(community: $community) { status } }"

    selected =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> post("/api/graphql", %{query: document, operationName: "Analytics", variables: vars})
      |> json_response(200)

    assert %{"analysisTrendsOverview" => %{"status" => _}} = selected["data"]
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

  test "complexity budget applies to an open analytics query", ctx do
    secret = issue(ctx, %{"analysis.web.read" => true})["token"]
    {:ok, token} = Auth.verify_api_token(secret)

    context = %{
      api_request: true,
      cur_user: ctx.lord,
      api_token: token
    }

    opts = [
      variables: %{"community" => ctx.community.slug},
      context: context,
      analyze_complexity: true
    ]

    assert {:ok, %{data: %{"analysisTrendsOverview" => %{}}}} =
             Absinthe.run(@analytics, Schema, [max_complexity: 10] ++ opts)

    assert {:ok, %{errors: errors}} =
             Absinthe.run(@analytics, Schema, [max_complexity: 1] ++ opts)

    assert Enum.any?(errors, &String.contains?(&1.message, "complex"))
  end

  test "the issuance endpoint rejects the retired grant", ctx do
    expiry = DateTime.utc_now(:second) |> DateTime.add(3600) |> DateTime.to_iso8601()

    assert %{"errors" => [_]} =
             browser(ctx, @issue, %{
               "community" => ctx.community.slug,
               "permissions" => Jason.encode!(%{"ticket.read_internal" => true}),
               "expiry" => expiry
             })
  end

  test "production token route accepts only the Edge proof and an active credential", ctx do
    secret = "test-origin-proof"
    key = :api_token_origin_secret
    original = Application.fetch_env!(:groupher_server, key)
    on_exit(fn -> Application.put_env(:groupher_server, key, original) end)
    Application.put_env(:groupher_server, key, secret)

    token = issue(ctx, %{"analysis.web.read" => true})["token"]
    vars = %{"community" => ctx.community.slug}

    request = fn proof ->
      conn = build_conn() |> put_req_header("authorization", "Bearer " <> token)
      conn = if proof, do: put_req_header(conn, "x-groupher-api-origin", proof), else: conn
      post(conn, "/api/graphql", %{query: @analytics, variables: vars})
    end

    assert request.(nil).status == 403
    assert request.("client-supplied").status == 403
    assert %{"data" => %{"analysisTrendsOverview" => %{}}} = json_response(request.(secret), 200)
    {:ok, row} = Auth.verify_api_token(token)

    Repo.update!(
      Ecto.Changeset.change(row, expires_at: DateTime.add(DateTime.utc_now(:second), -60))
    )

    assert request.(secret).status == 401

    Application.put_env(:groupher_server, key, nil)
    assert request.(secret).status == 403
  end

  test "request and field logs share the response request ID for allowed and denied calls", ctx do
    import ExUnit.CaptureLog
    secret = issue(ctx, %{"analysis.web.read" => true})["token"]
    previous_level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous_level) end)

    logger_options =
      Config.Reader.read!("config/config.exs", env: :prod, target: :host)[:logger][
        :default_formatter
      ]

    for {document, outcome} <- [{@analytics, "ok"}, {@page, "error"}],
        incoming <- [nil, Ecto.UUID.generate()] do
      {conn, log} =
        with_log(logger_options, fn ->
          conn = build_conn() |> put_req_header("authorization", "Bearer " <> secret)
          conn = if incoming, do: put_req_header(conn, "x-request-id", incoming), else: conn

          post(conn, "/api/graphql", %{
            query: document,
            variables: %{community: ctx.community.slug}
          })
        end)

      assert [id] = get_resp_header(conn, "x-request-id")
      if incoming, do: refute(id == incoming)
      lines = String.split(log, "\n")

      assert Enum.any?(
               lines,
               &(String.contains?(&1, "http_request_id=#{id}") and
                   String.contains?(&1, "POST /api/graphql"))
             )

      assert Enum.any?(
               lines,
               &(String.contains?(&1, "http_request_id=#{id}") and
                   String.contains?(&1, "community_api_field") and
                   String.contains?(&1, "result=#{outcome}"))
             )

      refute log =~ secret
    end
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
    issued = issue(ctx, %{"analysis.web.read" => true})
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

    assert denied_log =~ "actor=#{ctx.lord.id} token=#{id} result=error"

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
