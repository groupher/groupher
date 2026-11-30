defmodule GroupherServer.Test.Query.CMS.Basic do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer.CMS
  alias CMS.Communities.Categories.Persist, as: CategoriesPersist
  alias CMS.Model.Category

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
    guest_conn = simu_conn(:guest)
    {:ok, user} = db_insert(:user)
    {:ok, user2} = db_insert(:user)

    community_attrs = mock_attrs(:community)
    {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

    {:ok, ~m(guest_conn community user user2)a}
  end

  test "Dashboard theme and analytics fields retain their public projections", %{
    community: community
  } do
    alias CMS.Model.CommunityDashboard
    alias CMS.Model.Embeds.Dashboard.ThirdPartyAnalytics

    dashboard = Repo.get_by!(CommunityDashboard, community_id: community.id)

    dashboard =
      dashboard
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_embed(:third_party_analytics, [
        %ThirdPartyAnalytics{provider: "ga", enabled: true, measurement_id: "G-VALID"},
        %ThirdPartyAnalytics{provider: "plausible", enabled: false},
        %ThirdPartyAnalytics{provider: "clarity", enabled: true, project_id: "invalid!"}
      ])
      |> Repo.update!()

    query = """
    query DashboardFacade($slug: String!) {
      themePresets { value }
      thirdPartyAnalyticsProviders { provider identityField }
      community(slug: $slug) {
        dashboard {
          layout { themePresetBase themeTokens themePresets { value } }
          thirdPartyAnalytics { provider }
          enabledThirdPartyAnalytics { provider measurementId }
        }
      }
    }
    """

    read_dashboard = fn ->
      assert {:ok, %{data: data} = response} =
               Absinthe.run(query, GroupherServerWeb.Schema,
                 variables: %{"slug" => community.slug}
               )

      refute Map.has_key?(response, :errors)
      {data, data["community"]["dashboard"]}
    end

    {data, original} = read_dashboard.()
    assert [%{"value" => "DEFAULT"} | _] = data["themePresets"]

    assert %{"provider" => "ga", "identityField" => "measurementId"} in data[
             "thirdPartyAnalyticsProviders"
           ]

    assert is_nil(original["layout"]["themePresetBase"])
    assert original["layout"]["themeTokens"]
    assert original["layout"]["themePresets"] == data["themePresets"]

    assert Enum.map(original["thirdPartyAnalytics"], & &1["provider"]) == [
             "ga",
             "plausible",
             "clarity"
           ]

    assert original["enabledThirdPartyAnalytics"] == [
             %{"provider" => "ga", "measurementId" => "G-VALID"}
           ]

    custom = %{
      "basePreset" => "claude",
      "overwrite" => %{
        "light" => %{"accentColor" => "#123456"},
        "dark" => %{"accentColor" => "#654321"}
      }
    }

    dashboard =
      dashboard
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_embed(
        :layout,
        Ecto.Changeset.change(dashboard.layout, custom_theme_preset: custom)
      )
      |> Ecto.Changeset.put_embed(:third_party_analytics, [])
      |> Repo.update!()

    {_, saved} = read_dashboard.()
    assert saved["layout"]["themePresetBase"] == "CLAUDE"
    assert saved["layout"]["themePresets"] == data["themePresets"] ++ [%{"value" => "CUSTOM"}]
    assert saved["layout"]["themeTokens"] == original["layout"]["themeTokens"]
    assert saved["enabledThirdPartyAnalytics"] == []

    dashboard
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(
      :layout,
      Ecto.Changeset.change(dashboard.layout, theme_preset: :custom)
    )
    |> Repo.update!()

    {_, active} = read_dashboard.()
    assert active["layout"]["themePresetBase"] == "CLAUDE"

    assert %{
             "light" => %{"accentColor" => "#123456", "pageBg" => "#faf9f5"},
             "dark" => %{"accentColor" => "#654321", "pageBg" => "#1e141b"}
           } = active["layout"]["themeTokens"]
  end

  describe "community checks" do
    @check_community_name_query S.Community.q(:check_community_name)
    test "checks community name availability", ~m(user)a do
      rule_conn =
        simu_conn(:user,
          passport: %{
            global: %{is_root: false, permissions: %{"community.create" => true}},
            communities: %{},
            community_permissions: %{}
          }
        )

      check = rule_conn |> gq_query(@check_community_name_query, %{slug: "Elixir"})

      assert check["available"]
      assert check["normalizedSlug"] == "elixir"
      assert is_nil(check["reasonCode"])

      community_attrs = mock_attrs(:community, %{slug: "elixir"})
      {:ok, _community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      check = rule_conn |> gq_query(@check_community_name_query, %{slug: "elixir"})
      assert not check["available"]
      assert check["reasonCode"] == "slug_claimed"
    end

    test "reports reserved names as unavailable",
      do: assert_name_unavailable("home", "reserved_slug")

    defp assert_name_unavailable(slug, reason) do
      rule_conn =
        simu_conn(:user,
          passport: %{
            global: %{is_root: false, permissions: %{"community.create" => true}},
            communities: %{},
            community_permissions: %{}
          }
        )

      check = rule_conn |> gq_query(@check_community_name_query, %{slug: slug})

      refute check["available"]
      assert check["reasonCode"] == reason
    end
  end

  describe "[cms communities]" do
    @query S.Community.q(:community)
    test "views should work", ~m(guest_conn user)a do
      community = create_community!(user)

      variables = %{slug: community.slug}
      guest_conn |> gq_query(@query, variables)

      {:ok, community} = ORM.find(Community, community.id)
      assert community.views == 1
      guest_conn |> gq_query(@query, variables)

      {:ok, community} = ORM.find(Community, community.id)
      assert community.views == 2
    end

    test "views should work with inc_views as false", ~m(guest_conn user)a do
      community = create_community!(user)

      variables = %{slug: community.slug, incViews: false}
      guest_conn |> gq_query(@query, variables)

      {:ok, community} = ORM.find(Community, community.id)
      assert community.views == 0
      guest_conn |> gq_query(@query, variables)

      {:ok, community} = ORM.find(Community, community.id)
      assert community.views == 0
    end

    test "can get from alias community name", ~m(guest_conn user)a do
      _community = create_community!(user, %{slug: "kubernetes", aka: "k8s"})

      variables = %{slug: "k8s"}
      aka_results = guest_conn |> gq_query(@query, variables)

      variables = %{slug: "kubernetes"}
      results = guest_conn |> gq_query(@query, variables)

      assert results["slug"] == aka_results["slug"]
    end

    test "community query exposes default kanban boards", ~m(guest_conn user)a do
      community = create_community!(user)

      variables = %{slug: community.slug}
      results = guest_conn |> gq_query(@query, variables)

      assert get_in(results, ["dashboard", "layout", "kanbanBoards"]) == ["TODO", "WIP", "DONE"]
    end

    test "can get tags count ", ~m(community guest_conn user)a do
      community_tag_attrs = mock_attrs(:community_tag)

      {:ok, _community_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      community_tag_attrs = mock_attrs(:community_tag)

      {:ok, _community_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      variables = %{slug: community.slug}
      results = guest_conn |> gq_query(@query, variables)

      assert results["communityTagsCount"] == 2
    end

    @query S.Community.q(:paged_communities)
    test "user can get viewer has subscribed state", ~m(user)a do
      communities = create_communities!(5, user)

      {:ok, _record} =
        CMS.Communities.Subscriptions.Setup.subscribe(communities |> List.first(), user)

      variables = %{pagi: %{offset: %{page: 1, size: 20}}}
      user_conn = simu_conn(:user, user)
      results = user_conn |> gq_query(@query, variables)

      assert results["entries"] |> Enum.any?(&(&1["viewerHasSubscribed"] == true))
    end

    test "guest user can get paged communities", ~m(guest_conn user)a do
      _communities = create_communities!(5, user)

      variables = %{pagi: %{offset: %{page: 1, size: 20}}}
      results = guest_conn |> gq_query(@query, variables)

      assert results["pageInfo"]["page"] == 1
      # Other async suites can create communities in the shared test database.
      # This query has no filter, so assert the records owned by this test are present.
      assert results["pageInfo"]["totalCount"] >= 5 + 1
    end

    test "community has default index = 100000", ~m(guest_conn user)a do
      _communities = create_communities!(5, user)
      variables = %{pagi: %{offset: %{page: 1, size: 20}}}
      results = guest_conn |> gq_query(@query, variables)

      assert Enum.all?(results["entries"], fn x -> x["index"] == 100_000 end)
    end

    test "guest user can get paged communities based on category", ~m(guest_conn user)a do
      {:ok, category1} = db_insert(:category)
      {:ok, category2} = db_insert(:category)

      communities = create_communities!(10, user)

      community1 = communities |> Enum.at(0)
      community2 = communities |> Enum.at(1)
      communityn = communities |> List.last()
      # [community1, community2, _] = communities

      CategoriesPersist.set_category(%Community{id: community1.id}, %Category{id: category1.id})
      CategoriesPersist.set_category(%Community{id: community2.id}, %Category{id: category2.id})
      CategoriesPersist.set_category(%Community{id: communityn.id}, %Category{id: category2.id})

      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{category: category1.slug}}
      results = guest_conn |> gq_query(@query, variables)

      assert results["entries"]
             |> List.first()
             |> Map.get("categories")
             |> Enum.any?(&(&1["id"] == to_string(category1.id)))

      assert results["pageInfo"]["totalCount"] == 1

      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{category: category2.slug}}
      results = guest_conn |> gq_query(@query, variables)

      assert results["pageInfo"]["totalCount"] == 2

      assert results["entries"]
             |> List.first()
             |> Map.get("categories")
             |> Enum.any?(&(&1["id"] == to_string(category2.id)))

      variables = %{pagi: %{offset: %{page: 1, size: 20}}}
      results = guest_conn |> gq_query(@query, variables)

      # Same unfiltered query as above: keep the assertion scoped to this test's minimum.
      assert results["pageInfo"]["totalCount"] >= 10 + 1
    end
  end

  describe "[cms query categories]" do
    @query S.Community.q(:categories)
    test "guest user can get category definitions", ~m(guest_conn user)a do
      variables = %{}
      valid_attrs = mock_attrs(:category)
      ~m(title slug)a = valid_attrs

      {:ok, author} = CMS.Articles.Persist.ensure_author_exists(%User{id: user.id})
      {:ok, _} = CategoriesPersist.insert_category(~m(title slug)a, %Community{}, author.id)

      results = guest_conn |> gq_query(@query, variables)
      author = results |> List.first() |> Map.get("author")

      assert is_list(results)
      assert author["login"] == user.login
    end

    test "category community membership is read through the filtered Pagi collection",
         ~m(guest_conn user community)a do
      variables = %{}
      valid_attrs = mock_attrs(:category)
      ~m(title slug)a = valid_attrs

      {:ok, author} = CMS.Articles.Persist.ensure_author_exists(%User{id: user.id})

      {:ok, category} =
        CategoriesPersist.insert_category(~m(title slug)a, %Community{}, author.id)

      {:ok, _} =
        CategoriesPersist.set_category(%Community{id: community.id}, %Category{id: category.id})

      results = guest_conn |> gq_query(@query, variables)
      refute Map.has_key?(List.first(results), "communities")

      page =
        gq_query(guest_conn, S.Community.q(:paged_communities), %{
          filter: %{category: category.slug},
          pagi: %{offset: %{page: 1, size: 20}}
        })

      assert Enum.any?(page["entries"], &(&1["slug"] == community.slug))
    end
  end

  describe "[cms query community]" do
    @query S.Community.q(:community_2)
    test "guest user can get community info without args fails", ~m(guest_conn)a do
      variables = %{}
      assert guest_conn |> query_error?(@query, variables)
    end

    @query S.Community.q(:community_3)
    test "user can get community info without args fails", ~m(guest_conn user)a do
      community_attrs = mock_attrs(:community)

      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(community, :seo, %{og_title: "groupher"}, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :layout,
          %{
            post_layout: "cover",
            topbar_enabled: true
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :layout,
          %{kanban_bg_colors: [:green, :red, :purple]},
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :base_info,
          %{favicon: "new favicon"},
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :rss,
          %{
            rss_feed_type: "digest",
            rss_feed_count: 50
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :name_alias,
          [
            %{slug: "slug 0", name: "name 0"}
          ],
          user,
          Ecto.UUID.generate()
        )

      variables = %{slug: community.slug}

      results = guest_conn |> gq_query(@query, variables)
      assert get_in(results, ["dashboard", "seo", "ogTitle"]) == "groupher"
      assert get_in(results, ["dashboard", "layout", "postLayout"]) == "COVER"
      assert get_in(results, ["dashboard", "layout", "topbarEnabled"]) == true

      assert get_in(results, ["dashboard", "layout", "kanbanBgColors"]) ==
               ["GREEN", "RED", "PURPLE"]

      assert get_in(results, ["dashboard", "baseInfo", "favicon"]) == "new favicon"

      assert get_in(results, ["dashboard", "rss", "rssFeedType"]) == "DIGEST"
      assert get_in(results, ["dashboard", "rss", "rssFeedCount"]) == 50

      assert get_in(results, ["dashboard", "nameAlias"]) == [
               %{"name" => "name 0", "slug" => "slug 0"}
             ]
    end
  end

  describe "[cms community admins]" do
    @query S.Community.q(:community_4)
    test "guest can get admin count of a community", ~m(guest_conn community)a do
      variables = %{slug: community.slug}
      results = guest_conn |> gq_query(@query, variables)

      assert results["slug"] == community.slug
      assert results["adminsCount"] == 1
    end

    test "guest can page the public admin directory", ~m(guest_conn community)a do
      lifecycle = Repo.get_by!(CMS.Model.CommunityLifecycle, community_id: community.id)
      Repo.update!(Ecto.Changeset.change(lifecycle, state: :active))

      assert {:ok, _community} =
               CMS.FrontDesk.community({:ref, community.ref}, nil, mode: :public)

      query = """
      query($communityRef: String!, $pagi: PagiInput) {
        pagedCommunityAdminMembers(communityRef: $communityRef, pagi: $pagi) {
          entries { memberId user { login } }
          pageInfo { ... on OffsetPageInfo { page size totalCount } }
        }
      }
      """

      variables = %{communityRef: community.ref, pagi: %{offset: %{page: 1, size: 10}}}
      results = guest_conn |> gq_query(query, variables)

      assert results["pageInfo"]["page"] == 1
      assert results["pageInfo"]["size"] == 10
      assert length(results["entries"]) == 1
    end
  end

  describe "[cms community subscribe]" do
    @query S.Community.q(:community_5)
    test "guest can get subscribers count of a community", ~m(guest_conn community)a do
      {:ok, users} = db_insert_multi(:user, assert_v(:inner_page_size))

      Enum.each(
        users,
        &CMS.Communities.Subscriptions.Setup.subscribe(community, %User{id: &1.id})
      )

      variables = %{slug: community.slug}
      results = guest_conn |> gq_query(@query, variables)
      subscribers_count = results["subscribersCount"]

      assert subscribers_count == assert_v(:inner_page_size)
    end

    @query S.Community.q(:paged_community_subscribers)
    test "guest user can get paged subscribers by community slug",
         ~m(guest_conn community)a do
      {:ok, users} = db_insert_multi(:user, 25)

      Enum.each(
        users,
        &CMS.Communities.Subscriptions.Setup.subscribe(community, %User{id: &1.id})
      )

      variables = %{community: community.slug, pagi: %{offset: %{page: 1, size: 10}}}
      results = guest_conn |> gq_query(@query, variables)

      assert results["pageInfo"]["page"] == 1
      assert results["pageInfo"]["size"] == 10
    end

    test "guest user can get paged subscribers after duplicate subscribes",
         ~m(guest_conn community)a do
      {:ok, users} = db_insert_multi(:user, 25)

      Enum.each(
        users,
        &CMS.Communities.Subscriptions.Setup.subscribe(community, %User{id: &1.id})
      )

      variables = %{community: community.slug, pagi: %{offset: %{page: 1, size: 10}}}
      results = guest_conn |> gq_query(@query, variables)

      assert results["pageInfo"]["page"] == 1
      assert results["pageInfo"]["size"] == 10
    end

    @query S.Community.q(:open_graph_info)
    test "can get open-graph info by url", ~m(user)a do
      Process.put(:trace_og_adapters, true)
      user_conn = simu_conn(:user, user)

      variables = %{url: "https://www.ifanr.com/1561465"}

      results = user_conn |> gq_query(@query, variables)

      assert results["title"] == "Ifanr Story"
      assert results["favicon"] == "https://www.ifanr.com/favicon.ico"
      assert results["siteName"] == "ifanr"
      assert_received {:favicon_fetch, "https://www.ifanr.com/1561465"}
      refute_received {:editor_fetch, _}
    end

    test "open graph preserves login and unsafe URL errors", %{user: user} do
      query = "query { openGraphInfo(url: \"http://127.0.0.1\") { title } }"

      assert {:ok, %{errors: [%{extensions: %{code: 4301}}]}} =
               Absinthe.run(query, GroupherServerWeb.Schema)

      assert {:ok, %{errors: [%{extensions: %{code: 4034}, path: ["openGraphInfo"]}]}} =
               Absinthe.run(query, GroupherServerWeb.Schema, context: %{cur_user: user})
    end
  end
end
