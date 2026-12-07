defmodule GroupherServer.Test.Analysis.UpvoteEventsTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.Model.{ArticleHourlySnapshot, MetricEvent}
  alias CMS.Articles.BindingPersist
  alias CMS.Model.{Article, ArticleBinding, ArticleUpvote, PostReactionInfo}

  setup context do
    unless context[:independent_connections] do
      owner = Sandbox.start_owner!(Repo, shared: true)
      on_exit(fn -> Sandbox.stop_owner(owner) end)
    end

    :ok
  end

  for thread <- [:post, :blog, :changelog, :doc] do
    test "#{thread} records both set-state changes with the exact committed counter and revision" do
      {community, article, _, user} = mock_article(unquote(thread))
      binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
      {:ok, info} = CMS.Artiment.Matcher.match_interaction(article)
      command_id = Ecto.UUID.generate()

      assert {:ok, %{reaction_outcome: :changed}} =
               CMS.Interactions.upvote(article, user, command_id)

      counter =
        from(row in info.reaction_info_model,
          where: row.article_id == ^article.id,
          select: map(row, [:interaction_revision, :interaction_snapshot_at, :upvotes_count])
        )

      projection = Repo.one!(counter)
      assert [first] = events(article)

      assert first.operation_id ==
               Repo.get_by!(CMS.Model.CommandReceipt, command_id: command_id).operation_ref

      assert first.total_after == projection.upvotes_count
      assert first.interaction_revision == projection.interaction_revision
      assert first.occurred_at == projection.interaction_snapshot_at
      assert first.value == 1
      assert first.binding_id == binding.id

      assert {:ok, %{reaction_outcome: :changed}} =
               CMS.Interactions.upvote(article, user, command_id)

      assert {:ok, %{reaction_outcome: :unchanged}} =
               CMS.Interactions.upvote(article, user, Ecto.UUID.generate())

      assert [^first] = events(article)

      assert {:ok, %{reaction_outcome: :changed}} =
               CMS.Interactions.undo_upvote(article, user, Ecto.UUID.generate())

      assert [^first, last] = events(article)
      assert last.metric == :upvote_removed
      assert last.value == 1
      assert last.total_after == 0
      assert last.interaction_revision == first.interaction_revision + 1

      assert last.occurred_at ==
               Repo.one!(counter).interaction_snapshot_at
    end
  end

  test "a mirrored article has one counter across two bindings and can skip non-upvote revisions" do
    {community, article, _, user} = mock_article(:post)
    {:ok, destination} = mock_community(user)
    {:ok, other} = db_insert(:user)
    original = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    {:ok, mirror} =
      Repo.transact(fn -> BindingPersist.mirror(Repo.get!(Article, article.id), destination) end)

    assert {:ok, _} = CMS.Interactions.upvote(article, user, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.emotion(article, :beer, other, Ecto.UUID.generate())

    assert {:ok, _} =
             CMS.Interactions.upvote(
               Map.put(article, :community, destination),
               other,
               Ecto.UUID.generate()
             )

    assert [a, b] = events(article)
    assert {a.community_id, a.binding_id, a.total_after} == {community.id, original.id, 1}
    assert {b.community_id, b.binding_id, b.total_after} == {destination.id, mirror.id, 2}
    assert b.interaction_revision == a.interaction_revision + 2
  end

  test "rolling back the writing transaction removes the reaction, counter change and metric" do
    {_, article, _, user} = mock_article(:post)

    snapshots = from(row in ArticleHourlySnapshot, where: row.article_id == ^article.id)

    assert {:error, :cancelled} =
             Repo.transact(fn ->
               assert {:ok, _} = CMS.Interactions.upvote(article, user, Ecto.UUID.generate())
               assert [%{total_after: 1} = event] = events(article)

               assert {:ok, :pass} =
                        Analysis.MetricEvent.append_article_action(
                          article,
                          event.operation_id,
                          event.metric,
                          occurred_at: event.occurred_at,
                          total_after: event.total_after,
                          interaction_revision: event.interaction_revision
                        )

               assert [_one_event] = events(article)
               refute Repo.exists?(snapshots)
               {:error, :cancelled}
             end)

    assert events(article) == []
    refute Repo.exists?(snapshots)
    refute Repo.exists?(from(row in ArticleUpvote, where: row.article_id == ^article.id))

    refute Repo.exists?(
             from(row in PostReactionInfo,
               where: row.article_id == ^article.id and row.upvotes_count > 0
             )
           )
  end

  test "a hot article backlog affects only its own hours until the batch is acknowledged" do
    {community, hot, _, author} = mock_article(:post)

    cold =
      for _ <- 1..8 do
        {_, article, _, _} = mock_article(:post, community, author)
        article
      end

    articles = [hot | cold]
    ids = Enum.map(articles, & &1.id)
    now = DateTime.utc_now(:second)
    this_hour = %{now | minute: 0, second: 0}
    start = DateTime.add(this_hour, -4, :hour)
    traffic = DateTime.add(start, 1, :hour)
    range = [from: start, to: DateTime.add(start, 3, :hour), metrics: [:upvotes_at_end]]
    Repo.update_all(from(a in Article, where: a.id in ^ids), set: [inserted_at: start])

    for article <- cold do
      assert {:ok, _} = CMS.Interactions.upvote(article, author, Ecto.UUID.generate())
    end

    replay_in_hour(cold, start)
    assert {:ok, 8} = Analysis.Aggregator.run(8)
    voters = for _ <- 1..8, do: elem(db_insert(:user), 1)

    for voter <- voters,
        do: assert({:ok, _} = CMS.Interactions.upvote(hot, voter, Ecto.UUID.generate()))

    replay_in_hour([hot], traffic)

    refute Repo.exists?(from(s in ArticleHourlySnapshot, where: s.article_id == ^hot.id))

    assert Repo.aggregate(
             from(e in MetricEvent, where: e.article_id == ^hot.id and is_nil(e.aggregated_at)),
             :count
           ) == 8

    assert curve(hot, author, range) == [complete: 0, partial: nil, partial: nil]

    for article <- cold do
      assert curve(article, author, range) == [complete: 1, complete: 1, complete: 1]
    end

    assert {:ok, 8} = Analysis.Aggregator.run(8)
    assert curve(hot, author, range) == [complete: 0, complete: 8, complete: 8]

    for article <- articles do
      actual =
        Repo.one!(
          from(r in PostReactionInfo, where: r.article_id == ^article.id, select: r.upvotes_count)
        )

      assert {:complete, ^actual} = List.last(curve(article, author, range))
    end
  end

  # Replay the real command payloads in a closed UTC hour. Only fixture timestamps
  # change; operation identities, bindings, counts and revisions come from the writers.
  defp replay_in_hour(articles, bucket) do
    ids = Enum.map(articles, & &1.id)
    query = from(e in MetricEvent, where: e.article_id in ^ids and not is_nil(e.total_after))
    payloads = Repo.all(from(e in query, order_by: e.interaction_revision))
    Repo.delete_all(query)
    Repo.delete_all(from(s in ArticleHourlySnapshot, where: s.article_id in ^ids))

    # Give this fixture the first batch without consuming pending rows from other runs.
    oldest =
      Repo.one(from(e in MetricEvent, where: is_nil(e.aggregated_at), select: min(e.inserted_at))) ||
        bucket

    inserted_at = DateTime.add(oldest, -1, :second)

    for e <- payloads do
      attrs =
        Map.take(e, [
          :operation_id,
          :article_id,
          :article_type,
          :community_id,
          :binding_id,
          :metric,
          :interaction_revision,
          :total_after,
          :value
        ])

      assert {:ok, :pass} =
               Analysis.MetricEvent.append(
                 Map.merge(attrs, %{occurred_at: bucket, inserted_at: inserted_at})
               )
    end
  end

  defp curve(article, author, range) do
    assert {:ok, result} = Analysis.ArticleInsights.trend(article, author, range)

    Enum.map(result.items, fn %{metrics: %{upvotes_at_end: point}} ->
      {point.status, point.value}
    end)
  end

  @tag :independent_connections
  test "simultaneous voters on separate connections receive distinct, ordered counter versions" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, author} = mock_article(:post)
      {:ok, second} = db_insert(:user)
      caller = self()

      try do
        tasks =
          for voter <- [author, second] do
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                send(caller, {:ready, self()})

                receive do
                  :vote -> CMS.Interactions.upvote(article, voter, Ecto.UUID.generate())
                after
                  5_000 -> flunk("voter did not receive release")
                end
              end)
            end)
          end

        for %{pid: pid} <- tasks, do: assert_receive({:ready, ^pid}, 5_000)
        for task <- tasks, do: send(task.pid, :vote)
        for task <- tasks, do: assert({:ok, _} = Task.await(task, 10_000))

        assert [first, second] = events(article)
        assert [first.total_after, second.total_after] == [1, 2]
        assert second.interaction_revision == first.interaction_revision + 1
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  defp events(article) do
    Repo.all(
      from(e in MetricEvent,
        where: e.article_id == ^article.id and e.metric in [:upvote_added, :upvote_removed],
        order_by: e.interaction_revision
      )
    )
  end
end
