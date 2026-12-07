defmodule GroupherServer.Analysis.Participation.Current do
  @moduledoc """
  Computes current users and their effective interaction methods for one source.

      Gate-visible CMS facts -> user and current methods -> source roster
  """
  import Ecto.Query
  alias GroupherServer.CMS

  @doc "Groups current facts on a single source into one row and the effective methods per account."
  def users(community_id, target) do
    current = CMS.current_interaction_facts(community_id, target)

    from(f in subquery(current),
      group_by: f.user_id,
      select: %{
        user_id: f.user_id,
        reasons: fragment("array_agg(DISTINCT ? ORDER BY ?)", f.method, f.method)
      }
    )
  end
end
