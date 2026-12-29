defmodule GroupherServerWeb.WidgetPublicTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Model.WidgetRequestBucket
  alias GroupherServerWeb.Widget.Operations

  @published_document_hashes [
    {"WidgetBootstrap", "25bb696b1e292e113520ad4f3bf126ee11e70ce795d10718c5481fdba9421859"},
    {"WidgetPostList", "2ce0375b4fd3fe002e7378c9e90e25dd7b3a558a0b3568170e2b9ec501d9f043"},
    {"WidgetKanban", "012a45df46e624bc101212c94a3b4d6011226dddeebbe774bceab7f12e07e254"},
    {"WidgetChangelog", "7ac66d0719fba887058e1eb747359a00d3d302f5970028edead4b0c44aad455a"},
    {"WidgetDocTree", "3a430429aecdb18a6e0c950e6d128b18659e5d6f5b117ac1432eff4d314397e6"}
  ]

  @origin "https://customer.example"
  @options %{allowed_origins: [@origin], enabled: true}

  setup do
    {community, post, _, lord} = mock_article(:post)
    {:ok, installation} = CMS.save_widget_installation(community, lord, @options)
    %{community: community, post: post, lord: lord, id: installation.public_id}
  end

  test "appearance is read before content and revalidated after saving without changing the public ID",
       ctx do
    dashboard = Repo.preload(ctx.community, :dashboard).dashboard

    dashboard
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(
      :layout,
      Ecto.Changeset.change(dashboard.layout, theme_preset: :claude)
    )
    |> Repo.update!()

    endpoint = path(ctx.id)
    initial = request_headers() |> get(endpoint)

    assert %{"theme" => "system", "wallpaper" => "amber-mauve", "accentLight" => "#c96442"} =
             json_response(initial, 200)

    assert get_resp_header(initial, "access-control-allow-origin") == [@origin]
    [etag] = get_resp_header(initial, "etag")

    assert (request_headers() |> put_req_header("if-none-match", etag) |> get(endpoint)).status ==
             304

    assert (request_headers("https://unlisted.example") |> get(endpoint)).status == 403

    assert {:error, _} =
             CMS.save_widget_installation(
               ctx.community,
               ctx.lord,
               Map.put(@options, :wallpaper, "other")
             )

    assert {:ok, %{public_id: id}} =
             CMS.save_widget_installation(
               ctx.community,
               ctx.lord,
               Map.merge(@options, %{theme: "dark", wallpaper: "none"})
             )

    assert id == ctx.id
    changed = request_headers() |> put_req_header("if-none-match", etag) |> get(endpoint)
    assert %{"theme" => "dark", "wallpaper" => "none"} = json_response(changed, 200)
    refute get_resp_header(changed, "etag") == [etag]
  end

  test "preflight and fixed document read a real public Post through the shared schema", ctx do
    endpoint = path(ctx.id)

    preflight =
      request_headers()
      |> put_req_header("access-control-request-method", "POST")
      |> put_req_header("access-control-request-headers", "content-type,authorization")
      |> options(endpoint)

    assert response(preflight, 204) == ""
    assert get_resp_header(preflight, "access-control-max-age") == ["600"]
    assert get_resp_header(preflight, "access-control-allow-origin") == [@origin]

    conn = query(endpoint, "WidgetBootstrap")
    assert get_resp_header(conn, "access-control-allow-origin") == [@origin]
    assert %{"data" => %{"widgetBootstrap" => result}} = json_response(conn, 200)
    assert result["views"] == ~w(post kanban changelog doc)
    assert result["community"]["slug"] == ctx.community.slug
    assert result["content"]["view"] == "post"
    assert [card] = result["content"]["items"]
    assert card["title"] == ctx.post.title
    assert card["url"] == "https://groupher.com/#{ctx.community.slug}/post/#{ctx.post.inner_id}"

    assert %{"data" => %{"widgetPostList" => content}} =
             json_response(query(endpoint, "WidgetPostList"), 200)

    assert content == result["content"]

    for {operation, field, view} <- [
          {"WidgetChangelog", "widgetChangelog", "changelog"},
          {"WidgetKanban", "widgetKanban", "kanban"},
          {"WidgetDocTree", "widgetDocTree", "doc"}
        ] do
      assert %{"data" => %{^field => %{"view" => ^view, "items" => items}}} =
               json_response(query(endpoint, operation), 200)

      assert is_list(items)
    end
  end

  test "Doc and Changelog project published fixture links for their installation" do
    for {thread, operation, field} <- [
          {:changelog, "WidgetChangelog", "widgetChangelog"},
          {:doc, "WidgetDocTree", "widgetDocTree"}
        ] do
      {community, article, _attrs, lord} = mock_article(thread)
      {:ok, installation} = CMS.save_widget_installation(community, lord, @options)
      response = json_response(query(path(installation.public_id), operation), 200)
      assert %{"data" => %{^field => %{"items" => items}}} = response
      url = "https://groupher.com/#{community.slug}/#{thread}/#{article.inner_id}"

      assert Enum.any?(items, fn item ->
               item["title"] == article.title and
                 (item["url"] == url or String.starts_with?(item["url"] || "", url <> "/"))
             end)
    end
  end

  test "Kanban emits only public tickets with their own detail URL", ctx do
    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        ctx.community,
        ctx.post.id,
        %{title: "A public task", digest: "Short summary"},
        ctx.lord,
        Ecto.UUID.generate()
      )

    endpoint = path(ctx.id)

    assert get_in(json_response(query(endpoint, "WidgetKanban"), 200), [
             "data",
             "widgetKanban",
             "items"
           ]) == []

    {:ok, draft} = CMS.Tickets.internal_ticket(ctx.community, ticket.id, ctx.lord)

    {:ok, _} =
      CMS.Tickets.publish(
        ctx.community,
        ticket.id,
        "Publish the task",
        draft.working_copy_revision,
        draft.lifecycle_version,
        draft.workflow_version,
        ctx.lord,
        Ecto.UUID.generate(),
        CMS.Tickets.Publication.preview_anchor(ctx.community, ticket.id)
      )

    response = json_response(query(endpoint, "WidgetKanban"), 200)

    assert [%{"innerId" => number, "title" => "A public task", "url" => url, "group" => "todo"}] =
             get_in(response, ["data", "widgetKanban", "items"])

    assert url == "https://groupher.com/#{ctx.community.slug}/ticket/#{number}"
  end

  test "disabled products are hidden and cannot be loaded explicitly", ctx do
    {:ok, _} =
      CMS.update_dashboard(ctx.community, :enable, %{post: false}, ctx.lord, Ecto.UUID.generate())

    response = json_response(query(path(ctx.id), "WidgetBootstrap"), 200)

    assert %{"views" => ["kanban", "changelog", "doc"], "content" => %{"view" => "kanban"}} =
             response["data"]["widgetBootstrap"]

    assert %{"errors" => [_ | _]} = json_response(query(path(ctx.id), "WidgetPostList"), 200)
  end

  test "mixed identities, unapproved origins, and changed installation state are enforced", ctx do
    for header <- ["cookie", "authorization", "x-groupher-user-authorization"] do
      conn =
        request_headers()
        |> put_req_header(header, "test")
        |> post(path(ctx.id), payload("WidgetBootstrap"))

      assert %{"errors" => [%{"extensions" => %{"code" => "WIDGET_MIXED_CREDENTIALS"}}]} =
               json_response(conn, 400)

      assert get_resp_header(conn, "access-control-allow-origin") == [@origin]
    end

    rejected =
      request_headers("https://other.example") |> post(path(ctx.id), payload("WidgetBootstrap"))

    assert rejected.status == 403
    assert get_resp_header(rejected, "access-control-allow-origin") == []
    assert query(path("bad"), "WidgetBootstrap").status == 400
    assert query(path(ctx.id) <> "&widgetId=" <> ctx.id, "WidgetBootstrap").status == 400

    {:ok, _} = CMS.save_widget_installation(ctx.community, ctx.lord, %{@options | enabled: false})
    assert query(path(ctx.id), "WidgetPostList").status == 403
  end

  test "rejects arbitrary documents, aliases, batch requests and cross-community variables",
       ctx do
    for body <- [
          %{operation: "WidgetPostList", variables: %{community: "different"}},
          %{operation: "WidgetPostList", variables: %{size: 50}},
          %{operation: "WidgetPostList", variables: %{}, query: "{other: viewer {id}}"},
          %{operation: "MissingOperation", variables: %{}},
          [%{operation: "WidgetPostList", variables: %{}}]
        ] do
      conn = request_headers() |> post(path(ctx.id), Jason.encode!(body))

      assert %{"errors" => [%{"extensions" => %{"code" => "WIDGET_INVALID_OPERATION"}}]} =
               json_response(conn, 400)
    end
  end

  test "rate limit applies before content execution and expires with the shared database window",
       ctx do
    previous = Application.get_env(:groupher_server, :widget_quota)
    Application.put_env(:groupher_server, :widget_quota, ip: 2000, installation: 1)

    on_exit(fn ->
      if previous do
        Application.put_env(:groupher_server, :widget_quota, previous)
      else
        Application.delete_env(:groupher_server, :widget_quota)
      end
    end)

    assert query(path(ctx.id), "WidgetPostList").status == 200
    limited = query(path(ctx.id), "WidgetPostList")
    assert limited.status == 429
    assert get_resp_header(limited, "retry-after") == ["60"]
    subject = "installation:" <> Base.encode16(:crypto.hash(:sha256, ctx.id))

    bucket = from(bucket in WidgetRequestBucket, where: bucket.subject == ^subject)
    assert {1, _} = Repo.update_all(bucket, inc: [minute: -1])

    assert query(path(ctx.id), "WidgetPostList").status == 200
    assert Repo.get!(WidgetRequestBucket, subject).requests == 1

    assert {:ok, _} = CMS.cleanup_widget_quota()
    assert Repo.get!(WidgetRequestBucket, subject).requests == 1

    assert {1, _} = Repo.update_all(bucket, inc: [minute: -3])
    assert {:ok, _} = CMS.cleanup_widget_quota()
    refute Repo.get(WidgetRequestBucket, subject)
  end

  test "posting session survives lost receipts, rejects conflicting secrets and revokes immediately",
       ctx do
    alias GroupherServer.Accounts
    secret = fn -> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false) end

    call = fn action, params, status ->
      request_headers()
      |> post("/api/widgets/#{ctx.id}/session/#{action}", Jason.encode!(params))
      |> json_response(status)
    end

    initial = %{initialKey: secret.(), secret: secret.(), issuedAt: System.system_time(:second)}

    limits = %{
      "min" => CMS.Artiment.Config.min_length(),
      "max" => CMS.Artiment.Config.max_length()
    }

    %{
      "sessionId" => id,
      "urlQueryAllowlist" => [],
      "partitionKey" => partition,
      "accessToken" => access,
      "bodyLength" => ^limits
    } =
      call.("issue", initial, 200)

    assert %{"sessionId" => ^id, "partitionKey" => ^partition} = call.("issue", initial, 200)
    call.("issue", %{initial | secret: secret.()}, 409)
    {:ok, widget} = CMS.resolve_widget_installation(ctx.id, @origin)

    assert {:ok, %{author: %{id: author_id, type: :anonymous}}} =
             Accounts.verify_anonymous_submission(widget, access)

    upload_endpoint = "/api/widgets/#{ctx.id}/uploads"

    upload_body =
      Jason.encode!(%{
        commandId: Ecto.UUID.generate(),
        filename: "capture.png",
        mimeType: "image/png",
        size: 80,
        checksum: Base.encode64(:crypto.hash(:sha256, "capture"))
      })

    upload_request = put_req_header(request_headers(), "authorization", "Bearer " <> access)

    assert %{"uploadRef" => ref, "capability" => capability, "endpoint" => hub} =
             upload_request |> post(upload_endpoint, upload_body) |> json_response(200)

    assert is_binary(capability) and is_binary(hub)
    assert Repo.get_by!(CMS.Model.AssetUpload, upload_ref: ref).uploader_id == author_id

    assert (upload_request
            |> put_req_header("origin", "https://other.example")
            |> post(upload_endpoint, upload_body)).status == 403

    assert (upload_request
            |> put_req_header("cookie", "session=test")
            |> post(upload_endpoint, upload_body)).status == 400

    rotate = %{
      sessionId: id,
      generation: 0,
      secret: initial.secret,
      nextSecret: secret.(),
      rotationId: Ecto.UUID.generate()
    }

    assert %{"generation" => 1, "partitionKey" => ^partition, "bodyLength" => ^limits} =
             call.("rotate", rotate, 200)

    assert %{"accessToken" => renewed, "partitionKey" => ^partition} =
             call.("rotate", rotate, 200)

    call.("rotate", %{rotate | rotationId: Ecto.UUID.generate(), nextSecret: secret.()}, 409)

    assert {:ok, %{author: %{id: ^author_id}}} =
             Accounts.verify_anonymous_submission(widget, renewed)

    command_id = Ecto.UUID.generate()

    publish = fn ->
      CMS.Widgets.publish_widget_post(
        ctx.id,
        @origin,
        renewed,
        "/checkout",
        "bug",
        mock_body_bag(mock_rich_text("Anonymous post")),
        command_id
      )
    end

    assert {:ok, %{article: %{id: post_id}}} = publish.()
    assert {:ok, %{article: %{id: ^post_id}}} = publish.()
    article = Repo.get!(CMS.Model.Article, post_id) |> Repo.preload(:author)
    assert article.author.user_id == author_id

    for _ <- 1..2 do
      assert %{"revoked" => true} =
               call.("revoke", %{sessionId: id, secret: rotate.nextSecret}, 200)
    end

    assert {:error, :invalid_credential} = Accounts.verify_anonymous_submission(widget, access)
    assert {:error, :invalid_credential} = publish.()
    call.("rotate", rotate, 400)
    fresh = call.("issue", %{initial | initialKey: secret.(), secret: secret.()}, 200)
    refute fresh["partitionKey"] == partition
  end

  test "account posting binds the installation and live browser session without creating anonymous users",
       ctx do
    alias GroupherServer.Accounts
    alias Accounts.Model.AnonymousSession
    alias Accounts.Profiles.BrowserSessions
    before_sessions = Repo.aggregate(AnonymousSession, :count)
    before_users = Repo.aggregate(Accounts.Model.User, :count)

    path = "/api/widgets/#{ctx.id}/session/account"

    conn =
      request_headers()
      |> put_req_header("sec-fetch-site", "same-origin")
      |> put_req_header("x-groupher-csrf", "1")

    assert post(conn, path, Jason.encode!(%{issue: true})).status == 204
    {:ok, session} = BrowserSessions.create(ctx.lord)
    conn = Plug.Test.put_req_cookie(conn, "groupher-auth.token", session.access_token)

    assert post(
             put_req_header(conn, "sec-fetch-site", "cross-site"),
             path,
             Jason.encode!(%{issue: true})
           ).status == 403

    assert post(delete_req_header(conn, "x-groupher-csrf"), path, Jason.encode!(%{issue: true})).status ==
             403

    {:ok, _} =
      CMS.save_widget_installation(
        ctx.community,
        ctx.lord,
        Map.put(@options, :url_query_allowlist, ["tab"])
      )

    probe = conn |> post(path, Jason.encode!(%{issue: false})) |> json_response(200)
    assert probe["login"] == ctx.lord.login
    refute Map.has_key?(probe, "accessToken")

    %{"accessToken" => token, "urlQueryAllowlist" => ["tab"]} =
      conn |> post(path, Jason.encode!(%{issue: true})) |> json_response(200)

    command = Ecto.UUID.generate()

    publish = fn ->
      CMS.Widgets.publish_widget_post(
        ctx.id,
        @origin,
        token,
        "/checkout",
        "bug",
        mock_body_bag(mock_rich_text("Registered feedback")),
        command
      )
    end

    assert {:ok, %{article: article}} = publish.()
    assert Repo.preload(article, :author).author.user_id == ctx.lord.id
    assert Repo.get_by!(CMS.Model.WidgetSubmission, article_id: article.id)
    assert Repo.aggregate(AnonymousSession, :count) == before_sessions
    assert Repo.aggregate(Accounts.Model.User, :count) == before_users
    {:ok, _} = BrowserSessions.revoke_current(session.browser_session_ref)
    assert {:error, :invalid_credential} = publish.()
    assert post(conn, path, Jason.encode!(%{issue: true})).status == 401
  end

  test "trusted publisher posts with independent service and author credentials", ctx do
    alias GroupherServerWeb.ServiceAuth.Verifier
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public} = key |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    audience = "phoenix:content-publisher-api"
    issuer = "https://auth.groupher.test"
    previous = Application.fetch_env!(:groupher_server, Verifier)
    on_exit(fn -> Application.put_env(:groupher_server, Verifier, previous) end)

    Application.put_env(:groupher_server, Verifier,
      issuer: issuer,
      audiences: [audience],
      jwks: %{"keys" => [Map.put(public, "kid", "widget-test")]}
    )

    now = System.system_time(:second)

    claims = %{
      "aud" => audience,
      "iss" => issuer,
      "sub" => "service:community",
      "iat" => now,
      "nbf" => now,
      "exp" => now + 300,
      "jti" => Ecto.UUID.generate(),
      "scope" => "content:article:write content:history:browser"
    }

    {_, service} =
      key
      |> JOSE.JWT.sign(
        %{"alg" => "RS256", "kid" => "widget-test", "typ" => "service_access+jwt"},
        claims
      )
      |> JOSE.JWS.compact()

    secret = fn -> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false) end

    {:ok, _} =
      CMS.save_widget_installation(
        ctx.community,
        ctx.lord,
        Map.put(@options, :capture_environment, true)
      )

    {:ok, widget} = CMS.resolve_widget_installation(ctx.id, @origin)

    {:ok, receipt} =
      GroupherServer.Accounts.issue_anonymous_session(
        widget,
        %{"initialKey" => secret.(), "secret" => secret.(), "issuedAt" => now}
      )

    endpoint = "/api/widgets/#{ctx.id}/publisher/posts"
    command = Ecto.UUID.generate()

    payload =
      Jason.encode!(%{
        commandId: command,
        category: "bug",
        path: "/checkout",
        environment: %{browser: "chrome", cookie: "ignored"},
        annotations: [
          %{
            "id" => "a1",
            "note" => "Price mismatch",
            "anchor" => %{"type" => "point"},
            "visibility" => "admins_only"
          }
        ],
        bodyBag: mock_body_bag(mock_rich_text("Widget checkout"))
      })

    send_post = fn headers -> headers |> post(endpoint, payload) end
    assert send_post.(request_headers()).status == 403
    trusted = request_headers() |> put_req_header("authorization", "Bearer " <> service)
    assert send_post.(trusted).status == 403

    authenticated =
      put_req_header(trusted, "x-groupher-widget-submission", receipt.accessToken)

    assert %{"commandId" => ^command, "articleId" => id} =
             json_response(send_post.(authenticated), 200)

    assert %{"articleId" => ^id} = json_response(send_post.(authenticated), 200)

    assert %{environment: %{"browser" => "chrome"} = env} =
             Repo.get_by!(CMS.Model.WidgetSubmission, article_id: id)

    assert map_size(env) == 1

    {:ok, _} =
      CMS.save_widget_installation(
        ctx.community,
        ctx.lord,
        Map.put(@options, :capture_environment, false)
      )

    assert %{"articleId" => ^id} = json_response(send_post.(authenticated), 200)

    rendered_again =
      payload |> Jason.decode!() |> put_in(["bodyBag", "html"], "<p>Widget checkout</p>")

    assert %{"articleId" => ^id} =
             json_response(post(authenticated, endpoint, Jason.encode!(rendered_again)), 200)

    comment_endpoint = "/api/widgets/#{ctx.id}/publisher/comments"

    reply_payload = %{
      commandId: Ecto.UUID.generate(),
      postInnerId: article_inner_id(ctx.post, ctx.community),
      bodyBag: mock_body_bag(mock_rich_text("Widget reply")),
      path: "/checkout"
    }

    assert post(authenticated, comment_endpoint, Jason.encode!(reply_payload)).status == 403

    {_, reply_service} =
      key
      |> JOSE.JWT.sign(
        %{"alg" => "RS256", "kid" => "widget-test", "typ" => "service_access+jwt"},
        %{claims | "scope" => "content:comment:write"}
      )
      |> JOSE.JWS.compact()

    reply_conn = put_req_header(authenticated, "authorization", "Bearer " <> reply_service)
    submit_reply = fn params -> post(reply_conn, comment_endpoint, Jason.encode!(params)) end

    for text <- ["", "   ", "短回复", String.duplicate("甲", CMS.Artiment.Config.max_length() + 1)] do
      short = %{reply_payload | bodyBag: %{reply_payload.bodyBag | plainText: text}}

      assert %{"error" => "invalid_body_length", "bodyLength" => %{"min" => 10}} =
               json_response(submit_reply.(short), 422)
    end

    assert %{"commentInnerId" => parent} = json_response(submit_reply.(reply_payload), 200)
    assert %{"commentInnerId" => ^parent} = json_response(submit_reply.(reply_payload), 200)

    {:ok, _} =
      CMS.save_widget_installation(
        ctx.community,
        ctx.lord,
        Map.put(@options, :capture_environment, true)
      )

    nested =
      Map.merge(reply_payload, %{
        commandId: Ecto.UUID.generate(),
        commentInnerId: parent,
        environment: %{browser: "firefox", os: "linux", width: 1440, longitude: 12}
      })

    assert %{"commentInnerId" => child} = json_response(submit_reply.(nested), 200)
    refute child == parent

    query =
      "query($comment: CommentPathInput!, $community: String!) { oneComment(comment: $comment) { source widgetSite widgetEnvironment(community: $community) { browser os width } } }"

    article_path = %{
      "innerId" => article_inner_id(ctx.post, ctx.community),
      "community" => ctx.community.slug,
      "thread" => "POST"
    }

    {:ok, ordinary} = db_insert(:user)

    for {viewer, target, expected} <- [
          {ctx.lord, parent, nil},
          {ctx.lord, child, %{"browser" => "firefox", "os" => "linux", "width" => 1440}},
          {ordinary, child, nil},
          {nil, child, nil}
        ] do
      variables = %{
        "community" => ctx.community.slug,
        "comment" => %{"article" => article_path, "innerId" => target}
      }

      assert {:ok,
              %{
                data: %{
                  "oneComment" => %{
                    "widgetEnvironment" => ^expected,
                    "source" => "widget",
                    "widgetSite" => "customer.example"
                  }
                }
              }} =
               Absinthe.run(query, GroupherServerWeb.Schema,
                 variables: variables,
                 context: %{cur_user: viewer}
               )
    end

    snapshot = Repo.get_by!(CMS.Model.ArticleSnapshot, article_id: id)

    assert %{note: "Price mismatch", visibility: :admins_only} =
             Repo.get_by!(CMS.Model.PageAnnotation, snapshot_id: snapshot.id)

    assert send_post.(put_req_header(authenticated, "cookie", "session=test")).status == 403
  end

  test "Widget provenance follows each speech independently even when there are no annotations",
       ctx do
    {:ok, installation} = CMS.resolve_widget_installation(ctx.id, @origin)

    {:ok, comment} =
      CMS.Comments.create_comment(
        ctx.community,
        :post,
        article_inner_id(ctx.post, ctx.community),
        mock_comment("normal reply"),
        ctx.lord,
        Ecto.UUID.generate()
      )

    assert {:ok, ordinary} = CMS.widget_submission_sources(:article_id, [ctx.post.id])
    refute Map.has_key?(ordinary, ctx.post.id)

    Repo.insert!(%CMS.Model.WidgetSubmission{
      widget_id: installation.id,
      article_id: ctx.post.id,
      origin: @origin,
      path: "/cart"
    })

    assert {:ok, posts} = CMS.widget_submission_sources(:article_id, [ctx.post.id])
    assert Map.fetch!(posts, ctx.post.id) == "customer.example"

    assert {:ok, %{site_name: "Shop"}} =
             CMS.save_widget_installation(
               ctx.community,
               ctx.lord,
               Map.put(@options, :site_name, " Shop ")
             )

    assert {:ok, %{site_name: "Shop"}} =
             CMS.save_widget_installation(ctx.community, ctx.lord, @options)

    assert {:ok, names} = CMS.Widgets.Query.site_names(:article_id, [ctx.post.id])
    assert names[ctx.post.id] == "Shop"

    assert {:ok,
            %{
              data: %{"post" => %{"widgetSiteName" => "Shop", "widgetSite" => "customer.example"}}
            }} =
             Absinthe.run(
               "query($article: ArticlePathInput!) { post(article: $article) { widgetSiteName widgetSite } }",
               GroupherServerWeb.Schema,
               variables: %{
                 "article" => %{
                   "community" => ctx.community.slug,
                   "innerId" => article_inner_id(ctx.post, ctx.community),
                   "thread" => "POST"
                 }
               }
             )

    assert {:error, _} =
             CMS.save_widget_installation(
               ctx.community,
               ctx.lord,
               Map.put(@options, :site_name, String.duplicate("a", 81))
             )

    assert {:ok, %{site_name: nil}} =
             CMS.save_widget_installation(
               ctx.community,
               ctx.lord,
               Map.put(@options, :site_name, "")
             )

    assert {:ok, comments} = CMS.widget_submission_sources(:comment_id, [comment.id])
    refute Map.has_key?(comments, comment.id)
  end

  test "public GraphQL post and reply share an anonymous signature and hide the account", ctx do
    installation = Repo.get_by!(CMS.Model.CommunityWidget, public_id: ctx.id)
    article = Repo.get!(CMS.Model.Article, ctx.post.id) |> Repo.preload(author: :user)
    user = article.author.user |> Ecto.Changeset.change(type: :anonymous) |> Repo.update!()

    source = %{widget_id: installation.id, public_id: ctx.id, origin: @origin, path: "/cart"}

    assert {:ok, {:ok, %{author_number: 1}}} =
             Repo.transaction(fn ->
               CMS.Widgets.Submissions.record_post(source, ctx.community, article, user)
             end)

    assert {:ok, %{comment: comment}} =
             CMS.Comments.Commands.Create.widget_comment(
               %{article | community: ctx.community},
               mock_comment("Same author"),
               user,
               Ecto.UUID.generate(),
               source
             )

    query = """
    query($article: ArticlePathInput!, $comment: CommentPathInput!, $community: String!) {
      postPage(filter: {community: $community}) { entries { author { login } publicAuthor { nickname login opaqueAuthorKey number } } }
      pagedCommentsParticipants(article: $article) { entries { login } }
      oneComment(comment: $comment) { author { login } publicAuthor { nickname login opaqueAuthorKey number } }
      post(article: $article) { author { login } publicAuthor { nickname login opaqueAuthorKey number } }
    }
    """

    variables = %{
      "community" => ctx.community.slug,
      "article" => %{
        "innerId" => article_inner_id(ctx.post, ctx.community),
        "community" => ctx.community.slug,
        "thread" => "POST"
      }
    }

    variables =
      Map.put(variables, "comment", %{
        "article" => variables["article"],
        "innerId" => comment.inner_id
      })

    assert {:ok,
            %{
              data: %{
                "post" => %{"author" => nil, "publicAuthor" => signature},
                "postPage" => %{
                  "entries" => [%{"author" => nil, "publicAuthor" => list_signature}]
                },
                "pagedCommentsParticipants" => %{"entries" => []},
                "oneComment" => %{"author" => nil, "publicAuthor" => reply_signature}
              }
            }} =
             Absinthe.run(query, GroupherServerWeb.Schema, variables: variables)

    assert list_signature == signature
    assert reply_signature == signature

    assert %{"login" => nil, "number" => 1, "nickname" => "匿名", "opaqueAuthorKey" => key} =
             signature

    assert is_binary(key)

    {:ok, second} = db_insert(:user)
    second = second |> Ecto.Changeset.change(type: :anonymous) |> Repo.update!()

    reply = fn author ->
      {:ok, %{comment: reply}} =
        CMS.Comments.Commands.Create.widget_comment(
          %{article | community: ctx.community},
          mock_comment("Numbered response"),
          author,
          Ecto.UUID.generate(),
          source
        )

      Repo.get_by!(CMS.Model.WidgetSubmission, comment_id: reply.id)
    end

    first_response = reply.(second)
    assert first_response.author_number == 2
    Repo.delete!(first_response)
    assert reply.(second).author_number == 2
    assert reply.(user).author_number == 1
  end

  test "reply note edits share the body version and receipt, without replacing unlisted items",
       ctx do
    {:ok, installation} = CMS.resolve_widget_installation(ctx.id, @origin)

    marks =
      for key <- ["one", "two"],
          do: %{"id" => key, "note" => key, "anchor" => %{"type" => "point"}}

    source = %{
      widget_id: installation.id,
      public_id: ctx.id,
      origin: @origin,
      path: "/cart",
      annotations: marks
    }

    {:ok, %{comment: comment}} =
      CMS.Comments.Commands.Create.widget_comment(
        %{ctx.post | community: ctx.community},
        mock_comment("Initial body"),
        ctx.lord,
        Ecto.UUID.generate(),
        source
      )

    edit = fn command, notes ->
      CMS.Comments.Commands.Update.execute(
        comment,
        mock_comment("Updated body"),
        1,
        ctx.lord,
        command,
        ctx.community,
        notes
      )
    end

    note = fn key ->
      Repo.get_by!(CMS.Model.PageAnnotation, comment_id: comment.id, item_key: key).note
    end

    changes = [%{id: "one", note: "  changed  "}]
    assert {:error, _} = edit.(Ecto.UUID.generate(), changes ++ [%{id: "absent", note: "x"}])
    assert note.("one") == "one"
    command = Ecto.UUID.generate()
    assert {:ok, _} = edit.(command, changes)
    assert {:ok, _} = edit.(command, changes)
    assert note.("one") == "changed"
    assert note.("two") == "two"

    assert {:ok, [first, _]} =
             CMS.Widgets.Discussion.management_items(ctx.post.id, ctx.community, ctx.lord)

    args = %{
      submission_id: first.submission_id,
      item_type: :annotation,
      item_key: first.item_key,
      command_id: Ecto.UUID.generate(),
      removed: true
    }

    decide = fn actor, args ->
      CMS.Widgets.Discussion.moderate_item(ctx.post.id, ctx.community, actor, args)
    end

    {:ok, outsider} = db_insert(:user)

    assert {:ok, []} =
             CMS.Widgets.Discussion.management_items(ctx.post.id, ctx.community, outsider)

    assert {:error, _} = decide.(outsider, args)
    assert {:ok, original} = decide.(ctx.lord, args)
    assert {:ok, ^original} = decide.(ctx.lord, args)
    assert {:error, _} = decide.(ctx.lord, %{args | removed: false})

    assert {:ok, [remaining]} =
             CMS.Widgets.Discussion.annotations(ctx.post.id, ctx.community.id, ctx.lord)

    refute remaining.id == args.item_key

    assert {:ok, _} =
             decide.(ctx.lord, %{args | removed: false, command_id: Ecto.UUID.generate()})

    assert {:ok, [_, _]} =
             CMS.Widgets.Discussion.annotations(ctx.post.id, ctx.community.id, ctx.lord)

    assert {:ok, %{comment: deleted}} =
             CMS.Comments.Commands.Delete.execute(
               comment,
               ctx.lord,
               Ecto.UUID.generate(),
               ctx.community
             )

    assert deleted.body.body_before_deletion == nil
    refute deleted.body.plain_text == "Updated body"
    assert {:ok, []} = CMS.Widgets.Discussion.annotations(ctx.post.id, ctx.community.id, ctx.lord)

    assert {:ok, [reply_id]} =
             CMS.Widgets.Discussion.recoverable_replies(
               comment.article_id,
               ctx.community.id,
               ctx.lord
             )

    assert reply_id == comment.inner_id

    assert {:ok, []} =
             CMS.Widgets.Discussion.recoverable_replies(comment.article_id, ctx.community.id, nil)

    recovery = Ecto.UUID.generate()

    assert {:ok, %{comment: restored}} =
             CMS.Comments.Commands.Delete.restore(deleted, ctx.lord, recovery, ctx.community)

    assert {:ok, _} =
             CMS.Comments.Commands.Delete.restore(deleted, ctx.lord, recovery, ctx.community)

    {:ok, binding} = CMS.FrontDesk.resolve_binding(comment.article_id, ctx.community.id)

    path = %{
      "article" => %{
        "community" => ctx.community.slug,
        "thread" => "POST",
        "innerId" => to_string(binding.inner_id)
      },
      "innerId" => to_string(comment.inner_id)
    }

    query =
      "mutation($path: CommentPathInput!, $id: ID!) { restoreComment(comment: $path, commandId: $id) { commandId } }"

    assert {:ok, %{data: %{"restoreComment" => %{"commandId" => ^recovery}}}} =
             Absinthe.run(query, GroupherServerWeb.Schema,
               variables: %{"path" => path, "id" => recovery},
               context: %{cur_user: ctx.lord}
             )

    assert restored.body.plain_text == "Updated body"
    assert restored.body.version == deleted.body.version + 1

    assert {:ok, [_, _]} =
             CMS.Widgets.Discussion.annotations(ctx.post.id, ctx.community.id, ctx.lord)
  end

  test "Widget replies record their own source without changing their ordinary parent", ctx do
    {:ok, installation} = CMS.resolve_widget_installation(ctx.id, @origin)
    source = %{widget_id: installation.id, public_id: ctx.id, origin: @origin, path: "/cart"}

    source =
      Map.put(source, :annotations, [
        %{
          "id" => "reply-point",
          "note" => "Reply-owned note",
          "anchor" => %{"type" => "point", "pathname" => "/cart"}
        }
      ])

    command = Ecto.UUID.generate()
    article = %{ctx.post | community: ctx.community}
    body = mock_comment("Widget top level response")

    assert {:ok, %{comment: first}} =
             CMS.Comments.Commands.Create.widget_comment(article, body, ctx.lord, command, source)

    assert {:ok, %{comment: replay}} =
             CMS.Comments.Commands.Create.widget_comment(article, body, ctx.lord, command, source)

    assert first.id == replay.id

    {:ok, %{comment: nested}} =
      CMS.Comments.Commands.Create.reply(
        first,
        mock_comment("Nested response"),
        ctx.lord,
        Ecto.UUID.generate(),
        ctx.community,
        false,
        %{source | path: "/checkout"}
      )

    assert Repo.get_by!(CMS.Model.WidgetSubmission, comment_id: first.id).path == "/cart"
    assert Repo.get_by!(CMS.Model.WidgetSubmission, comment_id: nested.id).path == "/checkout"

    assert %{note: "Reply-owned note", anchor: %{"pathname" => "/cart"}} =
             Repo.get_by!(CMS.Model.PageAnnotation, comment_id: nested.id)

    assert Repo.get_by!(CMS.Model.PageAnnotation, comment_id: first.id).item_key == "reply-point"
    assert {:ok, entries} = CMS.Widgets.Discussion.annotations(article.id, ctx.community.id, nil)
    assert Enum.map(entries, & &1.comment_inner_id) == [first.inner_id, nested.inner_id]
    url = URI.parse(List.last(entries).host_url)
    assert url.path == "/cart"
    assert "groupher-annotation=" <> ref = url.fragment

    assert {:ok, %{comment_inner_id: inner}} =
             CMS.Widgets.Discussion.resolve_locator(ref, ctx.id, @origin, nil)

    assert inner == nested.inner_id

    resolved =
      request_headers()
      |> put_req_header("content-type", "application/json")
      |> post("/api/widgets/#{ctx.id}/locator", Jason.encode!(%{ref: ref}))

    assert %{"anchor" => %{"pathname" => "/cart"}, "note" => "Reply-owned note"} =
             json_response(resolved, 200)

    visible = json_response(resolved, 200)
    assert [one, two] = visible["items"]
    assert one["selected"] == false
    assert two["selected"] == true
    assert one["author"]["login"] == two["author"]["login"]
    assert String.ends_with?(two["speech_url"], "#comment-#{nested.inner_id}")
    assert get_resp_header(resolved, "cache-control") == ["no-store"]
    mark = Repo.get_by!(CMS.Model.PageAnnotation, comment_id: nested.id)
    Repo.update!(Ecto.Changeset.change(mark, visibility: :admins_only))
    endpoint = "/api/widgets/#{ctx.id}/locator"
    payload = Jason.encode!(%{ref: ref})
    assert post(request_headers(), endpoint, payload).status == 404
    listing = Jason.encode!(%{postInnerId: visible["post_inner_id"]})

    assert %{"items" => [public_item]} =
             post(request_headers(), endpoint, listing) |> json_response(200)

    assert public_item["comment_inner_id"] == first.inner_id

    {:ok, session} = GroupherServer.Accounts.Profiles.BrowserSessions.create(ctx.lord)

    admin =
      request_headers()
      |> put_req_header("sec-fetch-site", "same-origin")
      |> put_req_header("x-groupher-csrf", "1")
      |> Plug.Test.put_req_cookie("groupher-auth.token", session.access_token)

    assert post(admin, endpoint <> "/account", payload).status == 200

    assert post(
             put_req_header(admin, "sec-fetch-site", "cross-site"),
             endpoint <> "/account",
             payload
           ).status == 403

    assert {:error, :not_found} =
             CMS.Widgets.Discussion.resolve_locator(ref, ctx.id, "https://other.example", nil)

    Repo.update!(Ecto.Changeset.change(installation, enabled: false))

    assert {:error, :not_found} =
             CMS.Widgets.Discussion.resolve_locator(ref, ctx.id, @origin, nil)

    refute Repo.get_by(CMS.Model.WidgetSubmission, article_id: article.id)
  end

  test "publication commits provenance once and rolls back an invalid installation", ctx do
    {:ok, installation} = CMS.resolve_widget_installation(ctx.id, @origin)

    source = %{
      widget_id: installation.id,
      public_id: ctx.id,
      origin: @origin,
      path: "/cart?secret=1#fragment"
    }

    source =
      Map.put(source, :environment, %{"width" => 1280, "os" => "linux", "address" => "ignored"})

    item = %{
      "id" => "point-a",
      "note" => "Initial note",
      "anchor" => %{"type" => "point"},
      "visibility" => "admins_only"
    }

    source = Map.put(source, :annotations, [item])

    attrs = %{
      title: "Ignored client title",
      body_bag:
        mock_body_bag(Jason.encode!([%{type: "p", children: [%{text: "  👨‍👩‍👧‍👦  一二三四五六七八九十甲乙丙丁戊"}]}]))
    }

    publish = fn command, provenance ->
      CMS.Articles.create_and_publish_article(ctx.community, :post, attrs, ctx.lord,
        command_id: command,
        widget_submission: provenance
      )
    end

    command = Ecto.UUID.generate()
    assert {:ok, %{article: %{id: article_id}}} = publish.(command, source)
    assert {:ok, %{article: %{id: ^article_id}}} = publish.(command, source)
    assert Repo.get!(CMS.Model.PostState, article_id).cat == :idea
    assert {:error, _} = publish.(command, Map.put(source, :category, "bug"))

    for {choice, expected} <- [{"bug", :bug}, {"discussion", :discussion}] do
      assert {:ok, %{article: %{id: id}}} =
               publish.(Ecto.UUID.generate(), Map.put(source, :category, choice))

      assert Repo.get!(CMS.Model.PostState, id).cat == expected
    end

    assert {:error, :invalid_widget_category} =
             publish.(Ecto.UUID.generate(), Map.put(source, :category, "unknown"))

    snapshot = Repo.get_by!(CMS.Model.ArticleSnapshot, article_id: article_id)

    assert %{note: "Initial note", visibility: :admins_only} =
             Repo.get_by!(CMS.Model.PageAnnotation, snapshot_id: snapshot.id)

    work = Repo.get!(CMS.Model.ArticleWorkingCopy, snapshot.source_working_copy_id)
    article = Repo.get!(CMS.Model.Article, article_id)

    assert {:ok, _} =
             CMS.save_article_working_copy(
               article,
               ctx.community,
               work.id,
               %{annotation_notes: [%{id: "point-a", note: "Unpublished change"}]},
               work.revision,
               ctx.lord,
               Ecto.UUID.generate()
             )

    assert Repo.get_by!(CMS.Model.PageAnnotation, working_copy_id: work.id).note ==
             "Unpublished change"

    assert Repo.get_by!(CMS.Model.PageAnnotation, snapshot_id: snapshot.id).note == "Initial note"

    assert {:error, :invalid_page_annotations} =
             publish.(Ecto.UUID.generate(), %{source | annotations: [item, item]})

    assert {:ok, nil} = CMS.Widgets.Discussion.post_summary(article_id, ctx.community.id, nil)

    assert {:ok, "Initial note"} =
             CMS.Widgets.Discussion.post_summary(article_id, ctx.community.id, ctx.lord)

    assert {:ok, []} = CMS.Widgets.Discussion.annotations(article_id, ctx.community.id, nil)

    assert {:ok, [%{note: "Initial note"}]} =
             CMS.Widgets.Discussion.annotations(article_id, ctx.community.id, ctx.lord)

    query = """
    query PostPageAnnotations($article: ArticlePathInput!, $community: String!) {
      post(article: $article) { pageAnnotations(community: $community) { id note publicAuthor { login } } }
    }
    """

    article = Repo.get!(CMS.Model.Article, article_id)

    variables = %{
      "article" => %{
        "community" => ctx.community.slug,
        "innerId" => article_inner_id(article, ctx.community),
        "thread" => "POST"
      },
      "community" => ctx.community.slug
    }

    for {reader, expected} <- [
          {nil, []},
          {ctx.lord,
           [
             %{
               "id" => "point-a",
               "note" => "Initial note",
               "publicAuthor" => %{"login" => ctx.lord.login}
             }
           ]}
        ] do
      assert {:ok, %{data: %{"post" => %{"pageAnnotations" => ^expected}}}} =
               Absinthe.run(query, GroupherServerWeb.Schema,
                 variables: variables,
                 context: %{cur_user: reader}
               )
    end

    assert {:ok, notes} =
             CMS.Widgets.Query.working_copy_notes({ctx.lord.id, ctx.community.slug}, [work.id])

    assert notes[work.id] == [%{id: "point-a", note: "Unpublished change"}]

    assert {:ok, %{}} =
             CMS.Widgets.Query.working_copy_notes({ctx.lord.id, "another-community"}, [work.id])

    saved = Repo.reload!(work)
    public = Repo.get_by!(CMS.Model.ArticlePublic, article_id: article_id)

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               ctx.community,
               %{working_copy_id: saved.id, revision: saved.revision},
               public.snapshot_id,
               ctx.lord,
               Ecto.UUID.generate()
             )

    assert {:ok, "Unpublished change"} =
             CMS.Widgets.Discussion.post_summary(article_id, ctx.community.id, ctx.lord)

    assert Repo.get_by!(CMS.Model.PageAnnotation, snapshot_id: snapshot.id).note == "Initial note"

    assert snapshot.title == "👨‍👩‍👧‍👦 一二三四五六七八九十甲乙丙"

    assert %{path: "/cart", environment: nil} =
             Repo.get_by!(CMS.Model.WidgetSubmission, article_id: article_id)

    assert {:error, _} =
             CMS.save_widget_installation(
               ctx.community,
               ctx.lord,
               Map.put(@options, :url_query_allowlist, ["accessToken"])
             )

    assert {:ok, _} =
             CMS.save_widget_installation(
               ctx.community,
               ctx.lord,
               Map.put(@options, :url_query_allowlist, ["variant"])
             )

    assert {:ok, _} =
             CMS.save_widget_installation(
               ctx.community,
               ctx.lord,
               Map.merge(@options, %{url_query_allowlist: ["variant"], capture_environment: true})
             )

    assert {:ok, %{article: %{id: filtered_id}}} =
             publish.(Ecto.UUID.generate(), %{
               source
               | path: "/cart?variant=red&secret=1&variant=blue#fragment"
             })

    {:ok, reader} = db_insert(:user)

    assert {:ok, nil} =
             CMS.Widgets.Discussion.environment(filtered_id, nil, ctx.community.id, reader)

    assert {:ok, nil} =
             CMS.Widgets.Discussion.environment(filtered_id, nil, ctx.community.id, nil)

    assert {:ok, %{"os" => "linux", "width" => 1280} = captured} =
             CMS.Widgets.Discussion.environment(filtered_id, nil, ctx.community.id, ctx.lord)

    assert map_size(captured) == 2
    filtered = Repo.get!(CMS.Model.Article, filtered_id)

    env_query =
      "query($article: ArticlePathInput!, $community: String!) { post(article: $article) { widgetEnvironment(community: $community) { os width } } }"

    env_args = %{
      "community" => ctx.community.slug,
      "article" => %{
        "community" => ctx.community.slug,
        "innerId" => article_inner_id(filtered, ctx.community),
        "thread" => "POST"
      }
    }

    for {viewer, expected} <- [{ctx.lord, captured}, {reader, nil}, {nil, nil}] do
      assert {:ok, %{data: %{"post" => %{"widgetEnvironment" => ^expected}}}} =
               Absinthe.run(env_query, GroupherServerWeb.Schema,
                 variables: env_args,
                 context: %{cur_user: viewer}
               )
    end

    assert %{path: "/cart?variant=red&variant=blue"} =
             Repo.get_by!(CMS.Model.WidgetSubmission, article_id: filtered_id)

    assert {:error, _} = publish.(command, %{source | path: "/checkout"})
    count = Repo.aggregate(CMS.Model.Article, :count)

    assert {:error, _} =
             publish.(Ecto.UUID.generate(), %{source | origin: "https://other.example"})

    assert Repo.aggregate(CMS.Model.Article, :count) == count
  end

  test "published operation documents stay immutable" do
    for {name, hash} <- @published_document_hashes do
      assert Operations.documents()
             |> Map.fetch!(name)
             |> then(&:crypto.hash(:sha256, &1))
             |> Base.encode16(case: :lower) == hash
    end
  end

  defp path(id), do: "/api/widget/graphql?widgetId=" <> id

  defp request_headers(origin \\ @origin) do
    build_conn()
    |> put_req_header("origin", origin)
    |> put_req_header("content-type", "application/json")
  end

  defp payload(operation), do: Jason.encode!(%{operation: operation, variables: %{}})
  defp query(endpoint, operation), do: request_headers() |> post(endpoint, payload(operation))
end
