defmodule GroupherServer.Seed.MonitorApiResolver do
  @moduledoc "仅本地 seed 的受控三根字段执行样本，不挂载公共路由。"
  alias GroupherServer.CMS
  def run(_, %{mood: "fail"}, _), do: {:error, CMS.ErrorCat.invalid_body("private-marker")}
  def run(_, %{mood: "raise"}, _), do: raise("private-marker")
  def run(_, %{mood: "timeout"}, _), do: exit(:timeout)
  def run(_, _, _), do: {:ok, "accepted"}
end
