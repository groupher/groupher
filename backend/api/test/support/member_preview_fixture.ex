defmodule GroupherServer.Test.MemberPreviewFixture do
  @moduledoc "Runs actual reliable member preview publications inside the fixture transaction."

  import ExUnit.Assertions
  alias GroupherServer.CMS
  alias CMS.Interactions.MemberPreviews
  alias CMS.Outbox.InteractionDispatcher

  @doc "Dispatches fixture sources then publishes outstanding previews."
  def refresh_emotions!(_comments) do
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    refresh!()
  end

  def refresh! do
    case MemberPreviews.run() do
      {:ok, []} ->
        :ok

      {:ok, outcomes} ->
        assert Enum.all?(outcomes, &(&1 == :published))
        refresh!()

      error ->
        flunk(inspect(error))
    end
  end
end
