Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.PostVotesTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Performance
  alias Performance.SqlCase
  @moduletag :performance

  @tag scenario_case: "post.upvote/first"
  test "adds a vote and verifies the public count" do
    fixture = fixture()
    measure(fixture, "UpvotePost", "upvotePost", "post.upvote/first", 1)
  end

  @tag scenario_case: "post.upvote/replay"
  test "replays a confirmed upvote with the same ID" do
    fixture = fixture()
    issue(fixture, "UpvotePost", "upvotePost")
    measure(fixture, "UpvotePost", "upvotePost", "post.upvote/replay", 1)
  end

  @tag scenario_case: "post.undo-upvote/first"
  test "withdraws a vote and verifies the public count" do
    measure(with_vote(), "UndoUpvotePost", "undoUpvotePost", "post.undo-upvote/first", 0)
  end

  @tag scenario_case: "post.undo-upvote/replay"
  test "replays a confirmed withdrawal with the same ID" do
    fixture = with_vote()
    issue(fixture, "UndoUpvotePost", "undoUpvotePost")
    measure(fixture, "UndoUpvotePost", "undoUpvotePost", "post.undo-upvote/replay", 0)
  end

  @tag scenario_case: "post.upvote/stable"
  test "adds a vote after an earlier published vote and withdrawal" do
    fixture = with_vote()
    issue(fixture, "UndoUpvotePost", "undoUpvotePost")
    publish()
    measure(renew_command(fixture), "UpvotePost", "upvotePost", "post.upvote/stable", 1)
  end

  @tag scenario_case: "post.upvote/duplicate"
  test "reports unchanged for a new command on an existing vote" do
    measure(with_vote(), "UpvotePost", "upvotePost", "post.upvote/duplicate", 1, "UNCHANGED")
  end

  @tag scenario_case: "post.undo-upvote/duplicate"
  test "reports unchanged for a new command after withdrawal" do
    fixture = with_vote()
    issue(fixture, "UndoUpvotePost", "undoUpvotePost")
    publish()

    measure(
      renew_command(fixture),
      "UndoUpvotePost",
      "undoUpvotePost",
      "post.undo-upvote/duplicate",
      0,
      "UNCHANGED"
    )
  end

  @tag scenario_case: "post.upvote/interleaved-replay"
  test "replays the original outcome with current withdrawn state" do
    fixture = fixture()
    issue(fixture, "UpvotePost", "upvotePost")
    issue(renew_command(fixture), "UndoUpvotePost", "undoUpvotePost")
    measure(fixture, "UpvotePost", "upvotePost", "post.upvote/interleaved-replay", 0)
  end

  @tag scenario_case: "post.upvote/recovery"
  test "recovers a committed command after result assembly fails" do
    fixture = fixture()

    {:ok, article} =
      CMS.Interactions.upvote(fixture.post, fixture.user, fixture.variables.commandId)

    stats = Repo.get_by!(CMS.Model.ArticleStats, article_id: fixture.post.id, thread: :post)
    Repo.delete!(stats)
    assert {:error, _} = CMS.Interactions.CommandResult.build({:ok, article}, fixture.user)
    Repo.insert!(stats)

    measure(fixture, "UpvotePost", "upvotePost", "post.upvote/recovery", 1)
  end

  test "upvote recovers the committed command after the private snapshot fails" do
    fixture = with_vote()
    issue(fixture, "UndoUpvotePost", "undoUpvotePost")
    publish()
    fixture = renew_command(fixture)
    command_id = fixture.variables.commandId

    fence =
      Repo.get_by!(CMS.Interactions.Model.StatsPublicationFence,
        target_ref: fixture.post.id,
        type: "upvote",
        emotion: "fixed"
      )

    owner = self()
    marker = make_ref()
    Process.put(marker, :armed)

    :ok =
      :telemetry.attach(
        marker,
        [:groupher_server, :repo, :query],
        fn _, _, meta, _ ->
          if self() == owner do
            case Process.get(marker) do
              :armed ->
                if meta.source == "article_bindings" and
                     String.contains?(meta.query, "interaction_reaction_stats") do
                  Process.put(marker, :injecting)

                  Repo.update_all(
                    from(f in CMS.Interactions.Model.StatsPublicationFence,
                      where: f.id == ^fence.id
                    ),
                    set: [repair_required: true]
                  )

                  Process.put(marker, :injected)
                end

              :injected ->
                if meta.source == "articles" and
                     String.contains?(meta.query, "interaction_publication_fences") do
                  Process.put(marker, :private_query)
                end

              _ ->
                :ok
            end
          end
        end,
        nil
      )

    try do
      assert {:error, reason} =
               CMS.Interactions.upvote_result(fixture.post, fixture.user, command_id)

      assert reason == CMS.Interactions.ErrorCat.projection_not_updated()
      assert Process.get(marker) == :private_query
    after
      :telemetry.detach(marker)
      Process.delete(marker)

      Repo.update_all(
        from(f in CMS.Interactions.Model.StatsPublicationFence, where: f.id == ^fence.id),
        set: [repair_required: false]
      )
    end

    receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command_id)

    event_query =
      from(e in CMS.Interactions.Model.InteractionEvent,
        where: e.operation_ref == ^receipt.operation_ref
      )

    assert Repo.aggregate(event_query, :count) == 1

    fact_query =
      from(f in CMS.Model.ArticleUpvote,
        where: f.article_id == ^fixture.post.id and f.user_id == ^fixture.user.id
      )

    fact = Repo.one!(fact_query)

    assert {:ok, result} =
             CMS.Interactions.upvote_result(fixture.post, fixture.user, command_id)

    assert result.reaction_outcome == :changed
    assert result.article_stats.upvotes_count == 0
    assert result.article_stats.interaction_revision == fence.latest_revision
    assert Repo.one!(fact_query) == fact
    refute result.interaction_state.published_viewer_has_upvoted
    assert result.interaction_state.viewer_has_upvoted
    assert result.interaction_state.interaction_revision == fence.latest_revision

    assert Repo.get_by!(CMS.Model.CommandReceipt, command_id: command_id).operation_ref ==
             receipt.operation_ref

    assert Repo.aggregate(event_query, :count) == 1

    publish()

    assert {:ok, published} =
             CMS.Interactions.upvote_result(fixture.post, fixture.user, command_id)

    assert published.reaction_outcome == :changed
    assert published.article_stats.upvotes_count == 1

    assert published.article_stats.interaction_revision ==
             published.interaction_state.interaction_revision

    assert Repo.one!(fact_query) == fact
    assert published.interaction_state.published_viewer_has_upvoted
    assert published.interaction_state.viewer_has_upvoted

    assert published.interaction_state.interaction_revision >
             result.interaction_state.interaction_revision

    assert Repo.aggregate(event_query, :count) == 1

    assert {:ok, _} =
             CMS.Interactions.undo_upvote_result(fixture.post, fixture.user, Ecto.UUID.generate())

    assert {:ok, historical} =
             CMS.Interactions.upvote_result(fixture.post, fixture.user, command_id)

    assert historical.reaction_outcome == :changed
    assert historical.article_stats.upvotes_count == 1
    assert historical.interaction_state.published_viewer_has_upvoted
    refute historical.interaction_state.viewer_has_upvoted

    assert historical.interaction_state.interaction_revision ==
             published.interaction_state.interaction_revision

    refute Repo.exists?(fact_query)
    assert Repo.aggregate(event_query, :count) == 1

    assert Repo.get_by!(CMS.Model.CommandReceipt, command_id: command_id).operation_ref ==
             receipt.operation_ref
  end

  @tag scenario_case: "post.upvote/rich"
  test "adds a vote on an article with attachment, tag and comments" do
    {community, _post, attrs, user} = mock_article(:post)

    {:ok, tag} =
      CMS.Communities.create_tag(
        community,
        :post,
        mock_attrs(:community_tag),
        user,
        Ecto.UUID.generate()
      )

    {:ok, asset} =
      CMS.Assets.register_to_community(
        community,
        %{url: "https://assets.example.test/s1/attachment.png", size_bytes: 32},
        user,
        Ecto.UUID.generate()
      )

    attrs =
      Map.merge(attrs, %{
        tag_ids: [tag.id],
        asset_refs: [%{asset_id: asset.id, usage: :attachment, title: "S1 attachment"}]
      })

    {:ok, post} = create_published_article(community, :post, attrs, user)

    assert {:ok, _} =
             CMS.Comments.create_comment_payload(
               :post,
               post,
               mock_comment(),
               user,
               Ecto.UUID.generate()
             )

    measure(fixture(community, post, user), "UpvotePost", "upvotePost", "post.upvote/rich", 1)
  end

  defp renew_command(fixture), do: put_in(fixture.variables.commandId, Ecto.UUID.generate())

  defp fixture do
    {community, post, _, user} = mock_article(:post)
    fixture(community, post, user)
  end

  defp fixture(community, post, user) do
    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(post, community))
    }

    %{
      post: post,
      user: user,
      conn: simu_conn(:user, user),
      variables: %{article: path, commandId: Ecto.UUID.generate()}
    }
  end

  defp with_vote do
    fixture = fixture()
    issue(fixture, "UpvotePost", "upvotePost")
    publish()
    put_in(fixture.variables.commandId, Ecto.UUID.generate())
  end

  defp issue(fixture, operation, field) do
    response = gq_mutation(fixture.conn, SqlCase.document(operation), fixture.variables)
    assert is_map(response) and Map.has_key?(response, "interactionState"), field
    response
  end

  defp measure(fixture, operation, field, key, expected, outcome \\ "CHANGED") do
    public_before =
      CMS.Interactions.counts([fixture.post])[{:post, fixture.post.id}].upvotes_count

    events_before =
      Repo.aggregate(
        from(e in CMS.Interactions.Model.InteractionEvent,
          where: e.stable_target_ref == ^fixture.post.id and e.type == :upvote
        ),
        :count
      )

    receipts_before =
      Repo.aggregate(
        from(r in CMS.Model.CommandReceipt, where: r.command_id == ^fixture.variables.commandId),
        :count
      )

    {data, sample} = SqlCase.request(fixture.conn, operation, fixture.variables)
    assert sample.status == "collected", inspect(Map.take(sample, [:status, :unattributed]))
    before_transaction = Enum.take_while(sample.queries, &(&1.verb != "BEGIN"))

    detail_sources =
      ~w(article_publics authors article_asset_refs article_stats community_tags article_snapshot_posts article_lifecycles pinned_articles post_states)

    refute Enum.any?(before_transaction, &(&1.source in detail_sources))
    after_transaction = Enum.drop_while(sample.queries, &(&1.verb != "COMMIT"))
    assert Enum.count(after_transaction, &(&1.source == "articles")) == 1
    assert Enum.count(after_transaction, &(&1.source == "article_bindings")) == 1
    refute Enum.any?(after_transaction, &(&1.source in ["communities", "users"]))

    assert Enum.all?(after_transaction, &(&1.previewRelations == []))

    result = data[field]
    assert result["commandId"] == fixture.variables.commandId
    assert result["reactionOutcome"] == outcome
    assert result["interactionState"]["viewerHasUpvoted"] == (expected == 1)
    assert result["articleStats"]["upvotesCount"] == public_before

    assert Repo.exists?(
             from(f in CMS.Model.ArticleUpvote,
               where: f.article_id == ^fixture.post.id and f.user_id == ^fixture.user.id
             )
           ) == (expected == 1)

    assert Repo.aggregate(
             from(r in CMS.Model.CommandReceipt,
               where: r.command_id == ^fixture.variables.commandId
             ),
             :count
           ) == 1

    event_delta = if receipts_before == 0 and outcome == "CHANGED", do: 1, else: 0

    assert Repo.aggregate(
             from(e in CMS.Interactions.Model.InteractionEvent,
               where: e.stable_target_ref == ^fixture.post.id and e.type == :upvote
             ),
             :count
           ) == events_before + event_delta

    publish()

    {:ok, post} =
      read_article(
        fixture.variables.article.community,
        :post,
        fixture.variables.article.innerId
      )

    assert CMS.Interactions.counts([post])[{:post, post.id}].upvotes_count == expected
    SqlCase.publish(key, sample, %{identity: "signed-in", size: 1})
  end

  defp publish do
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
  end
end
