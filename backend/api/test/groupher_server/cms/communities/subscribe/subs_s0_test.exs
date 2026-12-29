defmodule GroupherServer.Test.CMS.Communities.SubsS0Test do
  @moduledoc """
  S0.2 用合成规则状态驱动现有关系命令。仅验证关系与投影，选择及区间尚未持久化。
  """
  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Gate.Context.Scope.Article, as: ArticleContext
  alias CMS.Model.CommunitySubscriber

  @detail """
  query Community($slug: String!) {
    community(slug: $slug) { subscribersCount viewerHasSubscribed }
  }
  """

  @subscriptions """
  query PagedSubscribedCommunities($login: String!) {
    subscribedCommunities(login: $login) { entries { slug } }
  }
  """

  test "Post 来源需可读原绑定且模块开启，模块开关不改社区关系" do
    {community, post, _, _owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    {:ok, other} = mock_community(actor)
    assert {:ok, _} = CMS.subscribe_to_community(community, actor, Ecto.UUID.generate())
    key = [community_id: community.id, user_id: actor.id]
    membership = Repo.get_by!(CommunitySubscriber, key)

    assert {:ok, _} = CMS.Communities.fetch(community.slug, actor, inc_views: false)
    scope = CMS.Gate.scope(Article, actor, :read, ArticleContext.public(:post))
    target = where(scope, [article], article.id == ^post.id)

    assert Repo.exists?(
             where(target, [], as(:gate_article_binding).community_id == ^community.id)
           )

    refute Repo.exists?(where(target, [], as(:gate_article_binding).community_id == ^other.id))

    for enabled <- [false, true] do
      assert {:ok, _} =
               CMS.Dashboard.update_for_operations(
                 community,
                 :enable,
                 %{post: enabled},
                 Ecto.UUID.generate()
               )

      dashboard = Repo.get_by!(CMS.Model.CommunityDashboard, community_id: community.id)
      result = CMS.Communities.Enable.thread?(%{dashboard: dashboard}, :post)
      assert match?({:ok, :post}, result) == enabled
      assert Repo.get_by!(CommunitySubscriber, key) == membership
      assert Repo.get!(Community, community.id).subscribers_count == 1
    end
  end

  test "仅首次选择与最后一项撤销改变人数，暂停与恢复保留关系" do
    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)
    conn = simu_conn(:user, actor)
    owner_conn = simu_conn(:user, owner)
    assert {:ok, _} = CMS.subscribe_to_community(other, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.subscribe_to_community(community, owner, Ecto.UUID.generate())

    # 非 Post 项仅用于模拟选择数量。各项均为测试输入，不代表渠道已开放。
    three = [:post, :changelog, :roadmap]
    five = three ++ [:doc, :feedback]

    steps = [
      {:active, [], 0},
      {:active, three, 1},
      {:active, five, 0},
      {:active, [:post], 0},
      {:paused, [:post], 0},
      {:active, [:post], 0},
      {:active, [], -1},
      {:active, [], 0}
    ]

    Enum.reduce(steps, nil, fn {status, options, delta}, previous ->
      before = Repo.get!(Community, community.id).subscribers_count
      selected = options != []
      assert status != :paused or selected

      case {previous, selected} do
        {nil, true} ->
          assert {:ok, _} = CMS.subscribe_to_community(community, actor, Ecto.UUID.generate())

        {%CommunitySubscriber{}, false} ->
          assert {:ok, _} = CMS.unsubscribe_from_community(community, actor, Ecto.UUID.generate())

        _ ->
          :ok
      end

      current = Repo.get!(Community, community.id)
      user = Repo.get!(User, actor.id)
      membership = Repo.get_by(CommunitySubscriber, community_id: community.id, user_id: actor.id)
      assert current.subscribers_count - before == delta
      assert current.subscribers_count == if(selected, do: 2, else: 1)

      assert MapSet.new(current.meta.subscribed_user_ids) ==
               MapSet.new(if(selected, do: [owner.id, actor.id], else: [owner.id]))

      assert user.subscribed_communities_count == if(selected, do: 2, else: 1)

      assert MapSet.new(user.meta.subscribed_communities_ids) ==
               MapSet.new(if(selected, do: [other.id, community.id], else: [other.id]))

      assert %{"subscribersCount" => count, "viewerHasSubscribed" => ^selected} =
               gq_query(conn, @detail, %{slug: community.slug})

      assert count == current.subscribers_count
      assert %{"viewerHasSubscribed" => true} = gq_query(conn, @detail, %{slug: other.slug})

      assert %{"viewerHasSubscribed" => false} =
               gq_query(owner_conn, @detail, %{slug: other.slug})

      assert %{"viewerHasSubscribed" => true} =
               gq_query(owner_conn, @detail, %{slug: community.slug})

      page = gq_query(conn, @subscriptions, %{login: actor.login})
      slugs = Enum.map(page["entries"], & &1["slug"])
      assert other.slug in slugs
      assert community.slug in slugs == selected
      assert is_struct(membership, CommunitySubscriber) == selected
      if delta == 0, do: assert(membership == previous)
      membership
    end)
  end
end
