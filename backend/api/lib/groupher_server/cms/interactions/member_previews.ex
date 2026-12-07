defmodule GroupherServer.CMS.Interactions.MemberPreviews do
  @moduledoc """
  Schedules and publishes bounded member lists from committed reaction facts.

      reaction writer or Oban job -> MemberPreviews -> pending or published preview
  """

  alias __MODULE__.{Generation, Workflow}

  @doc "Requests a refresh in the reaction writer's transaction."
  defdelegate request(info, target_id, reaction), to: Workflow

  @doc "Publishes a due generation if its batch still owns this list."
  defdelegate refresh(batch_id), to: Workflow

  @doc "Restarts due batches whose jobs can no longer run."
  defdelegate recover(), to: Workflow

  @doc "Refreshes persisted lists that display a changed account."
  defdelegate profile_changed(user), to: Workflow

  @doc "Checks persisted lists against facts and queues generation for changed lists."
  defdelegate generate(), to: Generation, as: :run
end
