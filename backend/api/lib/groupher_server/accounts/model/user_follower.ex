defmodule GroupherServer.Accounts.Model.UserFollower do
  @moduledoc """
  Ecto schema for reverse follow relationships.

  A row means `follower_id` follows `user_id`. It is maintained together with
  `UserFollowing` so reads can be efficient in both directions.

  Business position:

      Accounts context
        -> UserFollower schema/changeset
        -> GroupherServer.Repo
        -> PostgreSQL
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias __MODULE__
  alias GroupherServer.Accounts
  alias Accounts.Model.User
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.accounts()
  @required_fields ~w(user_id follower_id)a

  @type t :: %UserFollower{}
  schema "followers" do
    belongs_to(:user, User, foreign_key: :user_id)
    belongs_to(:follower, User, foreign_key: :follower_id)

    timestamps(type: :utc_datetime)
  end

  @doc """
  Builds the reverse follow row: `follower_id` follows `user_id`. Both IDs are required;
  missing users and duplicate pairs are reported as constraint errors on write.
  """
  def changeset(%UserFollower{} = user_follower, attrs) do
    user_follower
    |> cast(attrs, @required_fields)
    |> validate_required(@required_fields)
    |> foreign_key_constraint(:user_id)
    |> foreign_key_constraint(:follower_id)
    |> unique_constraint(:user_id, name: :users_followers_user_id_follower_id_index)
  end
end
