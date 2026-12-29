defmodule GroupherServer.Test.Query.Account.Achievement do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Model.CommunityAdmin

  @follow_weight Accounts.Config.achieve_follow_weight()
  @collect_weight Accounts.Config.achieve_collect_weight()
  # @upvote_weight GroupherServer.Accounts.Config.achieve_upvote_weight()

  setup do
    {:ok, user} = db_insert(:user)
    {:ok, user2} = db_insert(:user)
    {:ok, user3} = db_insert(:user)
    guest_conn = simu_conn(:guest)
    user_conn = simu_conn(:user, user)

    {:ok, ~m(user_conn guest_conn user user2 user3)a}
  end

  describe "[account get achievements]" do
    @query S.Account.q(:user_2)
    test "empty user should get empty achievement", ~m(guest_conn user)a do
      variables = %{login: user.login}

      results = guest_conn |> gq_query(@query, variables)
      assert results["achievement"] !== nil
    end
  end

  describe "[account editable-communities]" do
    @query S.Account.q(:administered_communities)
    test "can get user's empty editable communities list", ~m(guest_conn user)a do
      variables = %{login: user.login, pagi: %{offset: %{page: 1, size: 20}}}
      results = guest_conn |> gq_query(@query, variables)

      assert results["entries"] == []
      assert results["pageInfo"]["totalCount"] == 0
    end

    test "can get user's  communities list when user is editor",
         ~m(guest_conn user user2 user3)a do
      community_attrs = mock_attrs(:community)
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      community_attrs2 = mock_attrs(:community)
      {:ok, community2} = CMS.Communities.create(community_attrs2, user2, Ecto.UUID.generate())

      Repo.insert!(%CommunityAdmin{community_id: community.id, user_id: user3.id})
      Repo.insert!(%CommunityAdmin{community_id: community2.id, user_id: user3.id})

      variables = %{login: user3.login, pagi: %{offset: %{page: 1, size: 20}}}
      results = guest_conn |> gq_query(@query, variables)

      assert results["pageInfo"]["totalCount"] == 2
      assert results["entries"] |> Enum.any?(&(&1["slug"] == community.slug))
      assert results["entries"] |> Enum.any?(&(&1["slug"] == community2.slug))
    end
  end

  describe "[account follow achieveMent]" do
    @query S.Account.q(:user_3)
    test "inc user's achievement after user got followed", ~m(guest_conn user)a do
      {:ok, user2} = db_insert(:user)
      {:ok, user3} = db_insert(:user)
      {:ok, user4} = db_insert(:user)

      user2 |> Accounts.Fans.follow(user)
      user |> Accounts.Fans.follow(user2)
      user3 |> Accounts.Fans.follow(user2)
      user3 |> Accounts.Fans.follow(user4)

      variables = %{login: user2.login}
      results = guest_conn |> gq_query(@query, variables)

      assert results |> Map.get("followersCount") == 2
      assert results["achievement"] |> Map.get("reputation") == 2 * @follow_weight
    end

    test "minus user's achievement after user get undo followed", ~m(guest_conn user)a do
      total_count = 10
      {:ok, users} = db_insert_multi(:user, total_count)

      Enum.each(users, fn fan ->
        {:ok, _} = fan |> Accounts.Fans.follow(user)
      end)

      random_fan = users |> Enum.shuffle() |> List.first()
      random_fan |> Accounts.Fans.undo_follow(user)

      variables = %{login: user.login}
      results = guest_conn |> gq_query(@query, variables)

      assert results |> Map.get("followersCount") == total_count - 1

      assert results["achievement"] |> Map.get("reputation") == @follow_weight * (total_count - 1)
    end
  end

  describe "[account collect achieveMent]" do
    alias GroupherServer.CMS

    @query S.Account.q(:user_4)
    test "inc user's achievement after user's post got collected", ~m(guest_conn user)a do
      {:ok, post} = db_insert(:post)
      {:ok, _article_collect} = CMS.Interactions.collect(post, user, Ecto.UUID.generate())
      GroupherServer.Test.PostUpvoteFixture.project!(post)

      stable_post = CMS.Model.Article |> Repo.get!(post.id) |> Repo.preload(author: :user)
      author_user_login = stable_post.author.user.login

      variables = %{login: author_user_login}
      results = guest_conn |> gq_query(@query, variables)

      assert results["achievement"] |> Map.get("articlesCollectsCount") == 1
      assert results["achievement"] |> Map.get("reputation") == @collect_weight
    end

    test "minus user's achievements after user's post's collect canaled", ~m(guest_conn)a do
      total_count = 10
      {:ok, post} = db_insert(:post)
      {:ok, users} = db_insert_multi(:user, total_count)

      Enum.each(users, fn user ->
        {:ok, _article_collect} = CMS.Interactions.collect(post, user, Ecto.UUID.generate())
      end)

      stable_post = CMS.Model.Article |> Repo.get!(post.id) |> Repo.preload(author: :user)
      author_user_login = stable_post.author.user.login

      GroupherServer.Test.PostUpvoteFixture.project!(post)
      user = users |> Enum.shuffle() |> List.first()
      {:ok, _article_collect} = CMS.Interactions.undo_collect(post, user, Ecto.UUID.generate())
      GroupherServer.Test.PostUpvoteFixture.project!(post)

      variables = %{login: author_user_login}
      results = guest_conn |> gq_query(@query, variables)

      assert results["achievement"] |> Map.get("articlesCollectsCount") == total_count - 1

      assert results["achievement"] |> Map.get("reputation") ==
               @collect_weight * total_count - @collect_weight
    end
  end
end
