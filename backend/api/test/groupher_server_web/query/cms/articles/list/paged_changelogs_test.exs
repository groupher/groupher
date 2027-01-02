defmodule GroupherServer.Test.Query.PagedArticles.PagedChangelogs do
  @moduledoc false

  use GroupherServer.TestMate

  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.Model.ArticleStats

  @page_size Helper.ORM.Pagi.Config.default().default_size

  @today_count 3
  @last_week_count 1
  @last_month_count 1
  @last_year_count 1

  @total_count @today_count + @last_week_count + @last_month_count + @last_year_count

  setup context do
    if context[:no_articles] do
      {:ok, guest_conn: simu_conn(:guest)}
    else
      {community, changelog, _, user} = mock_article(:changelog)

      {:ok, changelog_last_week} = backdate(changelog, @last_week)

      {outside_community, changelog, _, outside_user} = mock_article(:changelog)

      {:ok, changelog_last_month} = backdate(changelog, @last_month)

      {community, changelog, _, user} = mock_article(:changelog, community, user)

      {:ok, changelog_last_year} = backdate(changelog, @last_year)

      if context[:full_timeline] do
        Enum.each(1..@today_count, fn _index ->
          {_, today_article, _, _} =
            if context[:distinct_today_communities] do
              mock_article(:changelog)
            else
              mock_article(:changelog, outside_community, outside_user)
            end

          if context[:comment_order] do
            {:ok, _} =
              backdate(today_article, DateTime.add(DateTime.utc_now(:second), -60, :second))
          end
        end)
      end

      guest_conn = simu_conn(:guest)

      fixtures =
        ~m(guest_conn user changelog_last_week changelog_last_month changelog_last_year community)a

      case context[:extra_users] do
        2 ->
          {:ok, user2} = db_insert(:user)
          {:ok, user3} = db_insert(:user)
          {:ok, Map.merge(fixtures, ~m(user2 user3)a)}

        1 ->
          {:ok, user2} = db_insert(:user)
          {:ok, Map.put(fixtures, :user2, user2)}

        nil ->
          {:ok, fixtures}
      end
    end
  end

  describe "[query paged_changelogs filter pagination]" do
    @tag :full_timeline
    test "should get pagination info", ~m(guest_conn)a do
      variables = %{pagi: %{offset: %{page: 1, size: 10}}, filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      assert results |> is_valid_pagination?
      assert results["pageInfo"]["size"] == 10
      assert results["pageInfo"]["totalCount"] >= @total_count
      assert results["entries"] |> List.first() |> Map.get("communityTags") |> is_list
    end

    @tag :full_timeline
    test "publish order should work", ~m(guest_conn community user)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "PUBLISH"}}

      changelog_attrs = mock_attrs(:changelog, %{community_id: community.id})

      {:ok, changelog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          changelog_attrs,
          user
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      first_changelog = results["entries"] |> List.first()
      assert first_changelog["innerId"] > article_inner_id(changelog, community)
    end

    @tag extra_users: 2
    @tag :full_timeline
    @tag :distinct_today_communities
    test "upvotes_count order should work",
         ~m(guest_conn community changelog_last_week user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "UPVOTES"}}

      {:ok, _} = CMS.Interactions.upvote(changelog_last_week, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(changelog_last_week, user2, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(changelog_last_week, user3, Ecto.UUID.generate())

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      first_changelog = results["entries"] |> List.first()

      assert first_changelog["innerId"] ===
               to_string(article_inner_id(changelog_last_week, community))
    end

    @tag extra_users: 2
    test "comments_count order should work",
         ~m(guest_conn community changelog_last_week user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "COMMENTS"}}
      changelog_id = article_inner_id(changelog_last_week, community)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          changelog_id,
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          changelog_id,
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          changelog_id,
          mock_comment(),
          user3,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      first_changelog = results["entries"] |> List.first()

      assert first_changelog["innerId"] ===
               to_string(article_inner_id(changelog_last_week, community))
    end

    @tag extra_users: 2
    test "views order should work", ~m(guest_conn community user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "VIEWS"}}

      changelog_attrs = mock_attrs(:changelog, %{community_id: community.id})

      {:ok, changelog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          changelog_attrs,
          user
        )

      track_view(changelog, user)
      track_view(changelog, user2)
      track_view(changelog, user3)

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      first_changelog = results["entries"] |> List.first()
      assert first_changelog["innerId"] == to_string(article_inner_id(changelog, community))
    end

    test "should get valid article document", ~m(guest_conn community user)a do
      changelog_attrs = mock_attrs(:changelog, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          changelog_attrs,
          user
        )

      variables = %{pagi: %{offset: %{page: 1, size: 10}}, filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      changelog = results["entries"] |> List.first()

      assert not Map.has_key?(changelog, "body")
    end

    test "support community_tag filter", ~m(guest_conn community user)a do
      changelog_attrs = mock_attrs(:changelog, %{community_id: community.id})

      {:ok, changelog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          changelog_attrs,
          user
        )

      community_tag_attrs = mock_attrs(:community_tag)

      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :changelog,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Communities.set_tag(changelog, community_tag.id, user, Ecto.UUID.generate())

      variables = %{
        pagi: %{offset: %{page: 1, size: 10}},
        filter: %{community_tag: community_tag.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      variables = %{
        pagi: %{offset: %{page: 1, size: 10}},
        filter: %{community_tags: [community_tag.slug]}
      }

      results2 = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      assert results == results2

      changelog = results["entries"] |> List.first()
      assert results["pageInfo"]["totalCount"] == 1
      assert exist_in?(%{id: to_string(community_tag.id)}, changelog["communityTags"])
    end

    test "support community filter", ~m(guest_conn community user)a do
      changelog_attrs = mock_attrs(:changelog, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          changelog_attrs,
          user
        )

      changelog_attrs2 = mock_attrs(:changelog, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          changelog_attrs2,
          user
        )

      variables = %{
        pagi: %{offset: %{page: 1, size: 10, config_revision: 0}},
        filter: %{community: community.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      changelog = results["entries"] |> List.first()
      assert results["pageInfo"]["totalCount"] == 4
      assert changelog["community"]["slug"] == community.slug
    end

    test "returns cancan error when community changelog thread is disabled",
         ~m(guest_conn community user)a do
      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :enable,
          %{
            changelog: false
          },
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        pagi: %{offset: %{page: 1, size: 10, config_revision: 0}},
        filter: %{community: community.slug}
      }

      assert guest_conn
             |> query_error?(
               S.Article.q(:paged_articles, :changelog),
               variables,
               ErrorCat.code(ArticleErrorCat.thread_not_visible())
             )
    end

    @tag :no_articles
    test "request large size fails", ~m(guest_conn)a do
      variables = %{pagi: %{offset: %{page: 1, size: 200}}, filter: %{}}

      assert guest_conn
             |> query_error?(
               S.Article.q(:paged_articles, :changelog),
               variables,
               ErrorCat.code(GroupherServer.Pagi.ErrorCat.size_out_of_range())
             )
    end

    @tag :no_articles
    test "request 0 or neg-size fails", ~m(guest_conn)a do
      variables_0 = %{pagi: %{offset: %{page: 1, size: 0}}, filter: %{}}
      variables_neg_1 = %{pagi: %{offset: %{page: 1, size: -1}}, filter: %{}}

      assert guest_conn
             |> query_error?(
               S.Article.q(:paged_articles, :changelog),
               variables_0,
               ErrorCat.code(GroupherServer.Pagi.ErrorCat.size_out_of_range())
             )

      assert guest_conn
             |> query_error?(
               S.Article.q(:paged_articles, :changelog),
               variables_neg_1,
               ErrorCat.code(GroupherServer.Pagi.ErrorCat.size_out_of_range())
             )
    end

    @tag :full_timeline
    test "pagination should have default page and size arg", ~m(guest_conn)a do
      variables = %{filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      assert results |> is_valid_pagination?
      assert results["pageInfo"]["size"] == @page_size
      assert results["pageInfo"]["totalCount"] >= @total_count
    end
  end

  describe "[query paged_changelogs filter sort]" do
    test "filter community should get changelogs which belongs to that community",
         ~m(guest_conn community user)a do
      {:ok, changelog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          mock_attrs(:changelog),
          user
        )

      variables = %{filter: %{community: community.slug}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      assert length(results["entries"]) == 3

      assert results["entries"]
             |> Enum.any?(&(&1["innerId"] == to_string(article_inner_id(changelog, community))))
    end

    test "should have a active_at same with inserted_at", ~m(guest_conn community user)a do
      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          mock_attrs(:changelog),
          user
        )

      variables = %{filter: %{community: community.slug}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      changelog = results["entries"] |> List.first()

      assert changelog["inserted_at"] == changelog["active_at"]
    end

    test "filter sort should have default :desc_active", ~m(guest_conn)a do
      variables = %{filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      active_timestamps = results["entries"] |> Enum.map(& &1["activeAt"])

      {:ok, first_inserted_time, 0} = active_timestamps |> List.first() |> DateTime.from_iso8601()
      {:ok, last_inserted_time, 0} = active_timestamps |> List.last() |> DateTime.from_iso8601()

      assert :gt = DateTime.compare(first_inserted_time, last_inserted_time)
    end

    test "filter sort MOST_VIEWS should work",
         ~m(guest_conn community changelog_last_year)a do
      Repo.update_all(
        from(summary in ArticleStats,
          where: summary.thread == :changelog and summary.article_id == ^changelog_last_year.id
        ),
        set: [views: 10, views_revision: 1, snapshot_at: DateTime.utc_now(:second)]
      )

      most_views_changelog =
        ArticleStats
        |> where([summary], summary.thread == :changelog)
        |> order_by(desc: :views)
        |> limit(1)
        |> Repo.one()

      variables = %{filter: %{sort: "MOST_VIEWS"}}

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      find_changelog = results |> Map.get("entries") |> hd

      assert most_views_changelog.article_id == changelog_last_year.id

      assert find_changelog["innerId"] ==
               to_string(article_inner_id(changelog_last_year, community))
    end
  end

  describe "[query paged_changelogs private state boundary]" do
    test "public content never exposes viewer-private fields", ~m(user community)a do
      user_conn = simu_conn(:user, user)

      {:ok, changelog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          mock_attrs(:changelog),
          user
        )

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          mock_attrs(:changelog),
          user
        )

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :changelog,
          mock_attrs(:changelog),
          user
        )

      variables = %{filter: %{community: community.slug}}
      results = user_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      assert results["pageInfo"]["totalCount"] == 5

      the_changelog =
        Enum.find(
          results["entries"],
          &(&1["innerId"] == to_string(article_inner_id(changelog, community)))
        )

      refute Map.has_key?(the_changelog, "viewerHasViewed")
      refute Map.has_key?(the_changelog, "viewerHasUpvoted")
      refute Map.has_key?(the_changelog, "viewerHasCollected")

      track_view(changelog, user)

      {:ok, _} = CMS.Interactions.upvote(changelog, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.collect(changelog, user, Ecto.UUID.generate())

      results = user_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      the_changelog =
        Enum.find(
          results["entries"],
          &(&1["innerId"] == to_string(article_inner_id(changelog, community)))
        )

      refute Map.has_key?(the_changelog, "viewerHasViewed")
      refute Map.has_key?(the_changelog, "viewerHasUpvoted")
      refute Map.has_key?(the_changelog, "viewerHasCollected")

      refute Map.has_key?(the_changelog, "meta")
    end
  end

  @doc """
  test: FILTER when [TODAY] [THIS_WEEK] [THIS_MONTH] [THIS_YEAR]
  """
  describe "[query paged_changelogs filter when]" do
    @tag :full_timeline
    test "THIS_YEAR option should work", ~m(guest_conn community changelog_last_year)a do
      variables = %{filter: %{when: "THIS_YEAR"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      assert results["entries"]
             |> Enum.any?(
               &(&1["innerId"] != to_string(article_inner_id(changelog_last_year, community)))
             )
    end

    @tag :full_timeline
    test "TODAY option should work", ~m(guest_conn)a do
      variables = %{filter: %{when: "TODAY"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      expect_count = @total_count - @last_year_count - @last_month_count - @last_week_count

      assert results["pageInfo"]["totalCount"] >= expect_count
    end

    @tag :full_timeline
    test "THIS_WEEK option should work", ~m(guest_conn)a do
      variables = %{filter: %{when: "THIS_WEEK"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      assert results["pageInfo"]["totalCount"] >= @today_count
    end

    @tag :full_timeline
    test "THIS_MONTH option should work", ~m(guest_conn community changelog_last_month)a do
      variables = %{filter: %{when: "THIS_MONTH"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      assert results["entries"]
             |> Enum.any?(&(&1["innerId"] != article_inner_id(changelog_last_month, community)))
    end
  end

  describe "[paged changelogs active_at]" do
    @tag :full_timeline
    @tag extra_users: 1
    @tag :comment_order
    test "latest commented changelog should appear on top",
         ~m(guest_conn community changelog_last_week user2)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      entries = results["entries"]
      first_changelog = entries |> List.first()
      refute matches_article?(first_changelog, community, changelog_last_week)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog_last_week, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)

      entries = results["entries"]
      first_changelog = entries |> List.first()

      assert matches_article?(first_changelog, community, changelog_last_week)
    end

    @tag :full_timeline
    @tag extra_users: 1
    test "comment on very old changelog have no effect",
         ~m(guest_conn community changelog_last_year user2)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{}}

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog_last_year, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      entries = results["entries"]
      first_changelog = entries |> List.first()

      refute matches_article?(first_changelog, community, changelog_last_year)
    end

    @tag :full_timeline
    test "latest changelog author commented changelog have no effect",
         ~m(guest_conn community changelog_last_week)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{}}

      changelog =
        CMS.Model.Article |> Repo.get!(changelog_last_week.id) |> Repo.preload(author: :user)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          changelog.author.user,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :changelog), variables)
      entries = results["entries"]
      first_changelog = entries |> List.first()

      refute matches_article?(first_changelog, community, changelog_last_week)
    end
  end

  defp track_view(article, user) do
    assert {:ok, %{tracked: true}} =
             track_article_view(article, user, read_purpose: :public_read)
  end

  defp matches_article?(entry, community, article) do
    entry["innerId"] == to_string(article_inner_id(article, community)) and
      entry["community"]["slug"] == community.slug
  end

  defp backdate(article, timestamp) do
    stable_article = Repo.get!(CMS.Model.Article, article.id)

    case stable_article
         |> Ecto.Changeset.change(%{inserted_at: timestamp, active_at: timestamp})
         |> Repo.update() do
      {:ok, _stable_article} ->
        {:ok, Map.merge(article, %{inserted_at: timestamp, active_at: timestamp})}

      error ->
        error
    end
  end
end
