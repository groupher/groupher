defmodule GroupherServer.Test.PostUpvoteFixture do
  @moduledoc "Runs the actual reliable publication and Ticket handoff for fixture interactions."

  import ExUnit.Assertions
  alias GroupherServer.CMS
  alias CMS.Interactions.{Consumers, Projection.AsyncStats}
  alias CMS.Model.{Article, Community}
  alias CMS.Outbox.InteractionDispatcher

  def project!(%Article{}), do: publish!()
  def project!(%Community{}), do: publish!()

  defp publish! do
    dispatch!()
    publish_stats!()
    assert {:ok, _} = Consumers.run(:ticket)
    assert {:ok, _} = Consumers.run(:achievement)
    :ok
  end

  defp dispatch! do
    case InteractionDispatcher.dispatch() do
      {:ok, 0} -> :ok
      {:ok, _} -> dispatch!()
      error -> flunk(inspect(error))
    end
  end

  defp publish_stats! do
    case AsyncStats.run() do
      {:ok, []} ->
        :ok

      {:ok, rows} ->
        assert Enum.all?(rows, &match?(%{revision: _}, &1))
        publish_stats!()

      error ->
        flunk(inspect(error))
    end
  end
end
