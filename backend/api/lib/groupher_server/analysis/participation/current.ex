defmodule GroupherServer.Analysis.Participation.Current do
  @moduledoc """
  Computes current users and their effective interaction methods for one source.

      Gate-visible CMS facts -> user and current methods -> source roster
  """
  import Ecto.Query
  alias GroupherServer.CMS

  @reason_order ~w(comment upvote emotion)

  @doc "Groups current facts on a single source into one row and the effective methods per account."
  def users(community_id, target) do
    facts = CMS.current_interaction_facts(community_id, target)

    reasons =
      from(f in subquery(facts),
        distinct: true,
        select: %{user_id: f.user_id, method: f.method}
      )

    from(f in subquery(reasons),
      group_by: f.user_id,
      select: %{
        user_id: f.user_id,
        reasons:
          fragment(
            "array_agg(? ORDER BY array_position(?::text[], ?))",
            f.method,
            type(^@reason_order, {:array, :string}),
            f.method
          )
      }
    )
  end
end
