defmodule GroupherServer.CMS.Interactions.Consumers do
  @moduledoc """
  按登记角色进入正式互动下游消费者。

      InteractionConsumer -> Analysis / Effects / Publications
  """
  alias __MODULE__.{Analysis, Effects, Publications}

  @doc "运行一个登记的互动下游角色。"
  def run(:analysis), do: Analysis.run()
  def run(role) when role in [:search, :cache, :ticket_repair], do: Publications.run(role)
  def run(role) when role in [:ticket, :achievement, :notification], do: Effects.run(role)
end
