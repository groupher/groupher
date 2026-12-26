defmodule GroupherServer.Test.Analysis.UpvoteEventsTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Analysis, CMS, Repo}
  alias CMS.Interactions.Model.{InteractionEvent, ReactionStats}
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Outbox.InteractionDispatcher
  alias CMS.Model.{Article, ArticleBinding, ArticleUpvote}

  setup context do
    unless context[:independent_connections] do
      owner = Sandbox.start_owner!(Repo, shared: true)
      on_exit(fn -> Sandbox.stop_owner(owner) end)
    end

    :ok
  end

  for thread <- [:post, :blog, :changelog, :doc] do
    test "#{thread} records exact add and remove source identity without a synchronous counter" do
      {community, article, _, user} = mock_article(unquote(thread))
      binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
      command = Ecto.UUID.generate()

      assert {:ok, %{reaction_outcome: :changed}} =
               CMS.Interactions.upvote(article, user, command)

      assert [first] = events(article)

      assert first.operation_ref ==
               Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

      assert first.action == :add
      assert first.binding_ref == binding.id
      assert first.identity_ref == user.id

      assert %{upvotes_count: 0, viewer_has_upvoted: true} =
               CMS.Interactions.viewer_state(article, user)

      assert {:ok, %{reaction_outcome: :changed}} =
               CMS.Interactions.upvote(article, user, command)

      assert {:ok, %{reaction_outcome: :unchanged}} =
               CMS.Interactions.upvote(article, user, Ecto.UUID.generate())

      assert [^first] = events(article)

      assert {:ok, %{reaction_outcome: :changed}} =
               CMS.Interactions.undo_upvote(article, user, Ecto.UUID.generate())

      assert length(events(article)) == 2
      last = Enum.find(events(article), &(&1.action == :remove))
      assert last.fact_ref == first.fact_ref
      assert last.binding_ref == first.binding_ref

      assert {:ok, _} = InteractionDispatcher.dispatch()
      assert {:ok, _} = AsyncStats.publish([article.id])
      assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)

      assert %{upvotes_count: 0, viewer_has_upvoted: false} =
               CMS.Interactions.viewer_state(article, user)

      assert Repo.aggregate(
               from(a in Analysis.Model.InteractionAction, where: a.article_id == ^article.id),
               :count
             ) == 2
    end
  end

  test "mirrored article keeps one independent upvote dimension with frozen binding scopes" do
    {community, article, _, user} = mock_article(:post)
    {:ok, destination} = mock_community(user)
    {:ok, other} = db_insert(:user)
    original = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    {:ok, mirror} =
      Repo.transact(fn ->
        CMS.Articles.BindingPersist.mirror(
          Repo.get!(Article, article.id),
          destination,
          Ecto.UUID.generate()
        )
      end)

    assert {:ok, _} = CMS.Interactions.upvote(article, user, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.emotion(article, :beer, other, Ecto.UUID.generate())

    assert {:ok, _} =
             CMS.Interactions.upvote(
               Map.put(article, :community, destination),
               other,
               Ecto.UUID.generate()
             )

    votes = Enum.filter(events(article), &(&1.type == :upvote))

    assert MapSet.new(Enum.map(votes, &{&1.community_ref, &1.binding_ref})) ==
             MapSet.new([{community.id, original.id}, {destination.id, mirror.id}])

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.run()
    assert %{upvotes_count: 2, interaction_revision: 1} = CMS.Interactions.public_state(article)

    assert 1 ==
             Repo.one!(
               from(s in ReactionStats,
                 where:
                   s.article_id == ^article.id and s.type == "emotion" and s.emotion == "beer",
                 select: s.count
               )
             )
  end

  test "rolling back the writing transaction removes Fact, Receipt and reliable source" do
    {_, article, _, user} = mock_article(:post)
    command = Ecto.UUID.generate()

    assert {:error, :cancelled} =
             Repo.transact(fn ->
               assert {:ok, _} = CMS.Interactions.upvote(article, user, command)
               assert [%{action: :add}] = events(article)
               {:error, :cancelled}
             end)

    assert events(article) == []
    refute Repo.exists?(from(row in ArticleUpvote, where: row.article_id == ^article.id))
    refute Repo.get_by(CMS.Model.CommandReceipt, command_id: command)
    refute Repo.exists?(from(row in ReactionStats, where: row.article_id == ^article.id))
  end

  @tag :independent_connections
  test "simultaneous voters commit distinct reliable events and converge in one Stats version" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, _} = mock_article(:post)
      {:ok, first} = db_insert(:user)
      {:ok, second} = db_insert(:user)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn -> CMS.Seeds.FullCommunity.delete(community.slug) end)
      end)

      parent = self()

      workers =
        for actor <- [first, second] do
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              send(parent, {:ready, self()})

              receive do
                :go -> CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
              after
                5_000 -> {:error, :barrier_timeout}
              end
            end)
          end)
        end

      for task <- workers do
        pid = task.pid
        assert_receive {:ready, ^pid}, 3_000
      end

      Enum.each(workers, &send(&1.pid, :go))

      for task <- workers,
          do: assert({:ok, %{reaction_outcome: :changed}} = Task.await(task, 5_000))

      assert length(events(article)) == 2

      assert MapSet.new(Enum.map(events(article), & &1.identity_ref)) ==
               MapSet.new([first.id, second.id])

      assert {:ok, _} = InteractionDispatcher.dispatch()
      assert {:ok, [%{revision: 1}]} = AsyncStats.publish([article.id])
      assert %{upvotes_count: 2, interaction_revision: 1} = CMS.Interactions.public_state(article)
      assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)
    end)
  end

  defp events(article) do
    Repo.all(from(e in InteractionEvent, where: e.article_ref == ^article.id))
  end
end
