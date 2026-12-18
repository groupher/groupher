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
