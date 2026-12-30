defmodule GroupherServer.TestWeb.DocExportTest do
  use GroupherServer.TestMate, async: false

  import Plug.Conn
  alias Accounts.Profiles.BrowserSessions

  setup do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = db_insert(:community)
    {:ok, session} = BrowserSessions.create(actor)

    conn =
      build_conn()
      |> Plug.Test.put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("x-groupher-csrf", "1")

    {:ok, conn: conn, slug: community.slug}
  end

  test "冻结选择与下载均需要登录会话，拒绝 URL 凭据及重复键", ctx do
    input = %{community: ctx.slug, token: "forged"}

    selection = %{
      community: ctx.slug,
      collectionIds: [Ecto.UUID.generate()],
      scope: "public",
      format: "native",
      excludeExternal: false
    }

    denied(build_conn(), "prepare", selection, 403, "export_forbidden")
    denied(build_conn(), "download", input, 403, "export_forbidden")
    denied(ctx.conn, "download?token=secret", input, 400, "import_input_invalid")

    denied(
      ctx.conn,
      "download",
      ~s({"community":"a","token":"one","token":"two"}),
      400,
      "import_input_invalid"
    )
  end

  test "拒绝伪造凭据、额外用户身份和无效集合选择", ctx do
    input = %{community: ctx.slug, token: "forged"}
    denied(ctx.conn, "download", input, 403, "export_forbidden")

    denied(
      delete_req_header(ctx.conn, "x-groupher-csrf"),
      "download",
      input,
      403,
      "export_forbidden"
    )

    denied(
      put_req_header(ctx.conn, "origin", "https://example.invalid"),
      "download",
      input,
      403,
      "export_forbidden"
    )

    denied(
      put_req_header(ctx.conn, "authorization", "Bearer ignored"),
      "download",
      input,
      403,
      "export_forbidden"
    )

    denied(ctx.conn, "download", Map.put(input, :actorId, 1), 400, "import_input_invalid")

    id = Ecto.UUID.generate()

    for ids <- [[], [id, id], ["invalid"], List.duplicate(id, 301)] do
      selection = %{
        community: ctx.slug,
        collectionIds: ids,
        scope: "public",
        format: "native",
        excludeExternal: false
      }

      denied(ctx.conn, "prepare", selection, 400, "import_input_invalid")
    end
  end

  defp denied(conn, action, body, status, code) do
    raw = if is_binary(body), do: body, else: Jason.encode!(body)

    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/docs/export/" <> action, raw)

    assert json_response(conn, status) == %{"errorCode" => code, "retryable" => false}
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "content-disposition") == []
  end
end
