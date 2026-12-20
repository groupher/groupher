defmodule GroupherServer.Test.InteractionCacheFixture do
  @moduledoc "Configures a local Plug response for the actual Cloudflare purge adapter in isolated interaction tests."
  alias GroupherServer.PublicCache.Cloudflare

  def configure! do
    previous = Application.fetch_env(:groupher_server, Cloudflare)

    Application.put_env(:groupher_server, Cloudflare,
      zone_id: "interaction-test",
      api_token: "interaction-test",
      req_options: [plug: {__MODULE__, []}]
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
  def call(conn, _options), do: Req.Test.json(conn, %{success: true})
end
