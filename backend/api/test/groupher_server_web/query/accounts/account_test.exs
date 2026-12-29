defmodule GroupherServer.Test.Query.Account.Basic do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer.{Accounts, CMS}
  alias GroupherServerWeb.Schema
  alias CMS.Model.CommunitySubscriber
  alias Accounts.Profiles.BrowserSessions

  @default_subscribed_communities GroupherServer.Accounts.Config.default_subscribed_communities()

  defp create_community!(user, attrs \\ %{}) do
    community_attrs = mock_attrs(:community, attrs)
    {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())
    community
  end

  defp create_communities!(count, user) do
    Enum.map(1..count, fn _ ->
      create_community!(user)
    end)
  end

  setup do
    {:ok, user} = db_insert(:user)
    guest_conn = simu_conn(:guest)
    user_conn = simu_conn(:user, user)
    {:ok, ~m(guest_conn user_conn user)a}
  end

  describe "[account basic]" do
    @query S.Account.q(:me)
    test "login user can get own profile", ~m(user_conn user)a do
      results = user_conn |> gq_query(@query, %{})
      assert results["login"] == user.login

      assert results["nickname"] == user.nickname
      assert results["bio"] == user.bio
      assert results["avatar"] == user.avatar
    end

    test "browser access cookie resolves the current user", ~m(user)a do
      {:ok, session} = BrowserSessions.create(user)

      results =
        simu_conn(:guest)
        |> Plug.Test.put_req_cookie("groupher-auth.token", session.access_token)
        |> gq_query(@query, %{})

      assert results["login"] == user.login
    end

    test "guest user gets null current profile", ~m(guest_conn)a do
      assert guest_conn |> gq_query(@query, %{}) == nil
    end

    @query S.Account.q(:user)
    test "guest user can get specific user's info by user's login", ~m(guest_conn user)a do
      variables = %{login: user.login}
      results = guest_conn |> gq_query(@query, variables)

      assert not is_nil(results["meta"])

      assert results["login"] == user.login
      assert results["nickname"] == user.nickname
      assert results["social"]["github"] == nil
      assert results["social"]["douban"] == nil

      assert results["subscribedCommunitiesCount"] == 0
      assert results["followersCount"] == 0
      assert results["followingsCount"] == 0
    end

    test "user should have default contributes", ~m(guest_conn user_conn user)a do
      variables = %{login: user.login}
      results = guest_conn |> gq_query(@query, variables)

      contributes = results["contributes"]

      assert contributes["records"] == []
      assert contributes["totalCount"] == 0

      results = user_conn |> gq_query(@query, variables)

      contributes = results["contributes"]

      assert contributes["records"] == []
      assert contributes["totalCount"] == 0
    end

    test "login user can get it's own profile", ~m(user_conn user)a do
      results = user_conn |> gq_query(@query, %{login: user.login})
      assert results["login"] == user.login
    end

    test "profile read stays pure while visit delivery is asynchronous", ~m(guest_conn user)a do
      {:ok, target_user} = ORM.find(User, user.id)
      assert target_user.views == 0

      variables = %{login: user.login}
      results = guest_conn |> gq_query(@query, variables)
      assert results["views"] == 0

      {:ok, target_user} = ORM.find(User, user.id)
      assert target_user.views == 0
    end

    test "User GraphQL type no longer exposes embedded Passport projections" do
      assert {:ok, %{data: %{"__type" => user_type}}} =
               Absinthe.run(
                 """
                 {
                   __type(name: "User") {
                     fields { name }
                   }
                 }
                 """,
                 Schema
               )

      field_names = Enum.map(user_type["fields"], & &1["name"])
      refute "passport" in field_names
      refute "passportString" in field_names
    end

    @query S.Account.q(:paged_users)
    test "guest user can get paged users", ~m(guest_conn)a do
      variables = %{pagi: %{offset: %{page: 1, size: 10}}}

      results = guest_conn |> gq_query(@query, variables)
      assert results["pageInfo"]["page"] == 1
      assert results["pageInfo"]["size"] == 10
    end

    test "login user can get paged users with follow state info", ~m(user_conn user)a do
      variables = %{pagi: %{offset: %{page: 1, size: 10}}}

      {:ok, user2} = db_insert(:user)
      {:ok, user3} = db_insert(:user)

      {:ok, _} = Accounts.Fans.follow(user, user2)
      {:ok, _} = Accounts.Fans.follow(user3, user)

      results = user_conn |> gq_query(@query, variables)
      assert results["pageInfo"]["page"] == 1
      assert results["pageInfo"]["size"] == 10

      entries = results["entries"]

      user3 = Enum.find(entries, &(&1["login"] == user3.login))
      assert user3["viewerBeenFollowed"]

      user2 = Enum.find(entries, &(&1["login"] == user2.login))
      assert user2["viewerHasFollowed"]
    end
  end

  describe "[account subscrube]" do
    @query S.Account.q(:subscribed_communities)
    test "guest user can get bounded default community suggestions", ~m(guest_conn)a do
      {:ok, user} = db_insert(:user)
      _ = create_communities!(25, user)
      _community = create_community!(user, %{slug: "home"})

      variables = %{}
      results = guest_conn |> gq_query(@query, variables)

      assert is_list(results)
      assert length(results) <= @default_subscribed_communities + 1
    end

    test "guest user can get bounded default community suggestions with home included",
         ~m(guest_conn)a do
      {:ok, user} = db_insert(:user)
      _ = create_communities!(25, user)
      _community = create_community!(user, %{slug: "home"})

      variables = %{}
      results = guest_conn |> gq_query(@query, variables)

      assert results |> Enum.any?(&(&1["slug"] == "home"))
    end

    @query S.Account.q(:subscribed_communities_2)
    test "guest user can get bounded default community suggestions with empty args",
         ~m(guest_conn)a do
      {:ok, user} = db_insert(:user)
      _ = create_communities!(25, user)

      variables = %{}
      results = guest_conn |> gq_query(@query, variables)

      assert is_list(results)
      assert length(results) <= @default_subscribed_communities + 1
    end
  end

  describe "[account session state]" do
    @query S.Account.q(:session_state)
    test "guest user should get false sessionState", ~m(guest_conn)a do
      results = guest_conn |> gq_query(@query)
      assert results["isValid"] == false
      assert results["user"] == nil
    end

    test "login user should get true sessionState", ~m(user)a do
      user_conn = simu_conn(:user, user)
      results = user_conn |> gq_query(@query)

      assert results["isValid"] == true
      assert results["user"] |> Map.get("login") == user.login
      assert results["delegationSubject"] |> String.starts_with?("user:")
    end

    test "user with invalid token gets a machine-readable auth failure" do
      user_conn =
        Plug.Test.put_req_cookie(simu_conn(:guest), "groupher-auth.token", "invalid_token")

      response =
        user_conn
        |> post("/graphql", query: @query, variables: %{})
        |> json_response(200)

      assert get_in(response, ["errors", Access.at(0), "extensions", "code"]) ==
               "TOKEN_INVALID"
    end

    test "Home session preserves explicit choices across login and withdrawal", ~m(user)a do
      {:ok, owner} = db_insert(:user)
      home = create_community!(owner, %{slug: "home"})
      conn = simu_conn(:user, user)

      for _ <- 1..2 do
        assert %{"isValid" => true} = gq_query(conn, @query)
        refute Repo.get_by(CommunitySubscriber, community_id: home.id, user_id: user.id)
        assert Repo.get!(CMS.Model.Community, home.id).subscribers_count == 0
        assert Repo.get!(Accounts.Model.User, user.id).subscribed_communities_count == 0
      end

      assert {:ok, _} = CMS.Communities.subscribe(home, user, Ecto.UUID.generate())
      record = Repo.get_by!(CommunitySubscriber, community_id: home.id, user_id: user.id)
      assert %{"isValid" => true} = gq_query(conn, @query)
      assert Repo.get!(CommunitySubscriber, record.id) == record
      assert Repo.get!(CMS.Model.Community, home.id).subscribers_count == 1

      assert {:ok, _} = CMS.Communities.unsubscribe(home, user, Ecto.UUID.generate())
      assert %{"isValid" => true} = gq_query(conn, @query)
      refute Repo.get_by(CommunitySubscriber, community_id: home.id, user_id: user.id)
      assert Repo.get!(CMS.Model.Community, home.id).subscribers_count == 0
      assert Repo.get!(Accounts.Model.User, user.id).subscribed_communities_count == 0
    end
  end
end
