defmodule GroupherServer.CMS.Model.CommunityWidgetEvent do
  @moduledoc """
  Records the actor and committed changes for a Widget installation.

      Installation mutation -> CommunityWidgetEvent -> actor and changed fields
  """
  use Ecto.Schema

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Model.CommunityWidget

  @schema_prefix "cms"
  schema "community_widget_events" do
    belongs_to(:widget, CommunityWidget)
    belongs_to(:actor, User)
    field(:changes, :map)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
