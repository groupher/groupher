defmodule GroupherServer.Test.MonitorClosedAdapter do
  @moduledoc false

  def read_req_body(payload, opts), do: Plug.Adapters.Test.Conn.read_req_body(payload, opts)
  def send_resp(_, _, _, _), do: {:error, :closed}
end
