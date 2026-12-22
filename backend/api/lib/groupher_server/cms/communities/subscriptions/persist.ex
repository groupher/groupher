defmodule GroupherServer.CMS.Communities.Subscriptions.Persist do
  @moduledoc """
  Caller-owned persistence primitives for Community subscriptions.

  These functions only write the membership row.  The Command or Setup owner
  supplies the transaction, Gate admission, denormalized counters and profile
  projection updates.

      Command/Setup owner -> Persist row primitive -> caller-owned projections
  """

  import Ecto.Query
  import ShortMaps

  alias GroupherServer.{Accounts, CMS, Repo}

  alias CMS.Model.{Community, CommunitySubscriber}
  alias Helper.{ORM, T}
  alias Accounts.Model.User

  @doc "Creates a subscription if it does not already exist."
  @spec subscribe(Community.t(), User.t()) :: T.domain_res(CommunitySubscriber.t())
  def subscribe(%Community{id: community_id}, %User{id: user_id}) do
    CommunitySubscriber
    |> ORM.insert_or_ignore(~m(community_id user_id)a,
      conflict_target: [:user_id, :community_id]
    )
  end

  @doc "Deletes a subscription if it exists."
  @spec unsubscribe(Community.t(), User.t()) :: T.domain_res(CommunitySubscriber.t() | atom())
  def unsubscribe(%Community{id: community_id}, %User{id: user_id}) do
    CommunitySubscriber |> ORM.findby_delete(~m(community_id user_id)a)
  end

  @doc "按准确的社区、用户组合批量读取已经存在的订阅关系。"
  def subscribed_pairs([]), do: {:ok, MapSet.new()}

  def subscribed_pairs(pairs) do
    rows =
      Enum.map(pairs, fn {community_id, user_id} ->
        %{community_id: community_id, user_id: user_id}
      end)

    existing =
      Repo.all(
        from(s in CommunitySubscriber,
          join: v in values(rows, %{community_id: :integer, user_id: :integer}),
          on: s.community_id == v.community_id and s.user_id == v.user_id,
          select: {s.community_id, s.user_id}
        )
      )

    {:ok, MapSet.new(existing)}
  end

  @doc "Checks membership without mutating state."
  @spec subscribed?(Community.t(), User.t()) :: boolean()
  def subscribed?(%Community{id: community_id}, %User{id: user_id}) do
    match?({:ok, _}, ORM.find_by(CommunitySubscriber, ~m(community_id user_id)a))
  end
end
