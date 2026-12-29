defmodule GroupherServer.CMS.Model.CommunityWidget do
  @moduledoc """
  The single public Widget installation owned by a community.

      Community Lord -> CommunityWidget -> Widget admission
  """
  use Ecto.Schema

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Model.Community

  @schema_prefix "cms"
  schema "community_widgets" do
    belongs_to(:community, Community)
    belongs_to(:created_by, User)
    belongs_to(:updated_by, User)
    field(:public_id, :string)
    field(:capture_environment, :boolean, default: false)
    field(:url_query_allowlist, {:array, :string}, default: [])
    field(:site_name, :string)
    field(:enabled, :boolean, default: true)
    field(:allowed_origins, {:array, :string}, default: [])
    field(:theme, :string, default: "system")
    field(:wallpaper, :string, default: "amber-mauve")
    timestamps(type: :utc_datetime)
  end
end
