defmodule GroupherServer.Test.Analysis.PendingSnapshotReadsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{Analysis, CMS}
  alias Analysis.{Aggregator, HourlySnapshots, MetricEvent}
  alias Analysis.ArticleInsights.Calendar
  alias Analysis.Model.ArticleHourlySnapshot

  test "后台写快照前，读者可区分未处理的表情、已知赞数和被更新末值取代的旧待办" do
    {community, article, _, _} = mock_article(:post)
    binding = Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id)
    start = DateTime.utc_now(:second) |> Calendar.floor(:hour) |> DateTime.add(-8, :hour)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^article.id),
      set: [inserted_at: DateTime.add(start, -1, :hour)]
    )

    event = fn hour, metric, emotion, revision, total ->
      assert {:ok, :pass} =
               MetricEvent.append(%{
                 operation_id: Ecto.UUID.generate(),
                 article_type: :post,
                 article_id: article.id,
                 binding_id: binding.id,
                 community_id: community.id,
                 metric: metric,
                 emotion: emotion,
                 occurred_at: DateTime.add(start, hour, :hour),
                 inserted_at: ~U[2000-01-01 00:00:00Z],
                 interaction_revision: revision,
                 total_after: total
               })
    end

    event.(1, :upvote_added, nil, 2, 5)
    assert {:ok, 1} = Aggregator.run(1)
    event.(0, :upvote_added, nil, 1, 4)
    event.(2, :emotion_added, "heart", 3, 1)
    event.(2, :emotion_added, "heart", 4, 2)

    # 迟到的旧赞发生在已发布的赞数之前，所选区间沿用最新的已完成小时。
    # 表情自己的待办从第 2 小时起生效，直到后台消费完成。
    from = DateTime.add(start, 1, :hour)
    ending = DateTime.add(start, 5, :hour)
    range = %{from: from, to: ending}
    keys = ["upvote", "emotion:heart"]
    assert {:ok, {hours, []}} = HourlySnapshots.read_series(article, range, keys, nil)

    assert Enum.all?(hours["upvote"], fn {_, point} ->
             point.status == :complete and point.value == 5
           end)

    assert %{status: :complete, value: 0} = hours["emotion:heart"][from]
    assert %{status: :partial, value: nil} = hours["emotion:heart"][DateTime.add(start, 4, :hour)]

    snapshots = from(s in ArticleHourlySnapshot, where: s.article_id == ^article.id)
    assert Repo.aggregate(snapshots, :count) == 1

    assert {:ok, 3} = Aggregator.run(3)
    assert {:ok, {hours, []}} = HourlySnapshots.read_series(article, range, keys, nil)
    assert %{status: :complete, value: 2} = hours["emotion:heart"][DateTime.add(start, 4, :hour)]
    assert Repo.aggregate(snapshots, :count) == 3
  end
end
