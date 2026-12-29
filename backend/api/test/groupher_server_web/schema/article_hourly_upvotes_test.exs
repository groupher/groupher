defmodule GroupherServer.TestWeb.Schema.ArticleHourlyUpvotesTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.Analysis
  alias Analysis.{Aggregator, MetricEvent}
  alias CMS.Interactions.Consumers.Analysis, as: Consumer
  alias CMS.Interactions.Model.InteractionEvent
  alias CMS.Outbox.InteractionDispatcher
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Articles.CoAuthors.Commands.{CreateRequest, DecideRequest}
  alias CMS.Model.ArticleCoAuthorEvent
  alias Test.PassportFixture
  alias GroupherServerWeb.Schema

  @editing %{"article.read_draft" => true, "article.update" => true}
  @statistics Map.put(@editing, "article.insights.delegated_read", true)
  @actions ["UPVOTE_ADDED", "UPVOTE_REMOVED"]
  @total ["UPVOTES_AT_END"]

  @trend """
  query Trend($article: ArticlePathInput!, $from: DateTime!, $to: DateTime!, $metrics: [ArticleInsightsMetric!]!) {
    articleInsights(article: $article, from: $from, to: $to, metrics: $metrics) {
      items { bucketStartedAt bucketEndedAt metrics }
    }
  }
  """

  @update """
  mutation UpdateGrants($article: ID!, $member: ID!, $revision: Int!, $permissions: Json!, $command: ID!) {
    updateArticleCoAuthorPermissions(articleId: $article, memberId: $member, revision: $revision,
      permissions: $permissions, commandId: $command) { memberId revision permissions }
  }
  """

  for thread <- [:post, :blog, :changelog, :doc] do
    test "#{thread} returns three closed UTC hours, including a quiet hour on its own" do
      thread = unquote(thread)
      {community, article, _, owner} = mock_article(thread)
      {from, to} = last_closed_hours(3)
      backdate_article(article, from)
      binding = binding(article, community)
      path = insights_path(binding, community)

      record(article, binding, :upvote_added, from, 720)
      record(article, binding, :upvote_added, from, 2280)
      record(article, binding, :upvote_removed, from, 3420)
      record(article, binding, :comment_created, from, 4200)
      record(article, binding, :upvote_removed, from, 8400)

      trend = variables(path, from, to, @total ++ @actions)
      assert Enum.all?(items(owner, trend), &(snapshot(&1) == {"partial", nil}))
      consume_history(article)
      [first, quiet, last] = items(owner, trend)

      assert Enum.map([first, quiet, last], &snapshot/1) ==
               [{"complete", 1}, {"complete", 1}, {"complete", 0}]

      assert Enum.map([first, quiet, last], &counts/1) == [{2, 1}, {0, 0}, {0, 1}]

      for {row, index} <- Enum.with_index([first, quiet, last]) do
        assert row["bucketStartedAt"] == DateTime.to_iso8601(DateTime.add(from, index, :hour))
        assert row["bucketEndedAt"] == DateTime.to_iso8601(DateTime.add(from, index + 1, :hour))
      end

      [quiet_only] =
        items(
          owner,
          variables(
            path,
            DateTime.add(from, 1, :hour),
            DateTime.add(from, 2, :hour),
            @total ++ @actions
          )
        )

      assert snapshot(quiet_only) == {"complete", 1}
      assert counts(quiet_only) == {0, 0}
      assert quiet_only["bucketEndedAt"] == quiet["bucketEndedAt"]
      assert {:ok, _, 0} = DateTime.from_iso8601(quiet_only["metrics"]["upvotes_at_end"]["as_of"])
    end
  end

  test "reader, article grant and A admin see only their authorized scopes after each permission change" do
    {a, article, _, owner} = mock_article(:post)
    {:ok, b} = mock_community(owner)

    for community <- [a, b] do
      assert {:ok, _} =
               PassportFixture.grant_community(owner, community.slug, %{
                 "article.mirror" => true,
                 "article.move" => true,
                 "article.unmirror" => true
               })
    end

    assert {:ok, _} = CMS.Articles.mirror(b, article.id, [], owner, a, Ecto.UUID.generate())
    {from, to} = last_closed_hours(1)
    backdate_article(article, from)
    binding_a = binding(article, a)
    binding_b = binding(article, b)
    a_path = insights_path(binding_a, a)
    b_path = insights_path(binding_b, b)
    record(article, binding_a, :upvote_added, from, -60)
    for n <- 1..3, do: record(article, binding_a, :upvote_added, from, n)
    record(article, binding_a, :upvote_removed, from, 4)
    for n <- 1..20, do: record(article, binding_b, :upvote_added, from, 4 + n)
    consume_history(article)

    a_counts = variables(a_path, from, to, @actions)
    b_counts = variables(b_path, from, to, @actions)
    history = variables(a_path, DateTime.add(from, -1, :hour), to, @total)
    {:ok, reader} = db_insert(:user)
    {:ok, editor} = db_insert(:user)
    member = invite(article, owner, editor, @editing)

    for actor <- [reader, editor],
        request <- [a_counts, b_counts, history] do
      denied(actor, request)
    end

    for community_path <- [a_path, b_path], do: assert_public_total(reader, community_path, 23)

    member = update_grants(article, member, owner, @statistics)

    for actor <- [owner, editor] do
      assert [a_row] = items(actor, a_counts)
      assert counts(a_row) == {3, 1}
      assert [b_row] = items(actor, b_counts)
      assert counts(b_row) == {20, 0}

      assert Enum.map(items(actor, history), &snapshot/1) == [
               {"complete", 1},
               {"complete", 23}
             ]
    end

    revoked = update_grants(article, member, owner, @editing)
    assert Enum.sort(revoked["permissions"]) == ["ARTICLE_READ_DRAFT", "ARTICLE_UPDATE"]
    for request <- [a_counts, b_counts, history], do: denied(editor, request)
    assert_public_total(editor, a_path, 23)

    assert Repo.get_by!(ArticleCoAuthorEvent, member_id: member["memberId"], type: :revoke).before_permissions ==
             @statistics

    dual_role = update_grants(article, revoked, owner, @statistics)

    assert {:ok, _} =
             PassportFixture.grant_community(editor, a.slug, %{"article.insights.read" => true})

    for request <- [a_counts, b_counts, history], do: assert(items(editor, request) != [])
    update_grants(article, dual_role, owner, @editing)
    assert [row] = items(editor, a_counts)
    assert counts(row) == {3, 1}
    denied(editor, b_counts)
    denied(editor, history)
    denied(editor, variables(a_path, from, to, @actions ++ @total))

    assert {:ok, _} = CMS.Articles.move(a, b, article.id, [], owner, Ecto.UUID.generate())
    denied(owner, history)
    denied(editor, b_counts)
    assert [merged] = items(owner, b_counts)
    assert counts(merged) == {23, 1}

    assert Enum.map(items(owner, Map.put(history, "article", b_path)), &snapshot/1) == [
             {"complete", 1},
             {"complete", 23}
           ]

    assert_public_total(reader, b_path, 23)
  end

  test "leaving and removal each invalidate an already successful article query" do
    {community, article, _, owner} = mock_article(:post)
    {from, to} = last_closed_hours(1)
    request = variables(insights_path(binding(article, community), community), from, to, @total)
    {:ok, editor} = db_insert(:user)

    leave = """
    mutation Leave($article: ID!, $revision: Int!, $command: ID!) {
      leaveArticleCoAuthors(articleId: $article, revision: $revision, commandId: $command) { memberId }
    }
    """

    member = invite(article, owner, editor, @statistics)
    assert [_] = items(editor, request)

    assert %{data: %{"leaveArticleCoAuthors" => %{"memberId" => id}}} =
             run(leave, editor, %{
               "article" => article.id,
               "revision" => member["revision"],
               "command" => Ecto.UUID.generate()
             })

    assert id == member["memberId"]
    denied(editor, request)

    remove = """
    mutation Remove($article: ID!, $member: ID!, $revision: Int!, $command: ID!) {
      removeArticleCoAuthor(articleId: $article, memberId: $member, revision: $revision, commandId: $command) { memberId }
    }
    """

    member = invite(article, owner, editor, @statistics)
    assert [_] = items(editor, request)

    assert %{data: %{"removeArticleCoAuthor" => %{"memberId" => id}}} =
             run(remove, owner, %{
               "article" => article.id,
               "member" => member["memberId"],
               "revision" => member["revision"],
               "command" => Ecto.UUID.generate()
             })

    assert id == member["memberId"]
    denied(editor, request)
  end

  defp update_grants(article, member, owner, permissions) do
    assert %{data: %{"updateArticleCoAuthorPermissions" => %{"revision" => revision} = updated}} =
             run(@update, owner, %{
               "article" => article.id,
               "member" => member["memberId"],
               "revision" => member["revision"],
               "command" => Ecto.UUID.generate(),
               "permissions" => Jason.encode!(permissions)
             })

    assert revision > member["revision"]
    updated
  end

  defp invite(public, owner, subject, permissions) do
    article = Repo.get!(Article, public.id) |> Repo.preload(:author)

    assert {:ok, request} =
             CreateRequest.execute(
               article,
               subject,
               :invite,
               permissions,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, {_, member}} =
             DecideRequest.execute(
               article,
               request.id,
               request.revision,
               :accept,
               permissions,
               subject,
               Ecto.UUID.generate()
             )

    %{"memberId" => member.id, "revision" => member.revision}
  end

  defp backdate_article(article, from) do
    Repo.update_all(from(a in Article, where: a.id == ^article.id),
      set: [inserted_at: DateTime.add(from, -1, :day)]
    )
  end

  defp assert_public_total(actor, path, value) do
    query = """
    query PublicStats($community: String!, $thread: Thread!, $id: ID!) {
      articleStats(community: $community, thread: $thread, innerIds: [$id]) { upvotesCount }
    }
    """

    assert %{data: %{"articleStats" => [%{"upvotesCount" => ^value}]}} =
             run(query, actor, %{
               "community" => path["community"],
               "thread" => path["thread"],
               "id" => path["innerId"]
             })
  end

  defp run(document, actor, variables) do
    assert {:ok, result} =
             Absinthe.run(document, Schema, variables: variables, context: %{cur_user: actor})

    result
  end

  defp items(actor, variables) do
    assert %{data: %{"articleInsights" => %{"items" => rows}}} = run(@trend, actor, variables)
    rows |> Jason.encode!() |> Jason.decode!()
  end

  defp denied(actor, request) do
    assert %{data: nil, errors: [%{path: ["articleInsights"], extensions: %{code: code}}]} =
             run(@trend, actor, request)

    assert code in [
             CMS.Articles.ErrorCat.article_not_found().code,
             CMS.Gate.ErrorCat.permission_denied().code
           ]
  end

  defp counts(%{"metrics" => metrics}) do
    {metrics["upvote_added"]["value"], metrics["upvote_removed"]["value"]}
  end

  defp snapshot(%{"metrics" => %{"upvotes_at_end" => snapshot}}) do
    {snapshot["status"], snapshot["value"]}
  end

  defp last_closed_hours(hours) do
    now = DateTime.utc_now(:second)
    to = DateTime.from_unix!(div(DateTime.to_unix(now), 3600) * 3600)
    {DateTime.add(to, -hours, :hour), to}
  end

  defp variables(path, from, to, metrics) do
    %{
      "article" => path,
      "from" => DateTime.to_iso8601(from),
      "to" => DateTime.to_iso8601(to),
      "metrics" => metrics
    }
  end

  defp insights_path(binding, community) do
    %{
      "community" => community.slug,
      "thread" => binding.thread |> Atom.to_string() |> String.upcase(),
      "innerId" => to_string(binding.inner_id)
    }
  end

  defp binding(article, community) do
    Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
  end

  defp record(article, binding, :comment_created, from, seconds) do
    assert {:ok, :pass} =
             MetricEvent.append_article_action(article, Ecto.UUID.generate(), :comment_created,
               binding_id: binding.id,
               community_id: binding.community_id,
               occurred_at: DateTime.add(from, seconds, :second)
             )
  end

  defp record(article, binding, metric, from, seconds) do
    community = Repo.get!(CMS.Model.Community, binding.community_id)
    target = Map.put(article, :community, community)
    key = {__MODULE__, article.id, binding.id}
    actors = Process.get(key, [])
    command = Ecto.UUID.generate()

    actor =
      case metric do
        :upvote_added ->
          {:ok, actor} = db_insert(:user)
          Process.put(key, [actor | actors])
          assert {:ok, _} = CMS.Interactions.upvote(target, actor, command)
          actor

        :upvote_removed ->
          [actor | remaining] = actors
          Process.put(key, remaining)
          assert {:ok, _} = CMS.Interactions.undo_upvote(target, actor, command)
          actor
      end

    receipt =
      Repo.get_by!(CMS.Model.CommandReceipt,
        command_id: command,
        initiator_key: to_string(actor.id)
      )

    Repo.update_all(from(e in InteractionEvent, where: e.operation_ref == ^receipt.operation_ref),
      set: [occurred_at: DateTime.add(from, seconds, :second)]
    )
  end

  defp consume_history(article) do
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Consumer.run()
    assert {:ok, _} = AsyncStats.publish([article.id])
    assert {:ok, _, _} = Aggregator.drain()
  end
end
