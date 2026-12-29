defmodule GroupherServer.Test.Subs.MatchRegistry do
  @moduledoc "供 Subs 单独验收显式使用的隔离 EventHub 装配。"

  alias GroupherServer.{EventHub, Subs}

  def registry! do
    EventHub.assemble_fixture!(
      [Subs.MatchEvents],
      [isolated_subs_inbox: :runner],
      [],
      [],
      %{instance: "test", build: "subs-match"}
    )
  end
end
