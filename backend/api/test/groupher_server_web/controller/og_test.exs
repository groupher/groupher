defmodule GroupherServerWeb.Test.Controller.OG do
  @moduledoc """
  Verifies the editor link preview response with stubbed HTTP requests.
  """

  use GroupherServer.TestMate

  setup do
    previous = Req.default_options()
    Req.default_options(plug: {Req.Test, __MODULE__}, retry: false)
    on_exit(fn -> Req.default_options(previous) end)
  end

  test "parses metadata after a permitted redirect" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn |> Plug.Conn.put_resp_header("location", "/article") |> Plug.Conn.send_resp(302, "")
    end)

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/article"

      Plug.Conn.send_resp(conn, 200, """
      <meta property="og:title" content="Preview" />
      <meta property="og:description" content="Article description" />
      <meta property="og:image" content="https://8.8.8.8/image.webp" />
      """)
    end)

    assert %{
             "success" => 1,
             "meta" => %{
               "title" => "Preview",
               "description" => "Article description",
               "image" => %{"url" => "https://8.8.8.8/image.webp"}
             }
           } = preview(%{url: "https://8.8.8.8/start"})

    Req.Test.verify!(__MODULE__)
  end

  test "uses a shortened description when Open Graph has no title" do
    Req.Test.expect(__MODULE__, fn conn ->
      Plug.Conn.send_resp(
        conn,
        200,
        ~s(<meta property="og:description" content="Article description" />)
      )
    end)

    assert %{
             "success" => 1,
             "meta" => %{
               "title" => "Article ",
               "description" => "Article description",
               "image" => %{"url" => nil}
             }
           } = preview(%{url: "https://8.8.8.8/article"})

    Req.Test.verify!(__MODULE__)
  end

  test "rejects a redirect outside the permitted URL schemes" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("location", "ftp://8.8.8.8/article")
      |> Plug.Conn.send_resp(302, "")
    end)

    assert_fallback(%{url: "https://8.8.8.8/start"}, "https://8.8.8.8/favicon.ico")
    Req.Test.verify!(__MODULE__)
  end

  test "falls back after one failed page lookup" do
    Req.Test.expect(__MODULE__, &Plug.Conn.send_resp(&1, 404, ""))

    assert_fallback(%{url: "https://8.8.8.8/missing"}, "https://8.8.8.8/favicon.ico")
    Req.Test.verify!(__MODULE__)
  end

  test "uses the fetched page's icon when there is no Open Graph metadata" do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "GET"
      Plug.Conn.send_resp(conn, 200, ~s(<link rel="icon" href="/article-icon.png" />))
    end)

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "HEAD"
      assert conn.request_path == "/article-icon.png"

      conn
      |> Plug.Conn.put_resp_header("content-type", "image/png")
      |> Plug.Conn.send_resp(200, "")
    end)

    assert_fallback(%{url: "https://8.8.8.8/article"}, "https://8.8.8.8/article-icon.png")
    Req.Test.verify!(__MODULE__)
  end

  test "bounds redirect chains and falls back on a redirect without a location" do
    Req.Test.expect(__MODULE__, 6, fn conn ->
      conn |> Plug.Conn.put_resp_header("location", "/loop") |> Plug.Conn.send_resp(302, "")
    end)

    Req.Test.expect(__MODULE__, &Plug.Conn.send_resp(&1, 302, ""))

    assert_fallback(%{url: "https://8.8.8.8/loop"}, "https://8.8.8.8/favicon.ico")
    assert_fallback(%{url: "https://8.8.8.8/no-location"}, "https://8.8.8.8/favicon.ico")
    Req.Test.verify!(__MODULE__)
  end

  test "unsafe and absent URLs return a fallback without an HTTP lookup" do
    assert %{"success" => 0, "meta" => %{"title" => "unknown-error"}} =
             preview(%{url: "http://127.0.0.1/admin"})

    assert_fallback(%{}, "https://example.com/favicon.ico")
  end

  defp preview(params) do
    get(build_conn(), "/api/og-info", params) |> json_response(200)
  end

  defp assert_fallback(params, image_url) do
    assert %{
             "success" => 0,
             "meta" => %{
               "title" => "unknown-error",
               "description" => nil,
               "image" => %{"url" => ^image_url}
             }
           } = preview(params)
  end
end
