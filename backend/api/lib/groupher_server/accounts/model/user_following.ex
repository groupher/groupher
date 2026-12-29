defmodule GroupherServer.Accounts.Model.UserFollowing do
  @moduledoc """
  Ecto schema for forward follow relationships.

  A row means `user_id` follows `following_id`. Follow actions update this table,
  the reverse follower table, and user meta counters in one transaction.

  Business position:

      Accounts context
        -> UserFollowing schema/changeset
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
  @required_fields ~w(user_id following_id)a

  @type t :: %UserFollowing{}
  schema "followings" do
    belongs_to(:user, User, foreign_key: :user_id)
    belongs_to(:following, User, foreign_key: :following_id)

    timestamps(type: :utc_datetime)
  end

  @doc """
  Builds the forward follow row: `user_id` follows `following_id`. Both IDs are required;
  missing users and duplicate pairs are reported as constraint errors on write.
  """
  def changeset(%UserFollowing{} = user_following, attrs) do
    user_following
    |> cast(attrs, @required_fields)
    |> validate_required(@required_fields)
    |> foreign_key_constraint(:user_id)
    |> foreign_key_constraint(:following_id)
    |> unique_constraint(:user_id, name: :users_followers_user_id_following_id_index)
  end
end
