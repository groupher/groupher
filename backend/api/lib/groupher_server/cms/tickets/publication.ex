defmodule GroupherServer.CMS.Tickets.Publication do
  @moduledoc """
      Captures the source Snapshot heads and public Updates reviewed for one publication.

      Internal read -> ephemeral preview anchor -> locked Publish comparison
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Community, TicketUpdate}

  @doc "Reconciles a Ticket review change in the caller's existing resource transaction."
  defdelegate reconcile_restrictions_in_transaction(
                community,
                ticket_id,
                actor,
                operation_ref
              ), to: CMS.Tickets.Persist, as: :review_block_changed

  @doc "Hashes the currently visible source heads and effective PUBLIC Updates without persisting a version."
  def preview_anchor(%Community{} = community, ticket_id) do
    Map.fetch!(preview_anchors(community, [ticket_id]), ticket_id)
  end

  @doc "Builds preview anchors for a page using its existing Community and set-based reads."
  def preview_anchors(%Community{} = community, ticket_ids) do
    visible = CMS.Tickets.VisibleSources.publication_links(community)

    sources =
      Repo.all(
        from(s in subquery(visible),
          where: s.ticket_id in ^ticket_ids,
          order_by: s.source_id,
          select: {s.ticket_id, {s.source_id, s.post_id, s.snapshot_id}}
        )
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    updates =
      Repo.all(
        from(update in TicketUpdate,
          left_join: replacement in TicketUpdate,
          on: replacement.supersedes_id == update.id,
          where:
            update.ticket_id in ^ticket_ids and update.visibility == :public and
              is_nil(replacement.id),
          order_by: update.id,
          select: {update.ticket_id, update.id}
        )
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Map.new(ticket_ids, fn id ->
      fingerprint =
        :crypto.hash(
          :sha256,
          :erlang.term_to_binary({Map.get(sources, id, []), Map.get(updates, id, [])})
        )
        |> Base.encode16(case: :lower)

      {id, fingerprint}
    end)
  end
end
