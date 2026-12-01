defmodule GroupherServer.CMS.Dashboard.Presenter do
  @moduledoc """
  Loads the Dashboard payload for a command's `present` stage.

      Command present -> Dashboard.Presenter -> Gate read check -> Dashboard.Persist

  Receipt recovery skips the write-time gate, so the present stage re-checks the
  caller's current read access instead of assuming it. A denied read surfaces
  the gate's own permission error; any other read failure stays retryable by the
  client.
  """

  alias GroupherServer.CMS
  alias GroupherServer.CMS.Dashboard.Persist

  @spec dashboard(map(), map()) :: {:ok, map()} | {:error, term()}
  def dashboard(actor, community) do
    with {:ok, _community} <- CMS.Gate.access_check(actor, :read, community),
         {:ok, dashboard} <- Persist.get_dashboard(community) do
      {:ok, dashboard}
    else
      {:error, %CMS.Gate.Decision{} = decision} ->
        error = CMS.Gate.Decision.primary_error(decision)
        {:error, error || CMS.Gate.ErrorCat.permission_denied()}

      {:error, _reason} ->
        {:error, CMS.ErrorCat.command_resolution_pending()}
    end
  end
end
