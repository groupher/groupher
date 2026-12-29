defmodule GroupherServer.Test.Analysis.ArticleParticipationTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.Analysis
  alias Analysis.{Aggregator, Model, Participation}
  alias CMS.Model.{ArticleUpvote, ArticleUserEmotion}

  setup do
    {community, article, _, owner} = mock_article(:post)

    Repo.get_by!(GroupherServer.Passport.Model.GlobalPassport, user_id: owner.id)
    |> Repo.delete!()

    {:ok, actor} = db_insert(:user)
    {:ok, another} = db_insert(:user)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id)
    now = DateTime.utc_now(:second)
    hour = DateTime.from_unix!(div(DateTime.to_unix(now), 3600) * 3600)
    scope = %{from: hour, to: DateTime.add(hour, 1, :hour), pagi: %{cursor: %{first: 1}}}

    %{
      a: community,
      article: article,
      owner: owner,
      actor: actor,
      another: another,
      binding: binding,
      scope: scope
    }
  end

  test "distinct people, multiple emotions and repeated comments are counted independently of names",
       ctx do
    %{article: article, owner: owner, actor: actor, another: another, binding: a, scope: scope} =
      ctx

    {:ok, b} = mock_community(owner)

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.Articles.BindingPersist.mirror(article, b, Ecto.UUID.generate())
             end)

    b_binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: b.id)

    upvote =
      %ArticleUpvote{}
      |> ArticleUpvote.changeset(%{article_id: article.id, thread: :post, user_id: actor.id})
      |> Repo.insert!()

    first = emotion_fact(article, actor, owner, "heart")
    second = emotion_fact(article, another, owner, "heart")
    third = emotion_fact(article, actor, owner, "beer")

    assert {:ok, c1} =
             CMS.Comments.create_comment(
               b,
               :post,
               b_binding.inner_id,
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, c2} =
             CMS.Comments.create_comment(
               b,
               :post,
               b_binding.inner_id,
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} = Aggregator.run()

    synthesize(article, scope.from, [
      {a, actor, :upvote_added, upvote.id, nil},
      {a, actor, :emotion_added, first.id, "heart"},
      {a, another, :emotion_added, second.id, "heart"},
      {a, actor, :emotion_added, third.id, "beer"},
      {b_binding, actor, :comment_created, c1.id, nil},
      {b_binding, actor, :comment_created, c2.id, nil}
    ])

    assert {:ok,
            %{
              total: 2,
              upvote: 1,
              emotion: 2,
              comment: 1,
              emotions: %{"heart" => 2, "beer" => 1}
            }} = Participation.counts(article, scope)

    assert {:ok, %{total: 1, comment: 1, upvote: 0}} =
             Participation.counts(article, Map.put(scope, :binding_id, b_binding.id))

    relevant = Map.put(scope, :emotion, "heart")

    assert {:ok,
            %{
              historical_count: 2,
              total_count: 2,
              entries: [one],
              page_info: %{end_cursor: cursor, has_next_page: true}
            }} = Participation.members(article, owner, relevant)

    next = %{relevant | pagi: %{cursor: %{first: 1, after: cursor}}}

    assert {:ok, %{entries: [two], page_info: %{has_next_page: false}}} =
             Participation.members(article, owner, next)

    assert Enum.sort([one.login, two.login]) == Enum.sort([actor.login, another.login])
    assert {:error, _} = Participation.members(article, owner, Map.put(next, :emotion, "beer"))
    Repo.delete!(second)

    assert {:ok, %{historical_count: 2, total_count: 1, entries: [left]}} =
             Participation.members(article, owner, relevant)

    assert left.login == actor.login

    assert {:ok, %{total_count: 1, historical_count: 1}} =
             Participation.members(
               article,
               owner,
               Map.merge(scope, %{binding_id: b_binding.id, method: :comment})
             )

    # 评论模块依生命周期控制占位，历史参与仍然存在。
    Repo.update_all(from(l in CMS.Model.CommentLifecycle, where: l.comment_id in ^[c1.id, c2.id]),
      set: [state: :deleted, deleted_at: DateTime.utc_now(:second)]
    )

    assert {:ok, %{total_count: 0, historical_count: 1, entries: []}} =
             Participation.members(
               article,
               owner,
               Map.merge(scope, %{binding_id: b_binding.id, method: :comment})
             )
  end

  test "hourly and daily points deduplicate an account across methods and hours", ctx do
    %{article: article, actor: actor, another: another, binding: binding, scope: scope} = ctx
    day = Helper.Datetime.beginning_of_day(scope.from)
    next = DateTime.add(day, 1, :hour)
    synthesize(article, day, [{binding, actor, :upvote_added, 100, nil}])

    synthesize(article, next, [
      {binding, actor, :emotion_added, 101, "heart"},
      {binding, another, :emotion_added, 102, "heart"}
    ])

    assert {:ok, %{total: 2, items: [first, second, quiet]}} =
             Participation.counts(article, %{
               from: day,
               to: DateTime.add(day, 3, :hour),
               interval: :hour
             })

    assert %{total: 1, upvote: 1, bucket_started_at: ^day, bucket_ended_at: ^next} = first
    assert %{total: 2, emotion: 2, emotions: %{"heart" => 2}} = second
    assert %{total: 0, upvote: 0, emotion: 0} = quiet

    assert {:ok, %{items: [calendar_day]}} =
             Participation.counts(article, %{
               from: day,
               to: DateTime.add(day, 1, :day),
               interval: :day
             })

    assert %{total: 2, upvote: 1, emotion: 2, emotions: %{"heart" => 2}} = calendar_day
  end

  test "re-adding an upvote cannot disclose a withdrawn association in an older window", ctx do
    %{article: article, owner: owner, actor: actor, scope: scope} = ctx
    old = DateTime.add(scope.from, -1, :hour)
    old_scope = %{scope | from: old, to: scope.from}
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    event = Repo.get_by!(CMS.Interactions.Model.InteractionEvent, article_ref: article.id)

    Repo.update_all(from(e in CMS.Interactions.Model.InteractionEvent, where: e.id == ^event.id),
      set: [occurred_at: old]
    )

    assert {:ok, _} = CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)

    assert {:ok, %{historical_count: 1, total_count: 0, entries: []}} =
             Participation.members(article, owner, old_scope)

    assert {:ok, %{historical_count: 1, total_count: 1, entries: [visible]}} =
             Participation.members(article, owner, scope)

    assert visible.login == actor.login
  end

  test "detach before consumption keeps one cross-binding identity with no listing or raw identity link",
       ctx do
    %{article: article, owner: owner, actor: actor, scope: scope, binding: a} = ctx
    {:ok, b} = mock_community(owner)

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.Articles.BindingPersist.mirror(article, b, Ecto.UUID.generate())
             end)

    b_binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: b.id)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())

    assert {:ok, _} =
             CMS.Comments.create_comment(
               b,
               :post,
               b_binding.inner_id,
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, :pass} = Participation.detach_account(actor.id)
    assert {:ok, :pass} = Participation.detach_account(actor.id)
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)
    assert {:ok, _, _} = Aggregator.drain()
    id = article.id
    assert {:ok, %{^id => %{count: 1}}} = Participation.public_summaries([id])

    for binding_id <- [nil, a.id, b_binding.id] do
      range = Map.put(scope, :binding_id, binding_id)
      assert {:ok, %{total: 1}} = Participation.counts(article, range)

      assert {:ok, %{historical_count: 1, total_count: 0, entries: []}} =
               Participation.members(article, owner, range)
    end

    assert [%Model.ArticleParticipant{user_id: nil, listing_ref: nil}] =
             Repo.all(from(p in Model.ArticleParticipant, where: p.article_id == ^id))

    assert Enum.all?(
             Repo.all(
               from(e in Model.MetricEvent,
                 where: e.article_id == ^id and not is_nil(e.participant_key)
               )
             ),
             &(is_nil(&1.user_id) and is_nil(&1.fact_id))
           )
  end

  test "expired detail or incomplete old coverage cannot be reported as zero", ctx do
    %{article: article, actor: actor, binding: binding, scope: scope} = ctx
    old = Helper.Datetime.shift(scope.from, years: -6)
    synthesize(article, old, [{binding, actor, :upvote_added, 123, nil}])
    assert {:ok, :pass} = Participation.detach_account(actor.id)
    assert Participation.prune!(DateTime.utc_now(:second), 100) > 0

    assert {:error, :participation_outside_coverage} =
             Participation.counts(article, %{scope | from: old})

    id = article.id
    assert {:ok, %{^id => %{count: 1}}} = Participation.public_summaries([id])

    Repo.update_all(from(s in Model.ArticleParticipationSummary, where: s.article_id == ^id),
      set: [coverage_from: DateTime.add(article.inserted_at, 1, :second)]
    )

    assert {:error, :participation_outside_coverage} = Participation.counts(article, scope)
  end

  defp emotion_fact(article, user, owner, name) do
    %ArticleUserEmotion{}
    |> ArticleUserEmotion.changeset(%{
      article_id: article.id,
      user_id: user.id,
      received_user_id: owner.id,
      emotion: name
    })
    |> Repo.insert!()
  end

  defp synthesize(article, hour, rows) do
    events =
      for {binding, user, metric, fact_id, emotion} <- rows do
        assert {:ok, key} = Participation.participant_key(article.id, user.id)

        %Model.MetricEvent{
          article_id: article.id,
          binding_id: binding.id,
          user_id: user.id,
          participant_key: key,
          metric: metric,
          fact_id: fact_id,
          emotion: emotion,
          occurred_at: hour
        }
      end

    assert {:ok, :pass} = Repo.transact(fn -> Participation.aggregate!(events) end)
  end
end
