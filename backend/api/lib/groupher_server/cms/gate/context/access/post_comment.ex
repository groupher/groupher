defmodule GroupherServer.CMS.Gate.Context.Access.PostComment do
  @moduledoc """
  Canonical Post and request binding admitted for one top-level Comment.

      Gate -> comment persistence, numbering and metric attribution
  """

  @enforce_keys [:article, :community, :binding, :question?]
  defstruct @enforce_keys
end
