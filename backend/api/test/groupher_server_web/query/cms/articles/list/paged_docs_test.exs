defmodule GroupherServer.Test.Query.PagedArticles.PagedDocs do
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
      {community, doc, _, user} = mock_article(:doc)
      {:ok, doc_last_week} = backdate(doc, @last_week)

      {outside_community, doc, _, outside_user} = mock_article(:doc)
      {:ok, doc_last_month} = backdate(doc, @last_month)

      {community, doc, _, user} = mock_article(:doc, community, user)
      {:ok, doc_last_year} = backdate(doc, @last_year)

      # 保留两个社区的历史文章；时间筛选和数量用例另外创建当天三篇。
      if context[:full_timeline] do
        Enum.each(1..@today_count, fn _index ->
          if context[:distinct_today_communities] do
            mock_article(:doc)
          else
            mock_article(:doc, outside_community, outside_user)
          end
        end)
      end

      guest_conn = simu_conn(:guest)
      fixtures = ~m(guest_conn user doc_last_week doc_last_month doc_last_year community)a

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

  describe "[query paged_docs filter pagination]" do
    @tag :full_timeline
    test "should get pagination info", ~m(guest_conn)a do
      variables = %{pagi: %{offset: %{page: 1, size: 10}}, filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      assert results |> is_valid_pagination?
      assert results["pageInfo"]["size"] == 10
      assert results["pageInfo"]["totalCount"] >= @total_count
      assert results["entries"] |> List.first() |> Map.get("communityTags") |> is_list
    end

    @tag :full_timeline
    test "publish order should work", ~m(guest_conn community user)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "PUBLISH"}}

      doc_attrs = mock_attrs(:doc, %{community_id: community.id})

      {:ok, doc} =
        GroupherServer.Support.Factory.create_published_article(community, :doc, doc_attrs, user,
          command_id: Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      first_doc = results["entries"] |> List.first()
      assert first_doc["innerId"] > article_inner_id(doc, community)
    end

    @tag extra_users: 2
    @tag :full_timeline
    @tag :distinct_today_communities
    test "upvotes_count order should work",
         ~m(guest_conn community doc_last_week user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "UPVOTES"}}

      {:ok, _} = CMS.Interactions.upvote(doc_last_week, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(doc_last_week, user2, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(doc_last_week, user3, Ecto.UUID.generate())

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      first_doc = results["entries"] |> List.first()

      assert first_doc["innerId"] === to_string(article_inner_id(doc_last_week, community))
    end

    @tag extra_users: 2
    test "comments_count order should work",
         ~m(guest_conn community doc_last_week user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "COMMENTS"}}
      doc_id = article_inner_id(doc_last_week, community)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :doc,
          doc_id,
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :doc,
          doc_id,
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :doc,
          doc_id,
          mock_comment(),
          user3,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      first_doc = results["entries"] |> List.first()
      assert first_doc["innerId"] === to_string(article_inner_id(doc_last_week, community))
    end

    @tag extra_users: 2
    test "views order should work", ~m(guest_conn community user user2 user3)a do
      variables = %{pagi: %{offset: %{page: 1, size: 20}}, filter: %{order: "VIEWS"}}

      doc_attrs = mock_attrs(:doc, %{community_id: community.id})

      {:ok, doc} =
        GroupherServer.Support.Factory.create_published_article(community, :doc, doc_attrs, user,
          command_id: Ecto.UUID.generate()
        )

      track_view(doc, user)
      track_view(doc, user2)
      track_view(doc, user3)

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      first_doc = results["entries"] |> List.first()
      assert first_doc["innerId"] == to_string(article_inner_id(doc, community))
    end

    test "should get valid article document", ~m(guest_conn community user)a do
      doc_attrs = mock_attrs(:doc, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(community, :doc, doc_attrs, user,
          command_id: Ecto.UUID.generate()
        )

      variables = %{pagi: %{offset: %{page: 1, size: 10}}, filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      doc = results["entries"] |> List.first()

      assert not Map.has_key?(doc, "body")
    end

    test "support community_tag filter", ~m(guest_conn community user)a do
      doc_attrs = mock_attrs(:doc, %{community_id: community.id})

      {:ok, doc} =
        GroupherServer.Support.Factory.create_published_article(community, :doc, doc_attrs, user,
          command_id: Ecto.UUID.generate()
        )

      community_tag_attrs = mock_attrs(:community_tag)

      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :doc,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Communities.set_tag(doc, community_tag.id, user, Ecto.UUID.generate())

      variables = %{
        pagi: %{offset: %{page: 1, size: 10}},
        filter: %{community_tag: community_tag.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      variables = %{
        pagi: %{offset: %{page: 1, size: 10}},
        filter: %{community_tags: [community_tag.slug]}
      }

      results2 = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      assert results == results2

      doc = results["entries"] |> List.first()
      assert results["pageInfo"]["totalCount"] == 1
      assert exist_in?(community_tag, doc["communityTags"])
    end

    test "support community filter", ~m(guest_conn community user)a do
      doc_attrs = mock_attrs(:doc, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(community, :doc, doc_attrs, user,
          command_id: Ecto.UUID.generate()
        )

      doc_attrs2 = mock_attrs(:doc, %{community_id: community.id})

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(community, :doc, doc_attrs2, user,
          command_id: Ecto.UUID.generate()
        )

      variables = %{
        pagi: %{offset: %{page: 1, size: 10, config_revision: 0}},
        filter: %{community: community.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      doc = results["entries"] |> List.first()
      assert results["pageInfo"]["totalCount"] == 4
      assert doc["community"]["slug"] == community.slug
    end

    test "returns cancan error when community doc thread is disabled",
         ~m(guest_conn community user)a do
      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :enable,
          %{
            doc: false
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
               S.Article.q(:paged_articles, :doc),
               variables,
               ErrorCat.code(ArticleErrorCat.thread_not_visible())
             )
    end

    @tag :no_articles
    test "request large size fails", ~m(guest_conn)a do
      variables = %{pagi: %{offset: %{page: 1, size: 200}}, filter: %{}}

      assert guest_conn
             |> query_error?(
               S.Article.q(:paged_articles, :doc),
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
               S.Article.q(:paged_articles, :doc),
               variables_0,
               ErrorCat.code(GroupherServer.Pagi.ErrorCat.size_out_of_range())
             )

      assert guest_conn
             |> query_error?(
               S.Article.q(:paged_articles, :doc),
               variables_neg_1,
               ErrorCat.code(GroupherServer.Pagi.ErrorCat.size_out_of_range())
             )
    end

    @tag :full_timeline
    test "pagination should have default page and size arg", ~m(guest_conn)a do
      variables = %{filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      assert results |> is_valid_pagination?
      assert results["pageInfo"]["size"] == @page_size
      assert results["pageInfo"]["totalCount"] >= @total_count
    end
  end

  describe "[query paged_docs filter sort]" do
    test "filter community should get docs which belongs to that community",
         ~m(guest_conn community user)a do
      {:ok, doc} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :doc,
          mock_attrs(:doc),
          user,
          command_id: Ecto.UUID.generate()
        )

      variables = %{filter: %{community: community.slug}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      assert length(results["entries"]) == 3

      assert results["entries"]
             |> Enum.any?(&(&1["innerId"] == to_string(article_inner_id(doc, community))))
    end

    test "should have a active_at same with inserted_at", ~m(guest_conn community user)a do
      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :doc,
          mock_attrs(:doc),
          user,
          command_id: Ecto.UUID.generate()
        )

      variables = %{filter: %{community: community.slug}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      doc = results["entries"] |> List.first()

      assert doc["inserted_at"] == doc["active_at"]
    end

    test "Doc activeAt falls back to public time when Article active_at is nil",
         ~m(guest_conn community user)a do
      {:ok, doc} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :doc,
          mock_attrs(:doc),
          user,
          command_id: Ecto.UUID.generate()
        )

      Repo.update!(Ecto.Changeset.change(doc, active_at: nil))

      variables = %{
        pagi: %{offset: %{page: 1, size: 20, config_revision: 0}},
        filter: %{community: community.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      inner_id = to_string(article_inner_id(doc, community))
      entry = Enum.find(results["entries"], &(&1["innerId"] == inner_id))
      assert is_binary(entry["activeAt"])
      assert entry["activeAt"] == entry["insertedAt"]
    end

    test "filter sort should have default :desc_active", ~m(guest_conn)a do
      variables = %{filter: %{}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      active_timestamps = results["entries"] |> Enum.map(& &1["activeAt"])

      {:ok, first_inserted_time, 0} = active_timestamps |> List.first() |> DateTime.from_iso8601()
      {:ok, last_inserted_time, 0} = active_timestamps |> List.last() |> DateTime.from_iso8601()

      assert :gt = DateTime.compare(first_inserted_time, last_inserted_time)
    end

    test "filter sort MOST_VIEWS should work", ~m(guest_conn community doc_last_year)a do
      Repo.update_all(
        from(summary in ArticleStats,
          where: summary.thread == :doc and summary.article_id == ^doc_last_year.id
        ),
        set: [views: 10, views_revision: 1, snapshot_at: DateTime.utc_now(:second)]
      )

      most_views_doc =
        ArticleStats
        |> where([summary], summary.thread == :doc)
        |> order_by(desc: :views)
        |> limit(1)
        |> Repo.one()

      variables = %{filter: %{sort: "MOST_VIEWS"}}

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      find_doc = results |> Map.get("entries") |> hd

      assert most_views_doc.article_id == doc_last_year.id
      assert find_doc["innerId"] == to_string(article_inner_id(doc_last_year, community))
    end
  end

  describe "[query paged_docs private state boundary]" do
    test "public content never exposes viewer-private fields", ~m(user community)a do
      user_conn = simu_conn(:user, user)

      {:ok, doc} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :doc,
          mock_attrs(:doc),
          user,
          command_id: Ecto.UUID.generate()
        )

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :doc,
          mock_attrs(:doc),
          user,
          command_id: Ecto.UUID.generate()
        )

      {:ok, _} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :doc,
          mock_attrs(:doc),
          user,
          command_id: Ecto.UUID.generate()
        )

      variables = %{filter: %{community: community.slug}}
      results = user_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      assert results["pageInfo"]["totalCount"] == 5

      the_doc =
        Enum.find(
          results["entries"],
          &(&1["innerId"] == to_string(article_inner_id(doc, community)))
        )

      refute Map.has_key?(the_doc, "viewerHasViewed")
      refute Map.has_key?(the_doc, "viewerHasUpvoted")
      refute Map.has_key?(the_doc, "viewerHasCollected")

      track_view(doc, user)

      {:ok, _} = CMS.Interactions.upvote(doc, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.collect(doc, user, Ecto.UUID.generate())

      results = user_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      the_doc =
        Enum.find(
          results["entries"],
          &(&1["innerId"] == to_string(article_inner_id(doc, community)))
        )

      refute Map.has_key?(the_doc, "viewerHasViewed")
      refute Map.has_key?(the_doc, "viewerHasUpvoted")
      refute Map.has_key?(the_doc, "viewerHasCollected")

      refute Map.has_key?(the_doc, "meta")
    end
  end

  @doc """
  test: FILTER when [TODAY] [THIS_WEEK] [THIS_MONTH] [THIS_YEAR]
  """
  describe "[query paged_docs filter when]" do
    @tag :full_timeline
    test "THIS_YEAR option should work", ~m(guest_conn community doc_last_year)a do
      variables = %{filter: %{when: "THIS_YEAR"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      assert results["entries"]
             |> Enum.any?(
               &(&1["innerId"] != to_string(article_inner_id(doc_last_year, community)))
             )
    end

    @tag :full_timeline
    test "TODAY option should work", ~m(guest_conn)a do
      variables = %{filter: %{when: "TODAY"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      expect_count = @total_count - @last_year_count - @last_month_count - @last_week_count

      assert results["pageInfo"]["totalCount"] >= expect_count
    end

    @tag :full_timeline
    test "THIS_WEEK option should work", ~m(guest_conn)a do
      variables = %{filter: %{when: "THIS_WEEK"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      assert results["pageInfo"]["totalCount"] >= @today_count
    end

    @tag :full_timeline
    test "THIS_MONTH option should work", ~m(guest_conn community doc_last_month)a do
      variables = %{filter: %{when: "THIS_MONTH"}}
      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      assert results["entries"]
             |> Enum.any?(&(&1["innerId"] != article_inner_id(doc_last_month, community)))
    end
  end

  describe "[paged docs active_at]" do
    @tag extra_users: 1
    @tag :full_timeline
    test "latest commented doc should appear on top",
         ~m(guest_conn community doc_last_week user2)a do
      {:ok, fresh_doc} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :doc,
          mock_attrs(:doc),
          user2,
          command_id: Ecto.UUID.generate()
        )

      variables = %{
        pagi: %{offset: %{page: 1, size: 20, config_revision: 0}},
        filter: %{community: community.slug}
      }

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      entries = results["entries"]
      first_doc = entries |> List.first()
      assert first_doc["innerId"] !== to_string(article_inner_id(doc_last_week, community))

      # 活跃时间精确到秒，显式拉开新文档与评论刷新之间的顺序。
      {:ok, _} = backdate(fresh_doc, DateTime.add(DateTime.utc_now(:second), -60, :second))

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :doc,
          article_inner_id(doc_last_week, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)

      entries = results["entries"]
      first_doc = entries |> List.first()

      assert first_doc["innerId"] == to_string(article_inner_id(doc_last_week, community))
    end

    @tag extra_users: 1
    @tag :full_timeline
    test "comment on very old doc have no effect",
         ~m(guest_conn community doc_last_year user2)a do
      variables = %{
        pagi: %{offset: %{page: 1, size: 20, config_revision: 0}},
        filter: %{community: community.slug}
      }

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :doc,
          article_inner_id(doc_last_year, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      entries = results["entries"]
      first_doc = entries |> List.first()

      assert first_doc["innerId"] !== to_string(article_inner_id(doc_last_year, community))
    end

    @tag :full_timeline
    test "latest doc author commented doc have no effect",
         ~m(guest_conn community doc_last_week)a do
      {:ok, user} = db_insert(:user)

      {:ok, _fresh_doc} =
        GroupherServer.Support.Factory.create_published_article(
          community,
          :doc,
          mock_attrs(:doc),
          user,
          command_id: Ecto.UUID.generate()
        )

      variables = %{
        pagi: %{offset: %{page: 1, size: 20, config_revision: 0}},
        filter: %{community: community.slug}
      }

      doc = CMS.Model.Article |> Repo.get!(doc_last_week.id) |> Repo.preload(author: :user)

      inner_id =
        Repo.get_by!(CMS.Model.ArticleBinding,
          article_id: doc.id,
          community_id: community.id
        ).inner_id

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :doc,
          inner_id,
          mock_comment(),
          doc.author.user,
          Ecto.UUID.generate()
        )

      results = guest_conn |> gq_query(S.Article.q(:paged_articles, :doc), variables)
      entries = results["entries"]
      first_doc = entries |> List.first()

      assert first_doc["innerId"] !== to_string(article_inner_id(doc_last_week, community))
    end
  end

  defp track_view(article, user) do
    assert {:ok, %{tracked: true}} =
             track_article_view(article, user, read_purpose: :public_read)
  end

  defp backdate(article, timestamp) do
    result =
      CMS.Model.Article
      |> Repo.get!(article.id)
      |> Ecto.Changeset.change(%{inserted_at: timestamp, active_at: timestamp})
      |> Repo.update()

    case result do
      {:ok, _stable_article} ->
        {:ok, Map.merge(article, %{inserted_at: timestamp, active_at: timestamp})}

      error ->
        error
    end
  end
end
