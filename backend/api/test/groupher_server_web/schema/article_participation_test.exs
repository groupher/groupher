defmodule GroupherServer.TestWeb.Schema.ArticleParticipationTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Analysis
  alias CMS.Articles.BindingPersist
  alias CMS.Articles.CoAuthors.Commands.{CreateRequest, DecideRequest}
  alias CMS.Model.CommentLifecycle
  alias CMS.Interactions.Model.InteractionEvent
  alias GroupherServerWeb.Schema
  alias Test.PassportFixture

  @editing %{"article.read_draft" => true, "article.update" => true}
  @stats Map.put(@editing, "article.insights.delegated_read", true)
  @list Map.put(@stats, "article.insights.participants.read", true)

  @counts """
  query Counts($article: ArticlePathInput!, $scope: ArticleParticipationScope!, $from: DateTime!, $to: DateTime!) {
    articleParticipation(article: $article, scope: $scope, from: $from, to: $to) { total upvote emotion comment emotions }
  }
  """
  @members """
  query Members($article: ArticlePathInput!, $scope: ArticleParticipationScope!, $from: DateTime!, $to: DateTime!,
                $method: ArticleInteractionKind, $emotion: ArticleEmotion, $pagi: PagiInput) {
    articleInteractionMembers(article: $article, scope: $scope, from: $from, to: $to, method: $method, emotion: $emotion, pagi: $pagi) {
      totalCount historicalCount entries { login } pageInfo { ... on CursorPageInfo { endCursor } }
    }
  }
  """
  @trend """
  query Trend($article: ArticlePathInput!, $interval: ArticleInsightsInterval!, $from: DateTime!, $to: DateTime!, $metrics: [ArticleInsightsMetric!]!, $emotion: ArticleEmotion) {
    articleInsights(article: $article, interval: $interval, from: $from, to: $to, metrics: $metrics, emotion: $emotion) {
      interval items { bucketStartedAt bucketEndedAt metrics }
    }
  }
  """
  @public """
  query Public($community: String!, $thread: Thread!, $innerId: ID!) {
    articleStats(community: $community, thread: $thread, innerIds: [$innerId]) { participation { count coverageFrom } }
  }
  """
  @update """
  mutation Grant($article: ID!, $member: ID!, $revision: Int!, $permissions: Json!, $command: ID!) {
    updateArticleCoAuthorPermissions(articleId: $article, memberId: $member, revision: $revision,
      permissions: $permissions, commandId: $command) { memberId revision }
  }
  """

  setup do
    {a, post, _, owner} = mock_article(:post)
    {:ok, b} = mock_community(owner)
    # The publication fixture temporarily gives the publisher global moderation access.
    root = Repo.get_by!(GroupherServer.Passport.Model.GlobalPassport, user_id: owner.id)
    root |> Ecto.Changeset.change(is_root: false) |> Repo.update!()
    assert {:ok, false} = GroupherServer.Passport.system_root?(owner.id)
    {:ok, lin} = db_insert(:user)
    {:ok, chen} = db_insert(:user)
    {:ok, zhou} = db_insert(:user)
    article = Repo.get!(Article, post.id) |> Repo.preload(:author)

    {:ok, mirror} =
      Repo.transact(fn -> BindingPersist.mirror(article, b, Ecto.UUID.generate()) end)

    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: a.id)
    b_post = Map.put(post, :community, b)
    activity_start = hour_start(DateTime.utc_now(:second))
    assert {:ok, _} = CMS.Interactions.upvote(post, lin, uuid())

    assert {:ok, comment} =
             CMS.Comments.create_comment(b, :post, mirror.inner_id, mock_comment(), lin, uuid())

    {:ok,
     %{
       activity_start: activity_start,
       a: a,
       a_path: article_path(a, binding),
       b_path: article_path(b, mirror),
       post: post,
       b_post: b_post,
       owner: owner,
       lin: lin,
       chen: chen,
       zhou: zhou,
       comment: comment,
       article: article
     }}
  end

  test "reader sees the covered cumulative count and a community admin reads only A's breakdown",
       f do
    three_people(f)
    {:ok, admin} = db_insert(:user)

    assert {:ok, _} =
             PassportFixture.grant_community(admin, f.a.slug, %{"article.insights.read" => true})

    for path <- [f.a_path, f.b_path] do
      assert %{
               data: %{
                 "articleStats" => [
                   %{"participation" => %{"count" => 3, "coverageFrom" => coverage}}
                 ]
               }
             } =
               run(@public, nil, path)

      assert {:ok, _, 0} = DateTime.from_iso8601(coverage)

      for scope <- ["ARTICLE", "BINDING"] do
        denied(@members, admin, window(path, scope))
        denied(@counts, f.lin, window(path, scope))
      end
    end

    assert %{"total" => 2, "upvote" => 1, "comment" => 0, "emotions" => %{"heart" => 2}} =
             counts(admin, f.a_path, "BINDING")

    assert %{"total" => 3, "emotion" => 3, "comment" => 1} = counts(f.owner, f.a_path, "ARTICLE")
    assert %{"total" => 2, "comment" => 1} = counts(f.owner, f.b_path, "BINDING")
    denied(@counts, admin, window(f.b_path, "BINDING"))
    denied(@counts, admin, window(f.a_path, "ARTICLE"))
  end

  test "grants, revocation and stale cursors apply to the same co-editor", f do
    three_people(f)
    # 查询和游标共用实际写入区间，避免权限变更期间跨整点切换窗口。
    finish = DateTime.utc_now(:second) |> hour_start() |> DateTime.add(1, :hour)
    activity = fn path, scope -> window(path, scope, f.activity_start, finish) end

    {:ok, editor} = db_insert(:user)
    {:ok, request} = CreateRequest.execute(f.article, editor, :invite, @editing, f.owner, uuid())

    {:ok, {_, member}} =
      DecideRequest.execute(
        f.article,
        request.id,
        request.revision,
        :accept,
        @editing,
        editor,
        uuid()
      )

    assert %{errors: [%{extensions: %{code: 4359}}]} =
             grant(
               f,
               member.id,
               member.revision,
               Map.put(@editing, "article.insights.participants.read", true)
             )

    denied(@counts, editor, activity.(f.a_path, "ARTICLE"))

    assert %{data: %{"updateArticleCoAuthorPermissions" => first}} =
             grant(f, member.id, member.revision, @stats)

    assert %{"total" => 3} = counts(editor, activity.(f.a_path, "ARTICLE"))

    heart =
      Map.merge(activity.(f.a_path, "ARTICLE"), %{
        "method" => "EMOTION",
        "emotion" => "HEART",
        "pagi" => %{"cursor" => %{"first" => 1}}
      })

    denied(@members, editor, heart)

    assert %{data: %{"updateArticleCoAuthorPermissions" => second}} =
             grant(f, member.id, first["revision"], @list)

    assert %{"totalCount" => 2, "entries" => [_], "pageInfo" => %{"endCursor" => cursor}} =
             members(editor, heart)

    assert is_binary(cursor)
    assert %{"totalCount" => 2} = members(editor, activity.(f.b_path, "BINDING"))
    {another, other, _, _} = mock_article(:post)
    other_binding = Repo.get_by!(ArticleBinding, article_id: other.id, community_id: another.id)
    denied(@members, editor, activity.(article_path(another, other_binding), "ARTICLE"))

    assert %{errors: [%{extensions: %{code: 4359}}]} =
             grant(
               f,
               member.id,
               second["revision"],
               Map.delete(@list, "article.insights.delegated_read")
             )

    assert %{"totalCount" => 2} = members(editor, heart)

    assert %{data: %{"updateArticleCoAuthorPermissions" => _}} =
             grant(f, member.id, second["revision"], @stats)

    for {path, scope} <- [{f.a_path, "ARTICLE"}, {f.a_path, "BINDING"}, {f.b_path, "BINDING"}] do
      denied(
        @members,
        editor,
        Map.put(activity.(path, scope), "pagi", %{"cursor" => %{"first" => 1, "after" => cursor}})
      )

      assert %{"total" => total} = counts(editor, activity.(path, scope))
      assert total > 0
    end

    assert %{errors: [%{extensions: %{code: 4360}}]} =
             grant(f, member.id, second["revision"], @list)
  end

  test "withdrawn emotions and moderated comments keep their historical contribution", f do
    three_people(f)
    assert {:ok, _} = CMS.Interactions.undo_emotion(f.post, :heart, f.chen, uuid())
    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: f.comment.id)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(lifecycle, %{
                 operation_ref: uuid(),
                 scope_key: "platform",
                 type: :manual_hold,
                 source_ref: "participation-#{f.comment.id}",
                 source: :human,
                 applied_at: DateTime.utc_now(:second)
               })
             end)

    publish_history!(f)

    assert %{"totalCount" => 1, "historicalCount" => 2, "entries" => [%{"login" => login}]} =
             members(
               f.owner,
               Map.merge(window(f.a_path, "ARTICLE"), %{
                 "method" => "EMOTION",
                 "emotion" => "HEART"
               })
             )

    assert login == f.lin.login

    assert %{"totalCount" => 0, "historicalCount" => 1, "entries" => []} =
             members(f.owner, Map.put(window(f.b_path, "BINDING"), "method", "COMMENT"))

    assert %{"total" => 3} = counts(f.owner, f.a_path, "ARTICLE")
  end

  test "detaching a single account preserves one person in A, B and the article", f do
    publish_history!(f)
    assert {:ok, :pass} = Accounts.retire_interaction_identity(f.lin.id)
    publish_history!(f)

    for {path, scope} <- [{f.a_path, "ARTICLE"}, {f.a_path, "BINDING"}, {f.b_path, "BINDING"}] do
      assert %{"total" => 1} = counts(f.owner, path, scope)

      assert %{"totalCount" => 0, "historicalCount" => 1, "entries" => []} =
               members(f.owner, window(path, scope))

      assert %{data: %{"articleStats" => [%{"participation" => %{"count" => 1}}]}} =
               run(@public, nil, path)
    end
  end

  test "calendar trends use exact boundaries and enforce range and per-emotion permissions", f do
    three_people(f)
    year = DateTime.utc_now().year - 1
    start = DateTime.new!(Date.new!(year, 1, 1), ~T[00:00:00])

    monthly = %{
      "article" => f.a_path,
      "interval" => "MONTH",
      "from" => DateTime.to_iso8601(start),
      "to" => DateTime.to_iso8601(DateTime.shift(start, year: 1)),
      "metrics" => ["COMMENT_CREATED"]
    }

    assert %{data: %{"articleInsights" => %{"items" => months}}} = run(@trend, f.owner, monthly)
    assert length(months) == 12
    assert List.first(months)["bucketStartedAt"] == monthly["from"]
    assert List.last(months)["bucketEndedAt"] == monthly["to"]

    hours = %{
      monthly
      | "interval" => "HOUR",
        "to" => DateTime.to_iso8601(DateTime.add(start, 720, :hour))
    }

    assert %{data: %{"articleInsights" => %{"items" => points}}} = run(@trend, f.owner, hours)
    assert length(points) == 720

    assert %{errors: [%{extensions: %{code: 6402}}]} =
             run(@trend, f.owner, %{
               hours
               | "to" => DateTime.to_iso8601(DateTime.add(start, 721, :hour))
             })

    # The calendar queries above can cross an hour boundary. Anchor the metrics
    # window to the two Facts created by this fixture and keep a future bucket.
    event_times =
      Repo.all(
        from(event in InteractionEvent,
          where:
            event.article_ref == ^f.article.id and event.type == :emotion and
              event.emotion == "heart" and event.action == :add and
              event.identity_ref in ^[f.lin.id, f.chen.id],
          select: event.occurred_at,
          order_by: [event.occurred_at, event.id]
        )
      )

    assert [first_event, _second_event] = event_times
    reaction_from = hour_start(first_event)
    reaction_to = DateTime.utc_now(:second) |> hour_start() |> DateTime.add(2, :hour)

    reactions =
      Map.merge(hours, %{
        "from" => DateTime.to_iso8601(reaction_from),
        "to" => DateTime.to_iso8601(reaction_to),
        "metrics" => ["EMOTION_AT_END", "EMOTION_ADDED"],
        "emotion" => "HEART"
      })

    {:ok, admin} = db_insert(:user)

    assert {:ok, _} =
             PassportFixture.grant_community(admin, f.a.slug, %{"article.insights.read" => true})

    denied(@trend, admin, reactions)
    assert %{data: %{"articleInsights" => %{"items" => rows}}} = run(@trend, f.owner, reactions)
    assert length(rows) == DateTime.diff(reaction_to, reaction_from, :hour)
    assert List.first(rows)["bucketStartedAt"] == reactions["from"]
    assert List.last(rows)["bucketEndedAt"] == reactions["to"]

    for row <- rows do
      {:ok, bucket_start, 0} = DateTime.from_iso8601(row["bucketStartedAt"])
      {:ok, bucket_end, 0} = DateTime.from_iso8601(row["bucketEndedAt"])

      expected =
        Enum.count(
          event_times,
          &(not DateTime.before?(&1, bucket_start) and DateTime.before?(&1, bucket_end))
        )

      metrics = row["metrics"] |> Jason.encode!() |> Jason.decode!()
      assert metrics["emotion_added"]["value"] == expected
    end

    last_metrics = List.last(rows)["metrics"] |> Jason.encode!() |> Jason.decode!()
    assert last_metrics["emotion_at_end"]["status"] == "partial"
    assert last_metrics["emotion_at_end"]["value"] == nil

    old = %{
      window(f.a_path, "ARTICLE")
      | "from" => DateTime.to_iso8601(DateTime.shift(start, year: -6))
    }

    assert %{errors: [%{extensions: %{code: 6401}}]} = run(@counts, f.owner, old)
  end

  test "period chart returns distinct people for each interval and for the window", f do
    three_people(f)

    query = """
    query Counts($article: ArticlePathInput!, $scope: ArticleParticipationScope!, $from: DateTime!, $to: DateTime!) {
      articleParticipation(article: $article, scope: $scope, from: $from, to: $to, interval: HOUR) {
        total items { total upvote comment emotion emotions bucketStartedAt bucketEndedAt }
      }
    }
    """

    vars = window(f.a_path, "ARTICLE")

    assert %{data: %{"articleParticipation" => %{"total" => 3, "items" => [point]}}} =
             run(query, f.owner, vars)

    assert point["bucketStartedAt"] == vars["from"]
    assert point["bucketEndedAt"] == vars["to"]
    assert %{"total" => 3, "upvote" => 1, "comment" => 1, "emotion" => 3} = point
  end

  defp three_people(f) do
    for user <- [f.lin, f.chen],
        do: assert({:ok, _} = CMS.Interactions.emotion(f.post, :heart, user, uuid()))

    assert {:ok, _} = CMS.Interactions.emotion(f.b_post, :beer, f.zhou, uuid())
    publish_history!(f)
  end

  defp publish_history!(f) do
    GroupherServer.Test.PostUpvoteFixture.project!(f.post)
    assert {:ok, _} = CMS.Interactions.Consumers.run(:analysis)
    assert {:ok, _, false} = Analysis.Aggregator.drain()
  end

  defp grant(f, member, revision, permissions) do
    run(@update, f.owner, %{
      "article" => f.article.id,
      "member" => member,
      "revision" => revision,
      "permissions" => Jason.encode!(permissions),
      "command" => uuid()
    })
  end

  defp denied(query, viewer, vars) do
    assert(%{data: nil, errors: [_ | _]} = run(query, viewer, vars))
  end

  defp counts(viewer, path, scope), do: counts(viewer, window(path, scope))

  defp counts(viewer, vars) do
    assert %{data: %{"articleParticipation" => counts}} = run(@counts, viewer, vars)

    counts |> Jason.encode!() |> Jason.decode!()
  end

  defp members(viewer, vars) do
    assert %{data: %{"articleInteractionMembers" => page}} = run(@members, viewer, vars)
    page
  end

  defp article_path(c, b) do
    %{"community" => c.slug, "thread" => "POST", "innerId" => to_string(b.inner_id)}
  end

  defp window(path, scope) do
    now = DateTime.utc_now(:second)
    start = hour_start(now)
    window(path, scope, start, DateTime.add(start, 1, :hour))
  end

  defp window(path, scope, start, finish) do
    %{
      "article" => path,
      "scope" => scope,
      "from" => DateTime.to_iso8601(start),
      "to" => DateTime.to_iso8601(finish)
    }
  end

  defp hour_start(now), do: DateTime.from_unix!(div(DateTime.to_unix(now), 3600) * 3600)

  defp run(query, user, vars) do
    context = if user, do: %{cur_user: user}, else: %{}
    assert {:ok, result} = Absinthe.run(query, Schema, variables: vars, context: context)
    result
  end

  defp uuid, do: Ecto.UUID.generate()
end
