defmodule GroupherServer.Test.LinkMetadataPreview do
  use ExUnit.Case, async: false

  alias GroupherServer.LinkMetadata
  alias LinkMetadata.Query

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

      Plug.Conn.send_resp(conn, 200, ~s(<meta property="og:title" content="Preview" />))
    end)

    assert {:ok, %{title: "Preview"}} = Query.get_editor_link_preview("https://8.8.8.8/start")
    Req.Test.verify!(__MODULE__)
  end

  test "rejects a redirect outside the permitted URL schemes" do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("location", "ftp://8.8.8.8/article")
      |> Plug.Conn.send_resp(302, "")
    end)

    assert {:error, %{image_url: "https://8.8.8.8/favicon.ico"}} =
             Query.get_editor_link_preview("https://8.8.8.8/start")

    Req.Test.verify!(__MODULE__)
  end

  test "falls back after one failed page lookup" do
    Req.Test.expect(__MODULE__, &Plug.Conn.send_resp(&1, 404, ""))

    assert {:error, %{image_url: "https://8.8.8.8/favicon.ico"}} =
             Query.get_editor_link_preview("https://8.8.8.8/missing")

    Req.Test.verify!(__MODULE__)
  end
end
