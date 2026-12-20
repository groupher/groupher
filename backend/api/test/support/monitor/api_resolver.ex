defmodule GroupherServer.Test.MonitorApiResolver do
  @moduledoc false
  alias GroupherServer.CMS
  def run(_, %{mood: "fail"}, _), do: {:error, CMS.ErrorCat.invalid_body("private-marker")}
  def run(_, %{mood: "raise"}, _), do: raise("private-marker")
  def run(_, %{mood: "timeout"}, _), do: exit(:timeout)
  def run(_, _, _), do: {:ok, "accepted"}
end
