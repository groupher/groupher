defmodule GroupherServerWeb.Test.Controller.OG do
  @moduledoc """
  test open-graph feather
  """
  use GroupherServer.TestMate

  test "uses only the editor adapter on success and uses metadata for fetch failures" do
    Process.put(:trace_og_adapters, true)

    assert %{"success" => 1, "meta" => %{"title" => "GitHub"}} =
             get(build_conn(), "/api/og-info", %{url: "https://github.com"})
             |> json_response(200)

    assert_received {:editor_fetch, "https://github.com"}
    refute_received {:favicon_fetch, _}

    for {host, image} <- [
          {"8.8.8.8", "https://8.8.8.8/preview.png"},
          {"www.apple.com", "https://www.apple.com/favicon.ico"},
          {"1.1.1.1", "https://1.1.1.1/favicon.ico"}
        ] do
      url = "https://" <> host

      assert %{
               "success" => 0,
               "meta" => %{
                 "title" => "unknown-error",
                 "description" => nil,
                 "image" => %{"url" => ^image}
               }
             } =
               get(build_conn(), "/api/og-info", %{url: url})
               |> json_response(200)

      assert_received {:editor_fetch, ^url}
      assert_received {:favicon_fetch, ^url}
    end
  end

  test "unsafe and absent URLs maintain the failure response without fetching an unsafe target" do
    Process.put(:trace_og_adapters, true)

    assert %{"success" => 0, "meta" => %{"title" => "unknown-error"}} =
             get(build_conn(), "/api/og-info", %{url: "http://127.0.0.1/admin"})
             |> json_response(200)

    refute_received {:editor_fetch, _}
    refute_received {:favicon_fetch, _}

    assert %{
             "success" => 0,
             "meta" => %{"image" => %{"url" => "https://example.com/favicon.ico"}}
           } = get(build_conn(), "/api/og-info") |> json_response(200)
  end

  test "should return valid structure when query url is valid" do
    conn = build_conn()

    res = get(conn, "/api/og-info", %{url: "https://github.com"})
    res = json_response(res, 200)

    assert Map.has_key?(res, "success")
    assert Map.has_key?(res, "meta")

    meta = res["meta"]
    assert Map.has_key?(meta, "description")
    assert Map.has_key?(meta, "image")
    assert Map.has_key?(meta, "title")

    image = get_in(res, ["meta", "image"])

    assert Map.has_key?(image, "url")
  end

  test "should return valid structure & error msg when query domain is not exist" do
    conn = build_conn()

    res = get(conn, "/api/og-info", %{url: "https://jfiel.com"})
    res = json_response(res, 200)

    assert Map.has_key?(res, "success")
    assert Map.has_key?(res, "meta")

    success = res["success"]
    assert success == 0

    meta = res["meta"]
    assert Map.has_key?(meta, "description")
    assert Map.has_key?(meta, "image")
    assert Map.has_key?(meta, "title")

    title = get_in(res, ["meta", "title"])
    description = get_in(res, ["meta", "description"])
    assert title == "unknown-error"
    assert description == nil

    image = get_in(res, ["meta", "image"])

    assert Map.has_key?(image, "url")
  end

  test "should block unsafe url input" do
    conn = build_conn()

    res = get(conn, "/api/og-info", %{url: "http://127.0.0.1/admin"})
    res = json_response(res, 200)

    assert res["success"] == 0
    assert get_in(res, ["meta", "title"]) == "unknown-error"
  end

  test "return empty valid structure when url not follow open-graph" do
    conn = build_conn()

    url = "https://github.com"
    res = get(conn, "/api/og-info", %{url: url})
    res = json_response(res, 200)

    assert Map.has_key?(res, "success")
    assert Map.has_key?(res, "meta")

    success = res["success"]
    assert success == 1

    meta = res["meta"]
    assert Map.has_key?(meta, "description")
    assert Map.has_key?(meta, "image")
    assert Map.has_key?(meta, "title")

    title = get_in(res, ["meta", "title"])
    assert is_nil(title) == false

    description = get_in(res, ["meta", "description"])
    assert is_nil(description) == false

    image = get_in(res, ["meta", "image"])
    assert Map.has_key?(image, "url")

    assert is_nil(image["url"]) == false
  end

  test "return empty valid structure when title nil but description not nil" do
    conn = build_conn()

    url = "https://zhuanlan.zhihu.com"
    res = get(conn, "/api/og-info", %{url: url})
    res = json_response(res, 200)

    assert Map.has_key?(res, "success")
    assert Map.has_key?(res, "meta")

    success = res["success"]
    assert success == 1

    meta = res["meta"]
    assert Map.has_key?(meta, "description")
    assert Map.has_key?(meta, "image")
    assert Map.has_key?(meta, "title")

    title = get_in(res, ["meta", "title"])
    description = get_in(res, ["meta", "description"])

    assert title == "zhihu st"
    assert description == "zhihu story feed"

    image = get_in(res, ["meta", "image"])
    assert Map.has_key?(image, "url")
    assert image["url"] == nil
  end

  test "an unexpected response format returns the editor fallback with HTTP 200" do
    Process.put(:trace_og_adapters, true)
    url = "https://unexpected-format.example/post"

    assert %{
             "success" => 0,
             "meta" => %{
               "title" => "unknown-error",
               "description" => nil,
               "image" => %{"url" => "https://unexpected-format.example/favicon.ico"}
             }
           } = get(build_conn(), "/api/og-info", %{url: url}) |> json_response(200)

    assert_received {:editor_fetch, ^url}
    assert_received {:favicon_fetch, ^url}
  end
end
