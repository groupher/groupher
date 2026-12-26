defmodule GroupherServer.Test.CMS.QueryBuilderTest do
  @moduledoc """
  通过公开列表核对绑定标签、分类、空条件和计数。
  """

  use GroupherServer.TestMate, async: false

  alias GroupherServer.Pagi
  alias CMS.Model.PostState

  test "空单标签和空标签列表保留无标签行，分类与当前绑定标签同时生效" do
    {community, tagged, _, actor} = mock_article(:post)
    {_, plain, _, _} = mock_article(:post, community, actor)

    {:ok, tag} =
      CMS.Communities.create_tag(
        community,
        :post,
        mock_attrs(:community_tag),
        actor,
        Ecto.UUID.generate()
      )

    assert {:ok, _} = CMS.Communities.set_tag(tagged, tag.id, actor, Ecto.UUID.generate())

    for {post, cat} <- [{tagged, :idea}, {plain, :bug}] do
      state = Repo.get_by!(PostState, article_id: post.id)
      Repo.update!(Ecto.Changeset.change(state, cat: cat))
    end

    for {filter, expected} <- [
          {%{community_tag: ""}, [plain.id, tagged.id]},
          {%{community_tags: []}, [plain.id, tagged.id]},
          {%{community_tag: tag.slug}, [tagged.id]},
          {%{community_tags: [tag.slug], cat: :idea}, [tagged.id]},
          {%{community_tag: tag.slug, cat: :bug}, []},
          {%{cat: :bug}, [plain.id]}
        ] do
      assert {:ok, page} = page(community, filter)
      assert Enum.map(page.entries, & &1.id) == expected
      assert page.page_info.total_count == length(expected)
    end
  end

  test "公开文章页拒绝未声明状态及旧标签键" do
    {community, _, _, _} = mock_article(:post)

    for filter <- [%{status: :open}, %{article_tag: "release"}, %{article_tags: ["release"]}] do
      assert {:error, _} = page(community, filter)
    end
  end

  test "社区 slug、ID 和线程共同限定标签组，未知键不能扩大结果" do
    {community, _, _, actor} = mock_article(:post)
    {:ok, other} = mock_community(actor)

    for {scope, thread} <- [{community, :post}, {community, :blog}, {other, :post}] do
      {:ok, _} =
        CMS.Communities.create_tag(
          scope,
          thread,
          mock_attrs(:community_tag),
          actor,
          Ecto.UUID.generate()
        )
    end

    assert {:ok, groups} =
             CMS.list_community_tag_groups(%{community: community.slug, thread: :post})

    assert groups != []
    assert Enum.all?(groups, &(&1.community_id == community.id and &1.thread == :post))

    assert {:ok, ^groups} =
             CMS.list_community_tag_groups(%{community_id: community.id, thread: :post})

    assert {:ok, []} =
             CMS.list_community_tag_groups(%{community: community.slug, community_id: other.id})

    assert {:ok, []} =
             CMS.list_community_tag_groups(%{community: community.slug, thread: :unknown})

    assert {:error, _} =
             CMS.list_community_tag_groups(%{community: community.slug, status: :open})
  end

  test "社区分类查询拒绝无效分类和未声明的文章排序" do
    scope = CMS.communities_public_query()

    for filter <- [
          %{category: 1},
          %{order: :views},
          %{order: :upvotes},
          %{category: "pl", first: 1}
        ] do
      assert {:error, _} = CMS.query_builder_filter_pack(scope, filter)
    end

    assert {:ok, query} = CMS.query_builder_filter_pack(scope, %{})
    assert query == scope
    assert {:ok, query} = CMS.query_builder_filter_pack(scope, %{category: "pl"})
    assert query.order_bys == []
    assert is_nil(query.limit)
  end

  test "同一 UTC 锚点的日周月年窗口与旧闭区间在微秒边界等价" do
    date = ~D[2024-02-29]

    for {period, start, stop} <- [
          {:today, ~U[2024-02-29 00:00:00Z], ~U[2024-03-01 00:00:00Z]},
          {:this_week, ~U[2024-02-26 00:00:00Z], ~U[2024-03-04 00:00:00Z]},
          {:this_month, ~U[2024-02-01 00:00:00Z], ~U[2024-03-01 00:00:00Z]},
          {:this_year, ~U[2024-01-01 00:00:00Z], ~U[2025-01-01 00:00:00Z]}
        ] do
      assert {:ok, {first, last}} = Helper.QueryBuilder.calendar_window(period, date)
      assert DateTime.compare(first, start) == :eq
      assert DateTime.compare(last, stop) == :eq
      assert DateTime.add(last, -1, :microsecond).microsecond == {999_999, 6}
    end
  end

  test "文章自然日按 UTC 左闭右开，列表与总数共用范围" do
    {community, included, _, actor} = mock_article(:post)
    {_, before, _, _} = mock_article(:post, community, actor)
    {_, after_end, _, _} = mock_article(:post, community, actor)
    start = Datetime.beginning_of_day(Datetime.today())

    for {post, time} <- [
          {included, start},
          {before, DateTime.add(start, -1)},
          {after_end, DateTime.add(start, 86_400)}
        ] do
      Repo.update_all(from(a in Article, where: a.id == ^post.id), set: [inserted_at: time])
    end

    assert {:ok, result} = page(community, %{when: :today})
    assert Enum.map(result.entries, & &1.id) == [included.id]
    assert result.page_info.total_count == 1
  end

  defp page(community, filter) do
    params = %Pagi.Params.Offset{page: 1, size: 20, config_revision: 0}
    CMS.page_articles(:post, Map.put(filter, :community, community.slug), params)
  end
end
