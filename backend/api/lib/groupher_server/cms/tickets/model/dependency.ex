defmodule GroupherServer.CMS.Tickets.Model.Dependency do
  @moduledoc """
  A directed scheduling constraint between two Ticket milestones within a Community.

      Predecessor milestone -> advisory dependency -> successor milestone
  """
  use Ecto.Schema
  @primary_key {:id, Ecto.UUID, autogenerate: true}
  @schema_prefix Helper.Constant.DBPrefix.cms()

  schema "ticket_dependencies" do
    field(:community_id, :integer)
    field(:predecessor_id, Ecto.UUID)
    field(:successor_id, Ecto.UUID)
    field(:predecessor_endpoint, Ecto.Enum, values: [:start, :finish])
    field(:successor_endpoint, Ecto.Enum, values: [:start, :finish])
    timestamps(type: :utc_datetime)
  end
end
