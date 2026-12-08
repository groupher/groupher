defmodule GroupherServer.CMS.Tickets.Dependencies do
  @moduledoc """
  Maintains endpoint order for receipt-backed dependency edits inside their transaction.

      Ticket command -> community graph lock -> endpoint cycle check -> dependency edge
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Tickets.{ErrorCat, Model.Dependency}

  @doc "Applies one idempotent edge addition or removal under the community graph lock."
  def change(community, successor, %{
        predecessor_id: pred,
        predecessor_endpoint: p,
        successor_endpoint: s,
        present: present
      })
      when p in [:start, :finish] and s in [:start, :finish] and is_boolean(present) do
    edge = %Dependency{
      community_id: community.id,
      predecessor_id: pred,
      predecessor_endpoint: p,
      successor_id: successor,
      successor_endpoint: s
    }

    query =
      from(d in Dependency,
        where:
          d.community_id == ^community.id and d.predecessor_id == ^pred and
            d.successor_id == ^successor and d.predecessor_endpoint == ^p and
            d.successor_endpoint == ^s
      )

    cond do
      present and pred == successor ->
        {:error, ErrorCat.dependency_cycle()}

      not present ->
        {count, _} = Repo.delete_all(query)
        {:ok, count > 0}

      Repo.exists?(query) ->
        {:ok, false}

      cyclic?(community.id, {successor, s}, {pred, p}) ->
        {:error, ErrorCat.dependency_cycle()}

      true ->
        with {:ok, _edge} <- Repo.insert(edge), do: {:ok, true}
    end
  end

  def change(_, _, _), do: {:error, ErrorCat.invalid_ticket_content()}

  defp cyclic?(community_id, from_node, target) do
    edges =
      Repo.all(
        from(d in Dependency,
          where: d.community_id == ^community_id,
          select: {d.predecessor_id, d.predecessor_endpoint, d.successor_id, d.successor_endpoint}
        )
      )

    outgoing = Enum.group_by(edges, fn {a, p, _, _} -> {a, p} end, fn {_, _, b, s} -> {b, s} end)
    reachable?([from_node], target, outgoing, MapSet.new())
  end

  defp reachable?([], _, _, _), do: false
  defp reachable?([target | _], target, _, _), do: true

  defp reachable?([{id, endpoint} = node | rest], target, outgoing, seen) do
    if MapSet.member?(seen, node) do
      reachable?(rest, target, outgoing, seen)
    else
      next = Map.get(outgoing, node, [])
      next = if endpoint == :start, do: [{id, :finish} | next], else: next
      reachable?(next ++ rest, target, outgoing, MapSet.put(seen, node))
    end
  end
end
