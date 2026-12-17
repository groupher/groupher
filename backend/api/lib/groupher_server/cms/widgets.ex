defmodule GroupherServer.CMS.Widgets do
  @moduledoc """
  Owns public installation admission and community Lord management.

      CMS -> installation configuration or lookup -> Widget management or public reader
  """
  alias __MODULE__.{Policy, Query, Workflow}

  @doc "Validates the exact public installation ID format."
  defdelegate valid_public_id?(value), to: Policy
  @doc "Finds an enabled installation authorized for this exact origin."
  defdelegate resolve(public_id, origin), to: Query
  @doc "Loads settings for the current community Lord."
  defdelegate settings(community, actor), to: Workflow
  @doc "Saves the origin list and enabled state and records committed changes."
  defdelegate save(community, actor, args), to: Workflow
  @doc "Replaces the expected public ID under the installation lock."
  defdelegate rotate(community, actor, public_id), to: Workflow
end
