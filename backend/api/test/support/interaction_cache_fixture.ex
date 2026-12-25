defmodule GroupherServer.Test.InteractionCacheFixture do
  @moduledoc "Configures a local Plug response for the actual Cloudflare purge adapter in isolated interaction tests."
  alias GroupherServer.PublicCache
  alias PublicCache.Cloudflare

  def configure!(notify \\ nil) do
    previous = Application.fetch_env(:groupher_server, Cloudflare)

    Application.put_env(:groupher_server, Cloudflare,
      zone_id: "interaction-test",
      api_token: "interaction-test",
      req_options: [plug: {__MODULE__, notify}]
    )

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, config} -> Application.put_env(:groupher_server, Cloudflare, config)
        :error -> Application.delete_env(:groupher_server, Cloudflare)
      end
    end)

    :ok
  end

  def init(options), do: options

  def call(conn, notify) when is_pid(notify) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    send(notify, {:interaction_cache_tags, Jason.decode!(body)["tags"]})
    Req.Test.json(conn, %{success: true})
  end

  def call(conn, _options), do: Req.Test.json(conn, %{success: true})
end
