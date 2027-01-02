defmodule GroupherServer.Test.Query.PagedArticles.PagedBlogs do
  @moduledoc false

  use GroupherServer.TestMate

  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.Model.{Article, ArticleStats}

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
      {community, blog, _, user} = mock_article(:blog)

      blog_last_week = set_article_times(blog, @last_week)

      {outside_community, blog, _, outside_user} = mock_article(:blog)

      blog_last_month = set_article_times(blog, @last_month)

      {community, blog, _, user} = mock_article(:blog, community, user)

      blog_last_year = set_article_times(blog, @last_year)

      if context[:full_timeline] do
        Enum.each(1..@today_count, fn _index ->
          if context[:distinct_today_communities] do
            mock_article(:blog)
          else
            mock_article(:blog, outside_community, outside_user)
          end
        end)
      end

      guest_conn = simu_conn(:guest)

      fixtures = ~m(guest_conn user blog_last_week blog_last_month blog_last_year community)a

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

  defp set_article_times(article, timestamp) do
    article.id
    |> then(&Repo.get!(Article, &1))
    |> Ecto.Changeset.change(inserted_at: timestamp, active_at: timestamp)
    |> Repo.update!()

    article
  end

  describe "[query paged_blogs filter pagination]" do
    @tag :full_timeline
    test "should get pagination info", ~m(guest_conn)a do
      variables = %{pagi: %{offset: %{page: 1, size: 10}}, filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      assert results |> is_valid_pagination?
      assert results["pageInfo"]["size"] == 10
      assert results["pageInfo"]["totalCount"] >= @total_count
      assert results["entries"] |> List.first() |> Map.get("communityTags") |> is_list
    end

    @tag :full_timeline
    test "publish order should work", ~m(guest_conn community user)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "PUBLISH"}}

      blog_attrs = mock_attrs(:blog, %{community_id: community.id})

      {:ok, blog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          blog_attrs,
          user
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      first_blog = results["entries"] |> List.first()
      assert first_blog["innerId"] > article_inner_id(blog, community)
    end

    @tag extra_users: 2
    @tag :full_timeline
    @tag :distinct_today_communities
    test "upvotes_count order should work",
         ~m(guest_conn community blog_last_week user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "UPVOTES"}}

      {:ok, _} = CMS.Interactions.upvote(blog_last_week, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(blog_last_week, user2, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(blog_last_week, user3, Ecto.UUID.generate())

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      first_blog = results["entries"] |> List.first()

      assert first_blog["innerId"] === to_string(article_inner_id(blog_last_week, community))
    end

    @tag extra_users: 2
    test "comments_count order should work",
         ~m(guest_conn community blog_last_week user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "COMMENTS"}}
      blog_id = article_inner_id(blog_last_week, community)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :blog,
          blog_id,
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :blog,
          blog_id,
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :blog,
          blog_id,
          mock_comment(),
          user3,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      first_blog = results["entries"] |> List.first()
      assert first_blog["innerId"] === to_string(article_inner_id(blog_last_week, community))
    end

    @tag extra_users: 2
    test "views order should work", ~m(guest_conn community user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "VIEWS"}}

      blog_attrs = mock_attrs(:blog, %{community_id: community.id})

      {:ok, blog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          blog_attrs,
          user
        )

      track_view(blog, user)
      track_view(blog, user2)
      track_view(blog, user3)

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      first_blog = results["entries"] |> List.first()
      assert first_blog["innerId"] == to_string(article_inner_id(blog, community))
    end

    test "should get valid article document", ~m(guest_conn community user)a do
      blog_attrs = mock_attrs(:blog, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          blog_attrs,
          user
        )

      variables = %{pagi: %{offset: %{page: 1, size: 10}}, filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      blog = results["entries"] |> List.first()

      assert not Map.has_key?(blog, "body")
    end

    test "support community_tag filter", ~m(guest_conn community user)a do
      blog_attrs = mock_attrs(:blog, %{community_id: community.id})

      {:ok, blog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          blog_attrs,
          user
        )

      community_tag_attrs = mock_attrs(:community_tag)

      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :blog,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Communities.set_tag(blog, community_tag.id, user, Ecto.UUID.generate())

      variables = %{
        pagi: %{offset: %{page: 1, size: 10}},
        filter: %{community_tag: community_tag.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      variables = %{
        pagi: %{offset: %{page: 1, size: 10}},
        filter: %{community_tags: [community_tag.slug]}
      }

      results2 = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      assert results == results2

      blog = results["entries"] |> List.first()
      assert results["pageInfo"]["totalCount"] == 1
      assert exist_in?(community_tag, blog["communityTags"])
    end

    test "support community filter", ~m(guest_conn community user)a do
      blog_attrs = mock_attrs(:blog, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          blog_attrs,
          user
        )

      blog_attrs2 = mock_attrs(:blog, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          blog_attrs2,
          user
        )

      variables = %{
        pagi: %{offset: %{page: 1, size: 10, config_revision: 0}},
        filter: %{community: community.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      blog = results["entries"] |> List.first()
      assert results["pageInfo"]["totalCount"] == 4
      assert blog["community"]["slug"] == community.slug
    end

    test "returns cancan error when community blog thread is disabled",
         ~m(guest_conn community user)a do
      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :enable,
          %{
            blog: false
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
               S.Article.q(:paged_articles, :blog),
               variables,
               ErrorCat.code(ArticleErrorCat.thread_not_visible())
             )
    end

    @tag :no_articles
    test "request large size fails", ~m(guest_conn)a do
      variables = %{pagi: %{offset: %{page: 1, size: 200}}, filter: %{}}

      assert guest_conn
             |> query_error?(
               S.Article.q(:paged_articles, :blog),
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
               S.Article.q(:paged_articles, :blog),
               variables_0,
               ErrorCat.code(GroupherServer.Pagi.ErrorCat.size_out_of_range())
             )

      assert guest_conn
             |> query_error?(
               S.Article.q(:paged_articles, :blog),
               variables_neg_1,
               ErrorCat.code(GroupherServer.Pagi.ErrorCat.size_out_of_range())
             )
    end

    @tag :full_timeline
    test "pagination should have default page and size arg", ~m(guest_conn)a do
      variables = %{filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      assert results |> is_valid_pagination?
      assert results["pageInfo"]["size"] == @page_size
      assert results["pageInfo"]["totalCount"] >= @total_count
    end
  end

  describe "[query paged_blogs filter sort]" do
    test "filter community should get blogs which belongs to that community",
         ~m(guest_conn community user)a do
      {:ok, blog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          mock_attrs(:blog),
          user
        )

      variables = %{filter: %{community: community.slug}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      assert length(results["entries"]) == 3

      assert results["entries"]
             |> Enum.any?(&(&1["innerId"] == to_string(article_inner_id(blog, community))))
    end

    test "should have a active_at same with inserted_at", ~m(guest_conn community user)a do
      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          mock_attrs(:blog),
          user
        )

      variables = %{filter: %{community: community.slug}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      blog = results["entries"] |> List.first()

      assert blog["inserted_at"] == blog["active_at"]
    end

    test "filter sort should have default :desc_active", ~m(guest_conn)a do
      variables = %{filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      active_timestamps = results["entries"] |> Enum.map(& &1["activeAt"])

      {:ok, first_inserted_time, 0} = active_timestamps |> List.first() |> DateTime.from_iso8601()
      {:ok, last_inserted_time, 0} = active_timestamps |> List.last() |> DateTime.from_iso8601()

      assert :gt = DateTime.compare(first_inserted_time, last_inserted_time)
    end

    test "filter sort MOST_VIEWS should work", ~m(guest_conn community blog_last_year)a do
      Repo.update_all(
        from(summary in ArticleStats,
          where: summary.thread == :blog and summary.article_id == ^blog_last_year.id
        ),
        set: [views: 10, views_revision: 1, snapshot_at: DateTime.utc_now(:second)]
      )

      most_views_blog =
        ArticleStats
        |> where([summary], summary.thread == :blog)
        |> order_by(desc: :views)
        |> limit(1)
        |> Repo.one()

      variables = %{filter: %{sort: "MOST_VIEWS"}}

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      find_blog = results |> Map.get("entries") |> hd

      assert most_views_blog.article_id == blog_last_year.id
      assert find_blog["innerId"] == to_string(article_inner_id(blog_last_year, community))
    end
  end

  describe "[query paged_blogs private state boundary]" do
    test "public content never exposes viewer-private fields", ~m(user community)a do
      user_conn = simu_conn(:user, user)

      {:ok, blog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          mock_attrs(:blog),
          user
        )

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          mock_attrs(:blog),
          user
        )

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          mock_attrs(:blog),
          user
        )

      variables = %{filter: %{community: community.slug}}
      results = user_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      assert results["pageInfo"]["totalCount"] == 5

      the_blog =
        Enum.find(
          results["entries"],
          &(&1["innerId"] == to_string(article_inner_id(blog, community)))
        )

      refute Map.has_key?(the_blog, "viewerHasViewed")
      refute Map.has_key?(the_blog, "viewerHasUpvoted")
      refute Map.has_key?(the_blog, "viewerHasCollected")

      track_view(blog, user)

      {:ok, _} = CMS.Interactions.upvote(blog, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.collect(blog, user, Ecto.UUID.generate())

      results = user_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      the_blog =
        Enum.find(
          results["entries"],
          &(&1["innerId"] == to_string(article_inner_id(blog, community)))
        )

      refute Map.has_key?(the_blog, "viewerHasViewed")
      refute Map.has_key?(the_blog, "viewerHasUpvoted")
      refute Map.has_key?(the_blog, "viewerHasCollected")

      refute Map.has_key?(the_blog, "meta")
    end
  end

  @doc """
  test: FILTER when [TODAY] [THIS_WEEK] [THIS_MONTH] [THIS_YEAR]
  """
  describe "[query paged_blogs filter when]" do
    @tag :full_timeline
    test "THIS_YEAR option should work", ~m(guest_conn community blog_last_year)a do
      variables = %{filter: %{when: "THIS_YEAR"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      assert results["entries"]
             |> Enum.any?(
               &(&1["innerId"] != to_string(article_inner_id(blog_last_year, community)))
             )
    end

    @tag :full_timeline
    test "TODAY option should work", ~m(guest_conn)a do
      variables = %{filter: %{when: "TODAY"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      expect_count = @total_count - @last_year_count - @last_month_count - @last_week_count

      assert results["pageInfo"]["totalCount"] >= expect_count
    end

    @tag :full_timeline
    test "THIS_WEEK option should work", ~m(guest_conn)a do
      variables = %{filter: %{when: "THIS_WEEK"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      assert results["pageInfo"]["totalCount"] >= @today_count
    end

    @tag :full_timeline
    test "THIS_MONTH option should work", ~m(guest_conn community blog_last_month)a do
      variables = %{filter: %{when: "THIS_MONTH"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      assert results["entries"]
             |> Enum.any?(&(&1["innerId"] != article_inner_id(blog_last_month, community)))
    end
  end

  describe "[paged blogs active_at]" do
    @tag :full_timeline
    @tag extra_users: 1
    test "latest commented blog should appear on top",
         ~m(guest_conn community blog_last_week user user2)a do
      {:ok, current_blog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          mock_attrs(:blog),
          user
        )

      variables = %{
        pagi: %{offset: %{page: 1, size: 20, config_revision: 0}},
        filter: %{community: community.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      entries = results["entries"]
      first_blog = entries |> List.first()
      assert first_blog["innerId"] !== to_string(article_inner_id(blog_last_week, community))

      set_article_times(current_blog, DateTime.add(DateTime.utc_now(:second), -60, :second))

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog_last_week, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)

      entries = results["entries"]
      first_blog = entries |> List.first()

      assert first_blog["innerId"] == to_string(article_inner_id(blog_last_week, community))
    end

    @tag :full_timeline
    @tag extra_users: 1
    test "comment on very old blog have no effect",
         ~m(guest_conn community blog_last_year user2)a do
      variables = %{
        pagi: %{offset: %{page: 1, size: 20, config_revision: 0}},
        filter: %{community: community.slug}
      }

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog_last_year, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      entries = results["entries"]
      first_blog = entries |> List.first()

      assert first_blog["innerId"] !== to_string(article_inner_id(blog_last_year, community))
    end

    @tag :full_timeline
    test "latest blog author commented blog have no effect",
         ~m(guest_conn community blog_last_week user)a do
      {:ok, _current_blog} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :blog,
          mock_attrs(:blog),
          user
        )

      variables = %{
        pagi: %{offset: %{page: 1, size: 20, config_revision: 0}},
        filter: %{community: community.slug}
      }

      blog =
        blog_last_week.id
        |> then(&Repo.get!(Article, &1))
        |> Repo.preload(author: :user)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          blog.author.user,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :blog), variables)
      entries = results["entries"]
      first_blog = entries |> List.first()

      assert first_blog["innerId"] !== to_string(article_inner_id(blog_last_week, community))
    end
  end

  defp track_view(article, user) do
    assert {:ok, %{tracked: true}} =
             track_article_view(article, user, read_purpose: :public_read)
  end
end
