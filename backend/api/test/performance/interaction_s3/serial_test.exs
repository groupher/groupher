Code.require_file("../support/sql_case.exs", __DIR__)
Code.require_file("../support/s3_revision.exs", __DIR__)

defmodule GroupherServer.Performance.InteractionS3SerialTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.{S3Revision, SqlCapture, SqlCase}

  @moduletag :performance
  @moduletag skip: System.get_env("INTERACTION_S3_SERIAL") != "1"
  @moduletag timeout: 900_000

  setup_all do
    revision = S3Revision.load!()
    IO.puts("Interaction S3 measurement revision #{revision.sha}")

    if path = System.get_env("INTERACTION_S3_REVISION_REPORT") do
      File.write!(path, Jason.encode!(revision, pretty: true) <> "\n")
    end

    :ok
  end

  for thread <- [:post, :blog, :changelog, :doc] do
    @tag article_thread: thread
    @thread thread
    test "#{thread} reaction, collection and receipt samples" do
      thread = @thread
      cold = String.to_integer(System.get_env("INTERACTION_S3_COLD", "50"))
      steady = String.to_integer(System.get_env("INTERACTION_S3_STEADY", "100"))

      for cycle <- 1..cold, do: article_cycle(fixture(thread), "cold", cycle)
      fixed = fixture(thread)
      for cycle <- 1..3, do: article_cycle(fixed, "warmup", cycle)
      for cycle <- 1..steady, do: article_cycle(fixed, "steady", cycle)
    end
  end

  test "comment commands at controlled comment populations" do
    samples =
      for size <- [1, 10, 50] do
        fixture = fixture(:post)

        comments =
          for _ <- 1..size do
            assert {:ok, comment} =
                     CMS.Comments.create_comment(
                       fixture.community,
                       :post,
                       article_inner_id(fixture.article, fixture.community),
                       mock_comment(),
                       fixture.author,
                       Ecto.UUID.generate()
                     )

            comment
          end

        path = comment_path(fixture.community, fixture.article, :post, hd(comments))

        for {operation, variables, expected} <- [
              {"UpvoteComment", %{comment: path}, true},
              {"UndoUpvoteComment", %{comment: path}, false},
              {"EmotionToComment", %{comment: path, emotion: "HEART"}, true},
              {"UndoEmotionToComment", %{comment: path, emotion: "HEART"}, false}
            ] do
          measure(fixture, operation, variables, expected, "comment", size)
        end
      end

    samples
    |> List.flatten()
    |> Enum.group_by(&{&1.operation, &1.stage})
    |> Enum.each(fn {_key, rows} ->
      sql_counts = Enum.map(rows, & &1.metrics["sql-count"])
      row_counts = Enum.map(rows, & &1.metrics["rows"])
      assert Enum.max(sql_counts) - Enum.min(sql_counts) <= 1
      assert Enum.max(row_counts) - Enum.min(row_counts) <= 1
    end)
  end

  defp fixture(thread) do
    {community, article, _, author} = mock_article(thread)
    assert {:ok, actor} = db_insert(:user)
    assert {:ok, folder} = Accounts.CollectFolders.create(%{title: "S3 folder"}, actor)

    %{
      community: community,
      article: article,
      author: author,
      conn: simu_conn(:user, actor),
      folder: folder,
      thread: thread,
      path: %{
        community: community.slug,
        thread: String.upcase(to_string(thread)),
        innerId: to_string(article_inner_id(article, community))
      }
    }
  end

  defp article_cycle(fixture, phase, cycle) do
    suffix = fixture.thread |> to_string() |> String.capitalize()
    vars = %{article: fixture.path}
    emotion = Map.put(vars, :emotion, "BEER")
    collect = Map.put(vars, :folderId, fixture.folder.id)

    operations = [
      {"Upvote" <> suffix, vars, true},
      {"UndoUpvote" <> suffix, vars, false},
      {"EmotionTo" <> suffix, emotion, true},
      {"UndoEmotionTo" <> suffix, emotion, false},
      {"AddToCollect", collect, true},
      {"RemoveFromCollect", collect, false}
    ]

    operations =
      if System.get_env("INTERACTION_S3_COLLECTION_ONLY") == "1" do
        Enum.filter(operations, fn {operation, _, _} ->
          operation in ["AddToCollect", "RemoveFromCollect"]
        end)
      else
        operations
      end

    for {operation, variables, expected} <- operations do
      measure(fixture, operation, variables, expected, phase, cycle)
    end
  end

  defp measure(fixture, operation, variables, expected, phase, cycle) do
    variables = Map.put(variables, :commandId, Ecto.UUID.generate())
    <<initial::binary-size(1), rest::binary>> = operation
    field = String.downcase(initial) <> rest

    rows =
      for stage <- ["first", "replay"] do
        {data, sample} = SqlCase.request(fixture.conn, operation, variables)
        assert sample.errorCodes == []
        result = Map.fetch!(data, field)
        assert is_map(result)
        assert_state(result, variables, operation, expected)

        assert sample.status == "collected"
        {before, transaction} = Enum.split_while(sample.queries, &(&1.verb != "BEGIN"))
        {inside, after_commit} = Enum.split_while(transaction, &(&1.verb != "COMMIT"))
        assert [_commit | after_commit] = after_commit

        if phase != "comment" and System.get_env("INTERACTION_S3_REVISION") != "baseline" do
          assert Enum.all?(after_commit, &(&1.previewRelations == []))
        end

        row = %{
          operation: operation,
          stage: stage,
          thread: fixture.thread,
          phase: phase,
          cycle: cycle,
          request_us: sample.elapsedUs,
          response_bytes: sample.responseBytes,
          document: sample.document,
          metrics: SqlCapture.counts(sample.queries),
          before_sql: SqlCapture.counts(before)["sql-count"],
          transaction_sql: SqlCapture.counts(inside)["sql-count"],
          transaction_control_sql: SqlCapture.counts(sample.queries)["transactions"],
          after_sql: SqlCapture.counts(after_commit)["sql-count"]
        }

        assert row.before_sql + row.transaction_sql + row.after_sql == row.metrics["sql-count"]

        detail_operation = System.get_env("INTERACTION_S3_QUERY_DETAIL")
        detail_stage = System.get_env("INTERACTION_S3_QUERY_DETAIL_STAGE", "replay")

        row =
          if detail_operation in [operation, "all"] and stage == detail_stage do
            Map.put(
              row,
              :queries,
              Enum.map(
                sample.queries,
                &Map.take(&1, [
                  :source,
                  :verb,
                  :fingerprint,
                  :origin,
                  :queryUs,
                  :queueUs,
                  :decodeUs,
                  :rows,
                  :normalizedSql
                ])
              )
            )
          else
            row
          end

        File.write!(System.fetch_env!("SCENARIO_SQL_REPORT"), Jason.encode!(row) <> "\n", [
          :append
        ])

        row
      end

    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
    rows
  end

  defp assert_state(result, %{comment: _}, operation, expected) do
    assert result["reactionOutcome"] == "CHANGED"

    if String.contains?(operation, "Upvote") do
      assert result["viewerHasUpvoted"] == expected
    else
      assert Enum.any?(result["emotions"], &(&1["type"] == "HEART" and &1["viewerHasReacted"])) ==
               expected
    end
  end

  defp assert_state(result, %{folderId: _}, _operation, expected) do
    assert result["interactionState"]["viewerHasCollected"] == expected
    assert result["folder"]["totalCount"] == if(expected, do: 1, else: 0)
  end

  defp assert_state(result, _variables, operation, expected) do
    assert result["reactionOutcome"] == "CHANGED"

    if String.contains?(operation, "Upvote") do
      assert result["interactionState"]["viewerHasUpvoted"] == expected
    else
      assert result["interactionState"]["viewerEmotion"] == "BEER" == expected
    end
  end
end
