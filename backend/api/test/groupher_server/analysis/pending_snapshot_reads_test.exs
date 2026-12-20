defmodule GroupherServer.Test.Analysis.PendingSnapshotReadsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS}
  alias Analysis.ArticleInsights.Calendar
  alias CMS.Interactions.Model.InteractionEvent

  test "未消费表情不阻断已有点赞末值，迟到赞仅在实际覆盖后恢复 complete" do
    {_, article, _, actor} = mock_article(:post)
    {:ok, other} = db_insert(:user)
    start = DateTime.utc_now(:second) |> Calendar.floor(:hour) |> DateTime.add(-8, :hour)

    Repo.update_all(from(a in CMS.Model.Article, where: a.id == ^article.id),
      set: [inserted_at: DateTime.add(start, -1, :hour)]
    )

    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    backdate!(article, actor, :upvote, 1, start)
    consume!()

    assert {:ok, _} = CMS.Interactions.upvote(article, other, Ecto.UUID.generate())
    backdate!(article, other, :upvote, 3, start)
    assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())
    backdate!(article, actor, :emotion, 2, start)

    range = %{from: start, to: DateTime.add(start, 5, :hour), interval: :hour}
    assert {:ok, {upvotes, []}} = Analysis.InteractionSnapshots.read_series(article, range, nil)

    assert {:ok, {emotions, []}} =
             Analysis.InteractionSnapshots.read_series(article, range, nil, :emotion, "heart")

    assert %{status: :complete, value: 1} = upvotes[DateTime.add(start, 1, :hour)]
    assert %{status: :complete, value: 1} = upvotes[DateTime.add(start, 2, :hour)]
    assert %{status: :partial, value: nil} = upvotes[DateTime.add(start, 3, :hour)]
    assert %{status: :complete, value: 0} = emotions[DateTime.add(start, 1, :hour)]
    assert %{status: :partial, value: nil} = emotions[DateTime.add(start, 2, :hour)]

    consume!()
    assert {:ok, {upvotes, []}} = Analysis.InteractionSnapshots.read_series(article, range, nil)

    assert {:ok, {emotions, []}} =
             Analysis.InteractionSnapshots.read_series(article, range, nil, :emotion, "heart")

    assert %{status: :complete, value: 2} = upvotes[DateTime.add(start, 4, :hour)]
    assert %{status: :complete, value: 1} = emotions[DateTime.add(start, 4, :hour)]
  end

  defp backdate!(article, actor, type, hour, start) do
    Repo.update_all(
      from(e in InteractionEvent,
        where: e.article_ref == ^article.id and e.identity_ref == ^actor.id and e.type == ^type
      ),
      set: [occurred_at: DateTime.add(start, hour, :hour)]
    )
  end

  defp consume! do
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)
  end
end
