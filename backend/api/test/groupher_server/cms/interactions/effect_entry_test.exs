defmodule GroupherServer.Test.CMS.Interactions.EffectEntryTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.CMS
  alias CMS.Interactions.Model.InteractionEvent
  alias CMS.Model.Comment

  test "有效命令产生可靠来源，新命令同值与重复回执不增加来源或逐事件任务" do
    {community, article, _, actor} = mock_article(:post)

    for {add, remove, type, emotion} <- [
          {&CMS.Interactions.upvote(article, actor, &1),
           &CMS.Interactions.undo_upvote(article, actor, &1), :upvote, "fixed"},
          {&CMS.Interactions.collect(article, actor, &1),
           &CMS.Interactions.undo_collect(article, actor, &1), :collect, "fixed"},
          {&CMS.Interactions.emotion(article, :beer, actor, &1),
           &CMS.Interactions.undo_emotion(article, :beer, actor, &1), :emotion, "beer"}
        ] do
      id = Ecto.UUID.generate()
      jobs = Repo.aggregate(Oban.Job, :count)
      assert {:ok, %{reaction_outcome: :changed}} = add.(id)
      assert {:ok, %{reaction_outcome: :changed}} = add.(id)
      assert {:ok, %{reaction_outcome: :unchanged}} = add.(Ecto.UUID.generate())
      assert {:ok, %{reaction_outcome: :changed}} = remove.(Ecto.UUID.generate())

      assert [added, removed] =
               Repo.all(
                 from(e in InteractionEvent,
                   where: e.stable_target_ref == ^article.id and e.type == ^type,
                   order_by: e.action
                 )
               )

      assert added.action == :add and removed.action == :remove
      assert added.community_ref == community.id and added.identity_ref == actor.id
      assert added.emotion == emotion and removed.emotion == emotion
      assert added.fact_ref == removed.fact_ref
      assert Repo.aggregate(Oban.Job, :count) == jobs
    end
  end

  test "非法目标与表情没有可靠来源" do
    {_community, article, _, actor} = mock_article(:post)
    before = Repo.aggregate(InteractionEvent, :count)
    assert {:error, _} = CMS.Interactions.emotion(article, :unknown, actor, Ecto.UUID.generate())
    assert {:error, _} = CMS.Interactions.collect(%Comment{id: -1}, actor, Ecto.UUID.generate())
    assert Repo.aggregate(InteractionEvent, :count) == before
  end
end
