defmodule GroupherServer.Test.CMS.ReadPathSqlTest do
  @moduledoc "分别核对文章发布提及和浏览统计的实际 SQL。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo, RequestActor}
  alias CMS.Model.{Article, ArticlePublic, ArticleWorkingCopy}
  alias CMS.Model.Mentions.{Edge, Endpoint}
  alias CMS.ViewTracker.AnonymousSession
  alias GroupherServerWeb.Schema

  @track """
  mutation TrackReadSql($article: ArticlePathInput!) {
    trackArticleView(article: $article) {
      tracked
      articleStats { community thread innerId views viewsRevision snapshotAt }
      viewerState { community thread innerId viewerHasViewed }
    }
  }
  """

  test "GraphQL tracking reads identities and revalidates after the physical lock" do
    {community, article, _, _} = mock_article(:post)
    session = %AnonymousSession{id: Ecto.UUID.generate()}
    {:ok, classification} = RequestActor.classify(anonymous_session: session)

    variables = %{
      "article" => %{
        "community" => community.slug,
        "thread" => "POST",
        "innerId" => to_string(article_inner_id(article, community))
      }
    }

    run = fn ->
      Absinthe.run(@track, Schema,
        variables: variables,
        context: %{anonymous_session: session, request_actor: classification}
      )
    end

    {{:ok, response}, first} = capture(:track_first, run)
    refute Map.has_key?(response, :errors)
    assert response.data["trackArticleView"]["articleStats"]["views"] == 1
    {{:ok, response}, duplicate} = capture(:track_duplicate, run)
    refute Map.has_key?(response, :errors)
    assert response.data["trackArticleView"]["articleStats"]["views"] == 1

    for sample <- [first, duplicate] do
      queries = Enum.map(sample.queries, & &1.sql)

      refute Enum.any?(
               queries,
               &String.contains?(&1, [
                 ~s(."json"),
                 ~s(."html"),
                 ~s("community_tags"),
                 ~s("article_asset_refs"),
                 ~s("authors")
               ])
             )

      lock_index = Enum.find_index(queries, &String.contains?(&1, "FOR KEY SHARE"))

      scope_index =
        Enum.find_index(
          Enum.drop(queries, lock_index + 1),
          &(String.contains?(&1, "article_public_bodies") and
              String.contains?(&1, "article_review_blocks"))
        )

      assert is_integer(scope_index)

      dedupe_index =
        Enum.find_index(
          queries,
          &String.contains?(&1, ~s(INSERT INTO "cms"."article_view_dedupe_states"))
        )

      assert is_integer(dedupe_index)
      assert lock_index + 1 + scope_index < dedupe_index
      lock_sql = Enum.at(queries, lock_index)
      refute String.contains?(lock_sql, "author_id")
    end
  end

  test "Article publication captures the selected snapshot without a source public-path reload" do
    {community, target, _, actor} = mock_article(:blog)
    {_, view, _, _} = mock_article(:post, community, actor)
    article = Repo.get!(Article, view.id)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    head = Repo.get!(ArticlePublic, article.id)

    ast = [
      %{
        "type" => "p",
        "children" => [
          %{
            "type" => "a",
            "url" =>
              "https://groupher.com/#{community.slug}/blog/#{article_inner_id(target, community)}",
            "children" => [%{"text" => "Selected publication reference"}]
          }
        ]
      }
    ]

    {:ok, saved} =
      CMS.Articles.save_working_copy(
        article,
        community,
        work.id,
        %{body_bag: mock_body_bag(Jason.encode!(ast))},
        work.revision,
        actor,
        Ecto.UUID.generate()
      )

    source = %{working_copy_id: saved.id, revision: saved.revision}

    {{:ok, _}, sample} =
      capture(:publish_mentions, fn ->
        CMS.Articles.publish_article(
          article,
          community,
          source,
          head.snapshot_id,
          actor,
          Ecto.UUID.generate()
        )
      end)

    source_endpoint = Repo.get_by!(Endpoint, type: :post, article_id: article.id)
    target_endpoint = Repo.get_by!(Endpoint, type: :blog, article_id: target.id)

    assert Repo.get_by!(Edge,
             source_endpoint_id: source_endpoint.id,
             target_endpoint_id: target_endpoint.id
           ).occurrences_count == 1

    # 发布过程可读取目标与受锁保护的来源事实，但不能再走来源的发布详情加载。
    # 发布 owner 比较旧公开正文一次；提及捕获不另行加载来源详情。
    assert Enum.count(sample.queries, fn row ->
             row.source == "article_public_bodies" and String.starts_with?(row.sql, "SELECT")
           end) == 1

    refute Enum.any?(sample.queries, &(&1.source == "pinned_articles"))

    refute Enum.any?(
             sample.queries,
             &String.starts_with?(&1.sql, ~s(SELECT a0."comments_participants"))
           )

    assert Enum.any?(sample.queries, &String.contains?(&1.sql, "mention_current_edges"))
  end

  defp capture(name, run) do
    owner = self()
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        Repo.config()[:telemetry_prefix] ++ [:query],
        fn _, times, metadata, {owner, ref} ->
          if self() == owner or owner in Process.get(:"$callers", []) do
            row = %{
              source: metadata.source,
              sql: metadata.query,
              query_ms: milliseconds(times[:query_time]),
              queue_ms: milliseconds(times[:queue_time]),
              decode_ms: milliseconds(times[:decode_time])
            }

            send(owner, {ref, row})
          end
        end,
        {owner, ref}
      )

    try do
      {elapsed, result} = :timer.tc(run)
      rows = drain(ref, [])
      sample = %{sql_count: length(rows), elapsed_ms: elapsed / 1000, queries: rows}
      IO.puts("#{name}: #{sample.sql_count} SQL")

      if dir = System.get_env("FRONTDESK_SQL_EVIDENCE_DIR") do
        File.mkdir_p!(dir)
        File.write!(Path.join(dir, "#{name}.json"), Jason.encode!(sample, pretty: true))
      end

      {result, sample}
    after
      :telemetry.detach(ref)
    end
  end

  defp milliseconds(nil), do: 0
  defp milliseconds(value), do: System.convert_time_unit(value, :native, :microsecond) / 1000

  defp drain(ref, acc) do
    receive do
      {^ref, row} -> drain(ref, [row | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
