defmodule GroupherServer.Accounts.Model.Social do
  @moduledoc """
  Ecto schema for optional profile social links.

  Social links are separate from the core user row so profile edits can update
  external handles without bloating authentication/account identity fields.

  Business position:

      Accounts context
        -> Social schema/changeset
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

  @required_fields ~w(user_id)a
  @optional_fields ~w(github twitter blog company zhihu dribble huaban douban pinterest)a

  @type t :: %Social{}

  # This table is modeled as one social profile per user. Each platform is a
  # nullable column instead of a separate row; see the unique user_id index.
  schema "socials" do
    belongs_to(:user, User)

    field(:github, :string)
    field(:twitter, :string)
    field(:blog, :string)
    field(:company, :string)
    field(:zhihu, :string)
    field(:dribble, :string)
    field(:huaban, :string)
    field(:douban, :string)

    field(:pinterest, :string)
    # timestamps(type: :utc_datetime)
  end

  @doc """
  Casts social profile fields and requires an owner. The owner must exist and can have only one social profile.
  """
  def changeset(%Social{} = social, attrs) do
    social
    |> cast(attrs, @optional_fields ++ @required_fields)
    |> validate_required(@required_fields)
    |> foreign_key_constraint(:user_id)
    |> unique_constraint(:user, name: :user_socials_user_id_index)
  end

  @doc """
  Casts partial social profile changes, including an optional owner change subject to the same foreign key and uniqueness constraints.
  """
  def update_changeset(%Social{} = social, attrs) do
    social
    |> cast(attrs, @optional_fields ++ @required_fields)
    |> foreign_key_constraint(:user_id)
    |> unique_constraint(:user, name: :user_socials_user_id_index)
  end
end
