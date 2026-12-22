Code.require_file("../support/sql_case.exs", __DIR__)
Code.require_file("../support/s1_revision.exs", __DIR__)

defmodule GroupherServer.Performance.S1SerialTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Performance
  alias Performance.{SqlCapture, SqlCase, S1Revision}
  @moduletag :performance
  @moduletag skip: System.get_env("INTERACTION_S1_SERIAL") != "1"
  @moduletag timeout: 300_000

  test "同口径独立串行 Post 完整选集采样" do
    revision = S1Revision.load!()
    samples = String.to_integer(System.get_env("INTERACTION_S1_SERIES", "40"))
    cold_samples = String.to_integer(System.get_env("INTERACTION_S1_COLD_SERIES", "20"))

    for cycle <- 1..cold_samples do
      cycle(fixture(), revision, "cold", cycle)
    end

    steady = fixture()
    for cycle <- 1..3, do: cycle(steady, revision, "warmup", cycle)
    for cycle <- 1..samples, do: cycle(steady, revision, "steady", cycle)
  end

  defp fixture do
    {community, post, _, user} = mock_article(:post)
    conn = simu_conn(:user, user)

    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(post, community))
    }

    {conn, path}
  end

  defp cycle({conn, path}, revision, phase, cycle) do
    for {operation, field, voted} <- [
          {"UpvotePost", "upvotePost", true},
          {"UndoUpvotePost", "undoUpvotePost", false}
        ] do
      variables = %{article: path, commandId: Ecto.UUID.generate()}

      for stage <- ["first", "replay"] do
        {data, sample} = SqlCase.request(conn, operation, variables)
        assert sample.status == "collected"
        assert data[field]["reactionOutcome"] == "CHANGED"
        assert data[field]["interactionState"]["viewerHasUpvoted"] == voted

        begin = Enum.find(sample.queries, &(&1.verb == "BEGIN"))
        commit = Enum.find(sample.queries, &(&1.verb == "COMMIT"))
        assert begin && commit

        row = %{
          revision: revision,
          phase: phase,
          cycle: cycle,
          operation: operation,
          stage: stage,
          request_us: sample.elapsedUs,
          response_bytes: sample.responseBytes,
          transaction_us:
            System.convert_time_unit(
              commit.completedNative - begin.completedNative,
              :native,
              :microsecond
            ),
          metrics: SqlCapture.counts(sample.queries),
          document: sample.document,
          fields: sample.fields,
          post_commit_queries:
            sample.queries
            |> Enum.drop_while(&(&1.verb != "COMMIT"))
            |> Enum.drop(1)
            |> Enum.map(
              &Map.take(&1, [:source, :verb, :fingerprint, :queryUs, :queueUs, :decodeUs])
            )
        }

        File.write!(
          System.fetch_env!("INTERACTION_S1_SERIAL_REPORT"),
          Jason.encode!(row) <> "\n",
          [:append]
        )
      end

      assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
      assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
      assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
    end
  end
end
