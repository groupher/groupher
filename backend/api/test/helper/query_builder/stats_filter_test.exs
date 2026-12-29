defmodule GroupherServer.Test.Helper.QueryBuilder.StatsFilterTest do
  @moduledoc """
  在测试内组装授权、统计就绪检查和表达式，逐项对照 search_counts/2。
  批量读取与候选补取由 Search 负责。
  """

  use GroupherServer.TestMate, async: false

  alias CMS.Interactions.Model.{ReactionStats, StatsPublicationFence}
  alias CMS.Model.{ArticleReviewBlock, ArticleStats}
  alias CMS.Model.Interaction.RoaringBitmap
  alias Helper.QueryBuilder.SQL

  require RoaringBitmap

  @limits %{max_depth: 4, max_leaves: 4, max_in_values: 3, max_text_bytes: 16}
  @vote {:gte, :upvotes, 10}

  test "按授权绑定过滤 11/9/30/10 和合法零票，保留原候选顺序" do
    {community, a, _, owner} = mock_article(:post)

    [b, c, d, zero] =
      for _ <- 1..4 do
        {_, article, _, _} = mock_article(:post, community, owner)
        article
      end

    for {article, count} <- [{a, 11}, {b, 9}, {c, 30}, {d, 10}] do
      project(article, count)
    end

    {:ok, other} = mock_community(owner)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn ->
               CMS.Articles.BindingPersist.mirror(a, other, Ecto.UUID.generate())
             end)

    candidates = [a, b, c, d, zero]
    root = scope(candidates, community)

    counts =
      for article <- candidates do
        assert {:ok, %{upvotes_count: count}} = CMS.ArticleStats.search_counts(:post, article.id)
        count
      end

    assert counts == [11, 9, 30, 10, 0]
    assert {:ok, matches} = sample(fn -> filter(root, @vote) end)
    assert Enum.filter(candidates, &(&1.id in matches)) == [a, c, d]
    assert length(matches) == 3
    assert {:ok, [id]} = filter(root, {:eq, :upvotes, 0})
    assert id == zero.id
    assert {:ok, ids} = filter(root, {:and, [{:gt, :upvotes, 9}, {:lte, :upvotes, 11}]})
    assert Enum.sort(ids) == Enum.sort([a.id, d.id])
    assert {:ok, ids} = filter(root, {:lt, :upvotes, 10})
    assert Enum.sort(ids) == Enum.sort([b.id, zero.id])
    assert {:ok, [id]} = filter(scope([a], other), @vote)
    assert id == a.id
  end

  test "缺证先于 NOT 和 OR，Gate 排除的缺证目标不影响可见分支" do
    {community, article, _, owner} = mock_article(:post)
    {_, zero, _, _} = mock_article(:post, community, owner)
    root = scope([article, zero], community)
    fence = project(article, 10)
    fence = fence |> Ecto.Changeset.change(repair_required: true) |> Repo.update!()
    assert_unavailable(root, article)
    fence |> Ecto.Changeset.change(repair_required: false) |> Repo.update!()
    Repo.delete_all(from(r in ReactionStats, where: r.article_id == ^article.id))
    assert_unavailable(root, article)
    Repo.delete_all(from(s in ArticleStats, where: s.article_id == ^article.id))
    Repo.delete!(fence)
    assert_unavailable(root, article)

    Repo.insert!(%ArticleReviewBlock{
      article_id: article.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:ok, [id]} = filter(root, {:not, @vote})
    assert id == zero.id
  end

  defp assert_unavailable(root, article) do
    assert {:error, _} = CMS.ArticleStats.search_counts(:post, article.id)

    for tree <- [{:eq, :upvotes, 0}, {:not, @vote}, {:or, [@vote, {:eq, :upvotes, 0}]}] do
      assert {:error, :source_unavailable} = filter(root, tree)
    end
  end

  defp scope(candidates, community) do
    ids = Enum.map(candidates, & &1.id)
    visible = CMS.Articles.Pagination.public_binding_ids(:post)

    from(b in ArticleBinding,
      as: :binding,
      where:
        b.id in subquery(visible) and b.article_id in ^ids and b.community_id == ^community.id,
      left_join: s in ArticleStats,
      as: :stats,
      on: s.article_id == b.article_id and s.thread == b.thread,
      left_join: r in ReactionStats,
      as: :reaction,
      on: r.article_id == b.article_id and r.type == "upvote" and r.emotion == "fixed",
      left_join: f in StatsPublicationFence,
      as: :fence,
      on:
        f.target_type == "article" and f.target_ref == type(b.article_id, :string) and
          f.type == "upvote" and f.emotion == "fixed"
    )
  end

  defp filter(root, tree) do
    count = dynamic([reaction: r], coalesce(r.count, 0))

    fields = %{
      upvotes: %{
        type: :integer,
        ops: [:eq, :gt, :gte, :lt, :lte],
        nullable: false,
        source: {:value, count, :integer}
      }
    }

    unavailable =
      from([stats: s, reaction: r, fence: f] in root,
        where: is_nil(s.id) or f.repair_required or (f.latest_revision > 0 and is_nil(r.id))
      )

    with {:ok, query} <- SQL.filter(root, tree, fields, @limits) do
      if Repo.exists?(unavailable) do
        {:error, :source_unavailable}
      else
        {:ok, Repo.all(select(query, [binding: b], b.article_id))}
      end
    end
  end

  defp project(article, count) do
    actors = Enum.to_list(1..count)
    now = DateTime.utc_now(:second)

    rows =
      from(a in Article,
        where: a.id == ^article.id,
        select: %{
          article_id: a.id,
          target_type: "article",
          type: "upvote",
          emotion: "fixed",
          user_ids: RoaringBitmap.merge(nil, type(^actors, {:array, :integer})),
          count: type(^count, :integer),
          revision: 1,
          published_at: type(^now, :utc_datetime)
        }
      )

    assert {1, _} = Repo.insert_all(ReactionStats, rows)

    Repo.insert!(%StatsPublicationFence{
      target_type: "article",
      target_ref: article.id,
      type: "upvote",
      emotion: "fixed",
      latest_revision: 1
    })
  end

  defp sample(fun) do
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(ref, event, &__MODULE__.record/4, {self(), ref})

    try do
      {elapsed, result} = :timer.tc(fun)
      assert_receive {^ref, check, first}
      assert_receive {^ref, matches, second}
      refute_received {^ref, _, _}
      assert check =~ "LEFT OUTER JOIN"
      assert check =~ "repair_required"
      assert matches =~ "coalesce"

      if System.get_env("MEH03_Q2_REPORT") == "1" do
        IO.inspect({elapsed, first, second}, label: "Q2 总耗时及两次 SQL 耗时，单位微秒")
      end

      result
    after
      :telemetry.detach(ref)
    end
  end

  def record(_event, measurements, metadata, {owner, ref}) do
    if self() == owner or owner in Process.get(:"$callers", []) do
      elapsed = System.convert_time_unit(measurements.query_time, :native, :microsecond)
      send(owner, {ref, metadata.query, elapsed})
    end
  end
end
