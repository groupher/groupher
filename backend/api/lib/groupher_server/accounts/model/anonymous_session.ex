defmodule GroupherServer.Accounts.Model.AnonymousSession do
  @moduledoc """
  Persisted posting credential for one anonymous author at one installation.

  投稿凭据 -> anonymous_sessions -> 当前安装的匿名 User
  """

  use Ecto.Schema

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Model.CommunityWidget

  @schema_prefix "accounts"
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "anonymous_sessions" do
    belongs_to(:user, User)
    belongs_to(:widget, CommunityWidget)
    field(:partition_key, Ecto.UUID)
    field(:initial_digest, :binary, redact: true)
    field(:refresh_digest, :binary, redact: true)
    field(:generation, :integer, default: 0)
    field(:rotation_id, Ecto.UUID)
    field(:expires_at, :utc_datetime)
    field(:revoked_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end
end
