defmodule GroupherServer.Test.Helper.QueryBuilder.BaselineTest do
  @moduledoc """
  记录现役查询的授权、结果顺序、计数和 SQL。夹具准备在采样范围外。

      领域入口 -> Gate / QueryBuilder / Pagi -> Repo -> 查询事件
  """

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Analysis, Pagi, Test}
  alias Analysis.Contribution.Model.{CommunityContribute, UserContribute}
  alias CMS.Model.{ArticleReviewBlock, CommunityAdmin, CommunitySubscriber}
  alias Pagi.Params.Offset
  alias Test.PostUpvoteFixture

  test "同一文章仅在另一社区有标签时不命中，当前绑定多标签只计一次" do
    {source, shared, _, user} = mock_article(:post)
    {_, local, _, _} = mock_article(:post, source, user)
    {:ok, destination} = mock_community(user)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn ->
               CMS.Articles.BindingPersist.mirror(shared, destination, Ecto.UUID.generate())
             end)

    first = tag(source, user)
    second = tag(source, user)
    remote = tag(destination, user)

    for {article, tag} <- [{local, first}, {local, second}, {shared, remote}] do
      assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, user, Ecto.UUID.generate())
    end

    for {name, scope, filter, expected} <- [
          {:wrong_binding, source, %{community_tag: remote.slug}, []},
          {:remote_binding, destination, %{community_tag: remote.slug}, [shared.id]},
          {:two_tags, source, %{community_tags: [first.slug, second.slug]}, [local.id]},
          {:any_tag, source, %{community_tags: [first.slug, remote.slug]}, [local.id]}
        ] do
      {result, queries} = article_page(name, scope, filter)
      assert_page(result, expected, length(expected))
      assert Enum.any?(queries, &String.contains?(&1.sql, "article_binding_tags"))
      assert Enum.any?(queries, &String.contains?(&1.sql, "count(DISTINCT"))
    end
  end

  test "upvotes 和 views 按领域排序，审核限制同时影响列表和总数" do
    {community, first, _, user} = mock_article(:post)
    {_, second, _, _} = mock_article(:post, community, user)
    {_, third, _, _} = mock_article(:post, community, user)
    assert {:ok, _} = CMS.Interactions.upvote(first, user, Ecto.UUID.generate())
    PostUpvoteFixture.project!(first)
    assert {:ok, _} = CMS.ArticleStats.increment_views(:post, second.id)

    for {order, expected, table_name} <- [
          {:upvotes, [first.id, third.id, second.id], "interaction_reaction_stats"},
          {:views, [second.id, third.id, first.id], "article_stats"}
        ] do
      {result, queries} = article_page(order, community, %{order: order})
      assert_page(result, expected, 3)
      assert Enum.any?(queries, &String.contains?(&1.sql, table_name))
      assert Enum.any?(queries, &String.contains?(&1.sql, "ORDER BY"))

      {page_one, _} = article_page({order, 1}, community, %{order: order}, 1, 2)
      {page_two, _} = article_page({order, 2}, community, %{order: order}, 2, 2)
      assert_page(page_one, Enum.take(expected, 2), 3)
      assert_page(page_two, Enum.drop(expected, 2), 3)
    end

    Repo.insert!(%ArticleReviewBlock{
      article_id: first.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    {result, _} = article_page(:hidden_article, community, %{order: :upvotes})
    assert_page(result, [third.id, second.id], 2)
  end

  test "置顶单列、自然日与游标续页均遵守当前绑定范围" do
    {community, pinned, _, user} = mock_article(:post)
    {_, first, _, _} = mock_article(:post, community, user)
    {_, second, _, _} = mock_article(:post, community, user)
    binding = Repo.get_by!(ArticleBinding, article_id: pinned.id, community_id: community.id)

    Repo.insert!(%CMS.Model.PinnedArticle{
      community_id: community.id,
      thread: :post,
      article_binding_id: binding.id
    })

    {result, _} = article_page(:pinned, community, %{when: :today, sort: :desc_inserted})
    assert_page(result, [second.id, first.id], 2)
    assert {:ok, %{pinned_entries: [%{id: id}]}} = result
    assert id == pinned.id

    config = %Helper.ORM.Pagi.Config{
      api: :cursor,
      default_size: 1,
      max_size: 10,
      revision: 0,
      platform_hard_max: 100
    }

    filter = %{community: community.slug, order: :upvotes}
    cursor = %Pagi.Params.Cursor{first: 1, config_revision: 0}

    assert {{:ok, %{entries: [head], page_info: %{end_cursor: next}}}, _} =
             sample(:cursor_first, fn ->
               CMS.page_articles(:post, filter, cursor, nil, config: config)
             end)

    assert {{:ok, %{entries: [tail], pinned_entries: []}}, _} =
             sample(:cursor_next, fn ->
               CMS.page_articles(:post, filter, %{cursor | after: next}, nil, config: config)
             end)

    assert ids([head, tail]) == [second.id, first.id]
  end

  test "非法分页条件在访问数据库前拒绝" do
    {community, _, _, _} = mock_article(:post)

    for filter <- [
          %{order: :unknown},
          %{sort: :desc_inserted, order: :views},
          %{first: 1},
          %{status: :open},
          %{cat: :unknown},
          %{when: "7d"},
          %{community_tag: "one", community_tags: ["two"]}
        ] do
      assert {{:error, _}, []} = article_page({:invalid, Map.keys(filter)}, community, filter)
    end
  end

  test "社区分类分页和默认推荐分别保留 Pagi 排序与 Home 追加" do
    {:ok, first} = mock_community(user("qzero推荐一"))
    {:ok, second} = mock_community(user("qzero推荐二"))
    {:ok, category} = db_insert(:category)

    pl =
      case Repo.get_by(CMS.Model.Category, slug: "pl") do
        nil ->
          {:ok, created} = db_insert(:category, %{slug: "pl"})
          created

        existing ->
          existing
      end

    for community <- [first, second], item <- [category, pl] do
      Repo.insert!(%CMS.Model.CommunityCategory{community_id: community.id, category_id: item.id})
    end

    assert {{:error, %{reason: :invalid_config_context}}, []} =
             sample(:unbound_revision, fn ->
               CMS.page_communities(%{category: category.slug}, page_params(), nil)
             end)

    {result, queries} =
      sample(:community_page, fn ->
        CMS.page_communities(%{category: category.slug}, nil, nil)
      end)

    assert_page(result, [second.id, first.id], 2)
    assert Enum.any?(queries, &String.contains?(&1.sql, "communities_join_categories"))

    assert {{:ok, matched}, [_]} =
             sample(:community_picker, fn -> CMS.search_communities(first.slug, category.slug) end)

    assert ids(matched) == [first.id]

    assert {{:ok, suggestions}, queries} =
             sample(:default_communities, fn -> Accounts.list_default_community_suggestions() end)

    assert Enum.take(ids(suggestions), 2) == [second.id, first.id]
    assert length(suggestions) <= 21
    assert Enum.any?(queries, &String.contains?(&1.sql, "LIMIT"))
    assert Enum.any?(queries, &String.contains?(&1.sql, "communities_join_categories"))

    case Enum.filter(suggestions, &(&1.slug == "home")) do
      [] -> :ok
      [home] -> assert List.last(suggestions) == home
    end
  end

  test "社区分数同值和 NULL 按 Pagi 决胜键分页，第二页可回读第一页" do
    {:ok, category} = db_insert(:category)
    timestamp = ~U[2024-02-29 12:00:00Z]

    communities =
      for views <- [10, nil, 10, nil] do
        {:ok, community} = mock_community(user("Q5 同分"))

        community =
          Repo.update!(Ecto.Changeset.change(community, views: views, inserted_at: timestamp))

        Repo.insert!(%CMS.Model.CommunityCategory{
          community_id: community.id,
          category_id: category.id
        })

        community
      end

    [first, second, third, fourth] = communities

    for {sort, expected, direction} <- [
          {:most_views, [third, first, fourth, second], "DESC NULLS LAST"},
          {:least_views, [fourth, second, third, first], "ASC NULLS FIRST"}
        ] do
      for page <- [1, 2, 1] do
        params = %Offset{page: page, size: 2}

        {result, queries} =
          sample({:community_order, sort, page}, fn ->
            CMS.page_communities(%{category: category.slug, sort: sort}, params, nil)
          end)

        expected_ids = expected |> Enum.slice((page - 1) * 2, 2) |> ids()
        assert_page(result, expected_ids, 4)
        assert [count, entries] = queries
        refute count.sql =~ "ORDER BY"
        assert entries.sql =~ "ORDER BY"
        assert entries.sql =~ direction
        assert entries.sql =~ ~r/ORDER BY [^,]+, [^,]+\."inserted_at" DESC, [^,]+\."id" DESC/
        assert length(Regex.scan(~r/ORDER BY/, entries.sql)) == 1
      end
    end
  end

  test "文章同秒按绑定 ID 双向排序，游标只接受向前续页" do
    {source, first, _, actor} = mock_article(:post)
    {_, second, _, _} = mock_article(:post, source, actor)
    {_, third, _, _} = mock_article(:post, source, actor)
    {:ok, community} = mock_community(actor)
    articles = [first, second, third]

    bindings =
      for article <- Enum.sort_by(articles, & &1.id, :desc) do
        assert {:ok, {:ok, binding}} =
                 Repo.transaction(fn ->
                   CMS.Articles.BindingPersist.mirror(article, community, Ecto.UUID.generate())
                 end)

        binding
      end

    binding_order = bindings |> Enum.sort_by(& &1.id) |> Enum.map(& &1.article_id)
    assert binding_order == Enum.sort(ids(articles), :desc)

    timestamp = ~U[2024-02-29 12:00:00Z]

    Repo.update_all(from(a in Article, where: a.id in ^ids(articles)),
      set: [inserted_at: timestamp]
    )

    config = %Helper.ORM.Pagi.Config{
      api: :cursor,
      default_size: 2,
      max_size: 10,
      revision: 0,
      platform_hard_max: 100
    }

    for {sort, ordered, direction} <- [
          {:asc_inserted, binding_order, ""},
          {:desc_inserted, Enum.reverse(binding_order), " DESC"}
        ] do
      filter = %{community: community.slug, sort: sort}
      cursor = %Pagi.Params.Cursor{first: 2, config_revision: 0}

      assert {{:ok, %{entries: head, page_info: %{end_cursor: next, has_next_page: true}}},
              queries} =
               sample({:article_order, sort, 1}, fn ->
                 CMS.page_articles(:post, filter, cursor, nil, config: config)
               end)

      assert {{:ok, %{entries: tail, page_info: %{has_next_page: false}}}, more} =
               sample({:article_order, sort, 2}, fn ->
                 CMS.page_articles(:post, filter, %{cursor | after: next}, nil, config: config)
               end)

      assert ids(head) == Enum.take(ordered, 2)
      assert ids(tail) == Enum.drop(ordered, 2)

      for batch <- [queries, more] do
        refute Enum.any?(batch, &String.contains?(&1.sql, "count(DISTINCT"))
        assert [statement] = Enum.filter(batch, &String.contains?(&1.sql, " LIMIT "))

        assert statement.sql =~ ~s("article_bindings" AS a1 ON)

        assert statement.sql =~
                 ~r/ORDER BY a0\."inserted_at"#{direction}, a1\."id"#{direction} LIMIT/
      end
    end

    assert {:error, %{reason: :invalid_config_context}} =
             Pagi.from_input(%{cursor: %{last: 2, before: "opaque", config_revision: 0}})
  end

  test "标签组的社区 slug 改写与预加载顺序" do
    {community, article, _, actor} = mock_article(:post)
    first = tag(community, actor)
    second = tag(community, actor)
    assert {:ok, _} = CMS.Communities.set_tag(article, first.id, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Communities.set_tag(article, second.id, actor, Ecto.UUID.generate())

    assert {{:ok, groups}, queries} =
             sample(:tag_groups, fn ->
               CMS.list_community_tag_groups(%{community: community.slug})
             end)

    assert Enum.all?(groups, &(&1.community_id == community.id))
    assert Enum.map(groups, &{&1.index, &1.id}) == Enum.sort(Enum.map(groups, &{&1.index, &1.id}))
    tags = Enum.flat_map(groups, & &1.tags)
    assert first.id in ids(tags)
    assert second.id in ids(tags)
    assert Enum.any?(queries, &String.contains?(&1.sql, "ORDER BY"))
  end

  test "已发布评论默认升序，降序和父文章撤权均按可见集合计数" do
    {community, post, _, user} = mock_article(:post)

    comments =
      for text <- ["first comment", "second comment"] do
        assert {:ok, comment} =
                 CMS.Comments.create_comment(
                   community,
                   :post,
                   post.inner_id,
                   mock_comment(text),
                   user,
                   Ecto.UUID.generate()
                 )

        comment
      end

    assert {{:error, %{reason: :invalid_config_context}}, []} =
             sample(:comment_unbound_revision, fn ->
               CMS.page_published_comments(user, :post, %{}, page_params(), nil)
             end)

    ids = Enum.map(comments, & &1.id)

    for {name, filter, expected} <- [
          {:default, %{}, ids},
          {:desc, %{sort: :desc_inserted}, Enum.reverse(ids)}
        ] do
      {result, _} =
        sample({:comments, name}, fn ->
          CMS.page_published_comments(user, :post, filter, nil, nil)
        end)

      assert_page(result, expected, 2)
    end

    Repo.insert!(%ArticleReviewBlock{
      article_id: post.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    {result, _} =
      sample(:hidden_parent, fn -> CMS.page_published_comments(user, :post, %{}, nil, nil) end)

    assert_page(result, [], 0)
  end

  test "用户选择和管理员邀请分别按 ID 降序限量，先排除本社区成员和待处理申请" do
    name = "qzero候选"
    users = for _ <- 1..16, do: user(name)
    owner = user(name)
    pending = user(name)
    outsider = user("无管理权限")
    {:ok, community} = mock_community(owner)
    member = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: owner.id)
    member |> Ecto.Changeset.change(is_lord: true) |> Repo.update!()

    assert {:ok, %{status: :pending}} =
             CMS.Communities.Admins.Requests.Commands.Create.execute(
               community,
               pending,
               :apply,
               %{},
               pending,
               Ecto.UUID.generate()
             )

    {:ok, other} = mock_community(outsider)

    assert {:ok, %{status: :pending}} =
             CMS.Communities.Admins.Requests.Commands.Create.execute(
               other,
               List.last(users),
               :apply,
               %{},
               List.last(users),
               Ecto.UUID.generate()
             )

    assert {{:ok, selected}, [query]} = sample(:users, fn -> Accounts.search_users(name) end)
    assert ids(selected) == Enum.take(ids([pending, owner | Enum.reverse(users)]), 15)
    assert String.contains?(query.sql, "ILIKE")
    assert String.contains?(query.sql, "LIMIT")

    assert {{:ok, candidates}, queries} =
             sample(:admin_candidates, fn ->
               CMS.search_community_admin_candidates(community.ref, name, owner)
             end)

    assert ids(candidates) == Enum.take(ids(Enum.reverse(users)), 15)
    assert Enum.any?(queries, &String.contains?(&1.sql, "community_admin_requests"))

    assert {{:error, :permission_denied}, denied} =
             sample(:admin_denied, fn ->
               CMS.search_community_admin_candidates(community.ref, name, outsider)
             end)

    refute Enum.any?(denied, &String.contains?(&1.sql, "ILIKE"))
  end

  test "中英文前缀和中段、空词及特殊字符按字面量匹配" do
    literal = user("qzero甲%乙")
    ordinary = user("qzero甲X乙")
    longer = user("qzero甲XY乙")
    underscore = user("qzero甲_乙")
    backslash = user("qzero甲\\乙")
    english = user("qzeroAlphaBeta")
    whitespace = user("qzero  空格")

    for {term, expected} <- [
          {"qzero甲%乙", [literal]},
          {"qzero甲_乙", [underscore]},
          {"qzero甲\\乙", [backslash]},
          {"甲X", [longer, ordinary]},
          {"qzero甲", [backslash, underscore, longer, ordinary, literal]},
          {"QZEROALPHA", [english]},
          {"pHAb", [english]},
          {"  空格", [whitespace]}
        ] do
      assert {{:ok, matches}, [query]} =
               sample({:pattern, term}, fn -> Accounts.search_users(term) end)

      assert ids(matches) == ids(expected)
      assert query.sql =~ "ILIKE"
      refute query.sql =~ term
    end

    assert {{:ok, empty_term}, [_]} = sample(:empty_term, fn -> Accounts.search_users("") end)

    assert Enum.take(ids(empty_term), 7) ==
             ids([whitespace, english, backslash, underscore, longer, ordinary, literal])

    assert {{:error, :invalid_value}, []} =
             sample(:invalid_term, fn -> Accounts.search_users("a" <> <<0>> <> "b") end)
  end

  test "管理员按字面量匹配，不能用 OR 绕过成员或待处理申请排除" do
    owner = user("qzero邀%请")
    pending = user("qzero邀%请")
    eligible = user("qzero邀%请")
    ordinary = user("qzero邀X请")
    {:ok, community} = mock_community(owner)
    member = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: owner.id)
    member |> Ecto.Changeset.change(is_lord: true) |> Repo.update!()

    assert {:ok, %{status: :pending}} =
             CMS.Communities.Admins.Requests.Commands.Create.execute(
               community,
               pending,
               :apply,
               %{},
               pending,
               Ecto.UUID.generate()
             )

    for {term, expected} <- [
          {"邀%请", [eligible]},
          {"邀X请", [ordinary]},
          {"qzero邀", [ordinary, eligible]}
        ] do
      assert {:ok, matches} = CMS.search_community_admin_candidates(community.ref, term, owner)
      assert ids(matches) == ids(expected)
    end

    assert {:ok, matches} = CMS.search_community_admin_candidates(community.ref, "", owner)
    assert Enum.take(ids(matches), 2) == ids([ordinary, eligible])
    refute owner.id in ids(matches)
    refute pending.id in ids(matches)
  end

  test "订阅关系先过滤和限量，社区时间与订阅时间相反时仍按订阅行排序" do
    {:ok, subscriber} = db_insert(:user)
    {:ok, first} = mock_community(user("qzero社区一"))
    {:ok, second} = mock_community(user("qzero社区二"))
    yesterday = DateTime.add(DateTime.utc_now(:second), -86_400)
    today = DateTime.utc_now(:second)

    for {community, inserted} <- [{first, yesterday}, {second, today}] do
      community |> Ecto.Changeset.change(inserted_at: inserted) |> Repo.update!()
    end

    for {community, inserted} <- [{first, today}, {second, yesterday}] do
      Repo.insert!(%CommunitySubscriber{
        user_id: subscriber.id,
        community_id: community.id,
        inserted_at: inserted,
        updated_at: inserted
      })
    end

    {result, _} =
      sample(:subscribed_communities, fn ->
        Accounts.page_subscribed_communities(subscriber, %{sort: :desc_inserted}, nil)
      end)

    assert_page(result, [second.id, first.id], 2)

    {result, queries} =
      sample(:community_subscribers, fn ->
        CMS.page_community_members(:subscribers, first, %{}, nil, nil)
      end)

    assert {:ok, %{entries: members}} = result
    assert subscriber.id in ids(members)
    assert Enum.all?(members, &is_struct(&1, User))
    assert Enum.any?(queries, &String.contains?(&1.sql, "communities_subscribers"))

    Repo.get_by!(CMS.Model.CommunityLifecycle, community_id: second.id)
    |> Ecto.Changeset.change(state: :suspended)
    |> Repo.update!()

    {result, _} =
      sample(:subscribed_hidden, fn ->
        Accounts.page_subscribed_communities(subscriber, %{}, nil)
      end)

    assert_page(result, [first.id], 1)

    for {sort, expected} <- [{:desc_inserted, first.id}, {:asc_inserted, second.id}] do
      query =
        Accounts.Query.Dataloader.query(
          {"communities_subscribers", CommunitySubscriber},
          %{filter: %{sort: sort, first: 1}}
        )

      assert {[%CommunitySubscriber{community_id: ^expected}], [sql]} =
               sample({:subscriber, sort}, fn ->
                 query |> where([row], row.user_id == ^subscriber.id) |> Repo.all()
               end)

      assert String.contains?(sql.sql, "ORDER BY")
      assert String.contains?(sql.sql, "LIMIT")
    end
  end

  test "实际 Dataloader 批次核对订阅关联的查询形状" do
    {:ok, first} = mock_community(user("qzero批次甲"))
    {:ok, second} = mock_community(user("qzero批次乙"))
    subscriber = user("qzero订阅人")

    today = DateTime.utc_now(:second)

    for {community, inserted} <- [{first, today}, {second, DateTime.add(today, -86_400)}] do
      Repo.insert!(%CommunitySubscriber{
        community_id: community.id,
        user_id: subscriber.id,
        inserted_at: inserted,
        updated_at: inserted
      })
    end

    batch = {:subscribers, %{filter: %{sort: :desc_inserted, first: 1}}}

    {result, queries} =
      sample(:subscriber_batch, fn ->
        loader = Dataloader.add_source(Dataloader.new(), :accounts, Accounts.dataloader_source())
        loader = Enum.reduce([first, second], loader, &Dataloader.load(&2, :accounts, batch, &1))
        loaded = Dataloader.run(loader)
        Enum.map([first, second], &Dataloader.get(loaded, :accounts, batch, &1))
      end)

    assert [[%CommunitySubscriber{} = first_row], [%CommunitySubscriber{} = second_row]] = result
    assert [first_row.community_id, second_row.community_id] == [first.id, second.id]
    assert first_row.user_id == subscriber.id
    assert second_row.user_id == subscriber.id
    assert length(queries) == 1
    assert String.contains?(hd(queries).sql, "LATERAL")
    assert Community.__schema__(:association, :subscribers).related == CommunitySubscriber
    assert User.__schema__(:association, :subscribed_communities).related == CommunitySubscriber

    batch = {:subscribed_communities, %{filter: %{sort: :desc_inserted, first: 1}}}
    loader = Dataloader.add_source(Dataloader.new(), :accounts, Accounts.dataloader_source())
    loaded = loader |> Dataloader.load(:accounts, batch, subscriber) |> Dataloader.run()

    assert [%CommunitySubscriber{user_id: user_id, community_id: community_id}] =
             Dataloader.get(loaded, :accounts, batch, subscriber)

    assert user_id == subscriber.id
    assert community_id == first.id
  end

  test "评论表情查询同时限制评论和用户，空集不返回其他人的记录" do
    {community, post, _, author} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        post.inner_id,
        mock_comment("qzero emotion"),
        author,
        Ecto.UUID.generate()
      )

    first = user("qzero表情一")
    other = user("qzero表情二")

    for actor <- [first, other] do
      assert {:ok, _} = CMS.Interactions.emotion(comment, :heart, actor, Ecto.UUID.generate())
    end

    scope =
      from(e in CMS.Model.CommentUserEmotion,
        where: e.comment_id == ^comment.id and e.user_id == ^first.id
      )

    assert {[%{user_id: user_id, comment_id: comment_id, emotion: "heart"}], [query]} =
             sample(:owned_emotions, fn -> Repo.all(scope) end)

    assert user_id == first.id
    assert comment_id == comment.id
    assert query.sql =~ "WHERE"
    assert query.sql =~ "comment_id"
    assert query.sql =~ "user_id"
    assert is_nil(scope.limit)
    assert [] == Repo.all(where(scope, [e], e.user_id == ^other.id))

    assert {:ok, match} =
             ORM.find_by(CMS.Model.CommentUserEmotion, %{
               comment_id: comment.id,
               user_id: first.id
             })

    assert match.user_id == first.id
  end

  test "通用 pack 在根 binding 追加时间、排序和 first，忽略未知键" do
    first = user("qzero通用一")
    second = user("qzero通用二")
    source = from(u in User, where: u.id in ^[first.id, second.id])
    filter = %{sort: :desc_inserted, when: :today, first: 1, unknown: :ignored}
    query = Helper.QueryBuilder.filter_pack(source, filter)
    assert length(query.order_bys) == 1
    assert length(query.wheres) == 3
    assert query.limit != nil
    assert {[%{id: id}], [sql]} = sample(:generic_pack, fn -> Repo.all(query) end)
    assert id in [first.id, second.id]
    assert String.contains?(sql.sql, "ORDER BY")
    assert String.contains?(sql.sql, "LIMIT")
    assert Helper.QueryBuilder.filter_pack(source, %{unknown: :ignored}) == source
  end

  test "贡献窗口按 inserted_at 的 UTC 自然日筛选，用户另排除未来业务日期" do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)
    today = Datetime.today()
    month_start = today |> Datetime.shift(months: -6) |> Datetime.to_datetime()
    day_start = today |> Datetime.shift(days: -30) |> Datetime.to_datetime()

    Repo.insert_all(UserContribute, [
      contribution(:user_id, user.id, today, month_start, 2),
      contribution(:user_id, user.id, Date.add(today, -1), DateTime.add(month_start, -1), 4),
      contribution(:user_id, user.id, Date.add(today, 1), DateTime.utc_now(:second), 8)
    ])

    Repo.insert_all(CommunityContribute, [
      contribution(:community_id, community.id, today, day_start, 3),
      contribution(
        :community_id,
        community.id,
        Date.add(today, -1),
        DateTime.add(day_start, -1),
        5
      )
    ])

    assert {{:ok, %{total_count: 2, records: [%{date: ^today, count: 2}]}}, [_]} =
             sample(:user_contributions, fn -> Analysis.list_contributions_digest(user) end)

    assert {[%{date: ^today, count: 3}], [_]} =
             sample(:community_records, fn ->
               Analysis.Contribution.Query.community_records(community)
             end)

    assert {{:ok, digest}, _} =
             sample(:community_digest, fn -> Analysis.list_contributions_digest(community) end)

    assert length(digest) == 31
    assert List.last(digest) == 3

    assert {{:ok, ^digest}, []} =
             sample(:community_cached, fn -> Analysis.list_contributions_digest(community) end)
  end

  defp contribution(key, id, date, inserted, count) do
    %{date: date, count: count, inserted_at: inserted, updated_at: inserted}
    |> Map.put(key, id)
  end

  defp tag(community, actor) do
    {:ok, tag} =
      CMS.Communities.create_tag(
        community,
        :post,
        mock_attrs(:community_tag),
        actor,
        Ecto.UUID.generate()
      )

    tag
  end

  defp user(nickname) do
    {:ok, user} = db_insert(:user, %{nickname: nickname})
    user
  end

  defp article_page(name, community, filter, page \\ 1, size \\ 20) do
    sample(name, fn ->
      CMS.page_articles(
        :post,
        Map.put(filter, :community, community.slug),
        page_params(page, size)
      )
    end)
  end

  defp page_params(page \\ 1, size \\ 20) do
    %Offset{page: page, size: size, config_revision: 0}
  end

  defp assert_page({:ok, %{entries: entries, total_count: total}}, expected, total) do
    assert ids(entries) == expected
  end

  defp assert_page({:ok, %{entries: entries, page_info: info}}, expected, total) do
    assert ids(entries) == expected
    assert info.total_count == total
  end

  defp ids(rows), do: Enum.map(rows, & &1.id)

  defp sample(name, fun) do
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(ref, event, &__MODULE__.record/4, {self(), ref})

    try do
      {elapsed, result} = :timer.tc(fun)
      queries = drain(ref, [])

      if System.get_env("MEH03_Q0_REPORT") == "1" do
        report = %{
          case: inspect(name),
          elapsed_us: elapsed,
          query_count: length(queries),
          output: summary(result),
          queries: queries
        }

        IO.puts("Q0 " <> Jason.encode!(report))
      end

      {result, queries}
    after
      :telemetry.detach(ref)
    end
  end

  defp summary({:ok, %{entries: rows, page_info: %{api: :cursor}}}), do: %{ids: ids(rows)}

  defp summary({:ok, %{entries: rows, page_info: info}}) do
    %{ids: ids(rows), total: info.total_count}
  end

  defp summary({:ok, [%{id: _} | _] = rows}), do: %{ids: ids(rows)}
  defp summary({:ok, rows}) when is_list(rows), do: %{rows: length(rows)}
  defp summary({:ok, %{entries: rows, total_count: total}}), do: %{ids: ids(rows), total: total}
  defp summary({:ok, %{total_count: total}}), do: %{total: total}
  defp summary({:error, _}), do: :rejected
  defp summary([%{id: _} | _] = rows), do: %{ids: ids(rows)}
  defp summary([[_ | _] | _] = groups), do: %{ids: Enum.map(groups, &ids/1)}
  defp summary(rows) when is_list(rows), do: %{rows: length(rows)}

  def record(_event, measurements, metadata, {owner, ref}) do
    if self() == owner or owner in Process.get(:"$callers", []) do
      query = %{
        source: metadata.source,
        sql: metadata.query,
        rows: row_count(Map.get(metadata, :result)),
        params: Enum.map(Map.get(metadata, :params) || [], &param_type/1),
        query_us:
          System.convert_time_unit(Map.get(measurements, :query_time, 0), :native, :microsecond)
      }

      send(owner, {ref, query})
    end
  end

  defp row_count({:ok, %{num_rows: count}}), do: count
  defp row_count(_), do: nil

  defp param_type(value) when is_binary(value), do: :binary
  defp param_type(value) when is_integer(value), do: :integer
  defp param_type(value) when is_list(value), do: :list
  defp param_type(%module{}), do: module
  defp param_type(_), do: :other

  defp drain(ref, queries) do
    receive do
      {^ref, query} -> drain(ref, [query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end
end
