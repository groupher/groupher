defmodule GroupherServer.TestWeb.Query.CMS.ReviewBotConfig do
  @moduledoc "Verifies the community ReviewBot policy through the GraphQL read entry."

  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Repo, ReviewBot}
  alias CMS.Model.CommunityAdmin
  alias ReviewBot.Model.ReviewBotConfig
  alias GroupherServerWeb.Schema

  @query """
  query ReviewBotConfig($scope: ReviewBotScopeInput!, $subjectType: ReviewBotSubjectType!) {
    reviewBotConfig(scope: $scope, subjectType: $subjectType) {
      id
      communityId
      subjectType
      reviewMode
      reviewBanWords
      reviewPrompt
      version
    }
  }
  """

  test "reads the community policy through GraphQL" do
    {community, _post, _attrs, reviewer} = mock_article(:post)
    reviewer = put_community_permission(reviewer, community.slug, "review.read")

    assert {:ok, %{data: %{"reviewBotConfig" => config}}} =
             Absinthe.run(@query, Schema,
               variables: variables(community, "ARTICLE"),
               context: %{cur_user: reviewer}
             )

    assert config["communityId"] == to_string(community.id)
    assert config["subjectType"] == "ARTICLE"
    assert config["reviewMode"] == "IMMEDIATE"
    assert config["reviewBanWords"] == []
    assert config["reviewPrompt"] == ""
    assert config["version"] == 1
  end

  test "reports a missing community policy through GraphQL" do
    {community, _post, _attrs, reviewer} = mock_article(:post)
    reviewer = put_community_permission(reviewer, community.slug, "review.read")

    Repo.delete_all(
      from(config in ReviewBotConfig,
        where: config.community_id == ^community.id and config.subject_type == :article
      )
    )

    assert {:ok, %{errors: [error | _]}} =
             Absinthe.run(@query, Schema,
               variables: variables(community, "ARTICLE"),
               context: %{cur_user: reviewer}
             )

    assert error.message =~ "config_not_found"
    assert error.extensions.code == 7401
  end

  defp variables(community, subject_type) do
    %{
      "scope" => %{"type" => "COMMUNITY", "community" => community.slug},
      "subjectType" => subject_type
    }
  end

  defp put_community_permission(user, slug, permission) do
    community = Repo.get_by!(CMS.Model.Community, slug: slug)

    member =
      Repo.get_by(CommunityAdmin, user_id: user.id, community_id: community.id) ||
        %CommunityAdmin{}

    member
    |> CommunityAdmin.changeset(%{
      user_id: user.id,
      community_id: community.id,
      permissions: Map.put(member.permissions || %{}, permission, true)
    })
    |> Repo.insert_or_update!()

    user
  end
end
