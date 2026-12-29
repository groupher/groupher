defmodule GroupherServer.Accounts.Model.User do
  @moduledoc """
  Ecto schema for Groupher accounts.

  The user row owns identity/profile basics and embeds denormalized account state
  such as mailbox, meta, achievements, and contribution summaries. Domain
  modules should update those derived embeds through account helpers.

  Business position:

      Accounts context
        -> User schema/changeset
        -> GroupherServer.Repo
        -> PostgreSQL
  """

  use Ecto.Schema
  use Flop.Schema

  @flop_options [
    filterable: [],
    sortable: [:id, :inserted_at],
    pagination_types: [:page, :first]
  ]
  use Accessible

  import Ecto.Changeset

  alias __MODULE__
  alias GroupherServer.{Accounts, CMS}

  alias Accounts.Model.{
    Achievement,
    CollectFolder,
    Embeds,
    OauthProvider,
    Social,
    UserFollower,
    UserFollowing
  }

  alias CMS.Model.{CommunitySubscriber, Passport}
  alias Helper.Constant.DBPrefix

  # import GroupherServerWeb.Schema.Helper.Fields

  @schema_prefix DBPrefix.accounts()

  @required_fields ~w(login avatar)a
  @optional_fields ~w(nickname bio shortbio sex location email subscribed_communities_count followers_count followings_count)a

  @type t :: %User{}
  schema "users" do
    field(:type, Ecto.Enum, values: [:registered, :anonymous], default: :registered)
    field(:login, :string)
    field(:nickname, :string)
    field(:avatar, :string)
    field(:sex, :string)
    field(:bio, :string)
    field(:shortbio, :string)
    field(:email, :string)
    field(:location, :string)
    field(:geo_city, :string)
    field(:interaction_detached_at, :utc_datetime)

    field(:views, :integer, default: 0)

    # A user owns one social profile record. The record stores multiple platform
    # links as fields, e.g. github/twitter/blog, so this is not one row per link.
    has_one(:social, Social)

    has_one(:achievement, Achievement)
    has_one(:cms_passport, Passport)

    has_many(:oauth_providers, OauthProvider)
    has_many(:followers, UserFollower)
    has_many(:followings, UserFollowing)

    has_many(:subscribed_communities, CommunitySubscriber)
    field(:subscribed_communities_count, :integer, default: 0)

    has_many(:collect_folder, CollectFolder)

    # 已关注
    field(:viewer_has_followed, :boolean, default: false, virtual: true)
    # Ta 关注了你
    field(:viewer_been_followed, :boolean, default: false, virtual: true)

    field(:followings_count, :integer, default: 0)
    field(:followers_count, :integer, default: 0)

    embeds_one(:meta, Embeds.UserMeta, on_replace: :update)
    embeds_one(:contributes, Embeds.UserContribute, on_replace: :update)
    embeds_one(:mailbox, Embeds.UserMailbox, on_replace: :update)

    timestamps(type: :utc_datetime)
  end

  @doc """
  Builds on the profile update changeset, casts the login, and requires both login and avatar.
  A duplicate login is reported as a changeset error on write.
  """
  def changeset(%User{} = user, attrs) do
    user
    |> update_changeset(attrs)
    |> cast(attrs, [:login])
    |> cast_embed(:meta, required: false, with: &Embeds.UserMeta.changeset/2)
    |> validate_required(@required_fields)
    |> unique_constraint(:login)
  end

  @doc """
  Casts editable profile fields, follow and subscription counts, and optional meta and mailbox embeds.
  This changeset does not accept login changes.
  """
  def update_changeset(user, attrs) do
    user
    |> cast(attrs, @optional_fields ++ [:avatar])
    |> cast_embed(:meta, required: false, with: &Embeds.UserMeta.changeset/2)
    |> cast_embed(:mailbox, required: false, with: &Embeds.UserMailbox.changeset/2)

    # |> validate_length(:nickname, min: 3, max: 30)
    # |> validate_length(:bio, min: 3, max: 100)
    # |> validate_inclusion(:sex, ["dude", "girl"])
    # |> validate_format(:email, ~r/@/)
    # |> validate_length(:location, min: 2, max: 30)
  end
end
