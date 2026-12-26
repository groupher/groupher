defmodule GroupherServer.Test.Analysis.CommentMetricIdentityTest do
  use GroupherServer.TestMate

  alias GroupherServer.Analysis
  alias Analysis.Model.{ArticleHourlyMetric, ArticleParticipationFact, MetricEvent}
  alias CMS.Model.{Article, ArticleBinding}
  alias CMS.Outbox.Event

  for variant <- [:create, :reply, :replay] do
    test "#{variant} aggregates one comment metric per committed operation across accounts" do
      {_, article, _, one} = mock_article(:post)
      {:ok, other} = db_insert(:user)
      command_id = Ecto.UUID.generate()
      body = mock_comment()
      assert {:ok, first} = CMS.Comments.create_comment(:post, article, body, one, command_id)

      result =
        case unquote(variant) do
          :create -> CMS.Comments.create_comment(:post, article, body, other, command_id)
          :reply -> CMS.Comments.reply_comment(first, body, other, command_id)
          :replay -> CMS.Comments.create_comment(:post, article, body, one, command_id)
        end

      assert {:ok, second} = result
      expected = if unquote(variant) == :replay, do: 1, else: 2
      expected_raw = if unquote(variant) == :reply, do: 1, else: 0
      assert Repo.aggregate(raw_comments(article.id), :count) == expected_raw

      intents = Repo.all(comment_intents(article.id))
      assert length(intents) == expected - expected_raw

      for event <- intents do
        comment = Repo.get!(Comment, event.data["comment_id"])
        assert event.data["actor_id"] == comment.author_id
        assert event.data["occurred_at"] == DateTime.to_iso8601(comment.inserted_at)
        assert event.operation_ref != command_id
        refute event.analysis_applied_at
      end

      assert {:ok, _, _} = Analysis.aggregator_drain()
      assert {:ok, _, _} = Analysis.aggregator_drain()

      assert Decimal.equal?(Repo.aggregate(hourly_comments(article.id), :sum, :value), expected)

      facts = Repo.all(from(f in ArticleParticipationFact, where: f.article_id == ^article.id))
      assert MapSet.new(facts, & &1.fact_id) == MapSet.new([first.id, second.id])
      assert length(facts) == expected
      assert Enum.all?(intents, &Repo.reload!(&1).analysis_applied_at)
    end
  end

  test "rolling back a Post comment also rolls back its Analysis input" do
    {_, article, _, actor} = mock_article(:post)

    assert {:error, :cancelled} =
             Repo.transact(fn ->
               assert {:ok, comment} =
                        CMS.Comments.create_comment(
                          :post,
                          article,
                          mock_comment(),
                          actor,
                          Ecto.UUID.generate()
                        )

               assert Repo.exists?(
                        from(e in comment_intents(article.id),
                          where: e.data["comment_id"] == ^comment.id
                        )
                      )

               refute Repo.exists?(raw_comments(article.id))
               {:error, :cancelled}
             end)

    refute Repo.exists?(comment_intents(article.id))
  end

  test "a delayed comment stays in its original hour and binding after the Post is unbound" do
    {community, article, _, actor} = mock_article(:post)
    {:ok, destination} = mock_community(actor)
    post = Repo.get!(Article, article.id)
    source = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: community.id)

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.Articles.BindingPersist.mirror(post, destination, Ecto.UUID.generate())
             end)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               :post,
               article,
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    intent = Repo.one!(comment_intents(post.id))
    assert intent.data["binding_id"] == source.id
    assert intent.data["occurred_at"] == DateTime.to_iso8601(comment.inserted_at)
    hour = DateTime.from_unix!(div(DateTime.to_unix(DateTime.utc_now()), 3600) * 3600 - 3600)
    occurred_at = DateTime.add(hour, 3599, :second)
    data = Map.put(intent.data, "occurred_at", DateTime.to_iso8601(occurred_at))
    Repo.update_all(from(e in Event, where: e.id == ^intent.id), set: [data: data])

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.Articles.BindingPersist.unmirror(post, community, Ecto.UUID.generate())
             end)

    refute Repo.get(ArticleBinding, source.id)

    assert {:ok, _, _} = Analysis.aggregator_drain()
    assert {:ok, _, _} = Analysis.aggregator_drain()
    assert Repo.reload!(intent).analysis_applied_at
    refute Repo.exists?(raw_comments(post.id))

    assert %ArticleHourlyMetric{
             binding_id: binding_id,
             community_id: id,
             bucket_started_at: ^hour,
             value: 1
           } =
             Repo.one!(hourly_comments(post.id))

    assert {binding_id, id} == {source.id, community.id}

    assert Repo.get_by!(ArticleParticipationFact, method: :comment, fact_id: comment.id).hour ==
             hour
  end

  defp comment_intents(article_id) do
    from(e in Event, where: e.event == "comment.post_created" and e.resource_id == ^article_id)
  end

  defp raw_comments(article_id) do
    from(e in MetricEvent, where: e.article_id == ^article_id and e.metric == :comment_created)
  end

  defp hourly_comments(article_id) do
    from(e in ArticleHourlyMetric,
      where: e.article_id == ^article_id and e.metric == :comment_created
    )
  end
end
