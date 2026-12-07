defmodule GroupherServer.Test.CMS.Interactions.MemberPreviewsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Jobs, PublicCache, Repo, Test}
  alias Test.PostUpvoteFixture
  alias CMS.Interactions.{MemberPreviews, Model.MemberPreviewBatch}
  alias CMS.Model.{ArticleBinding, PostReactionInfo}
  alias PublicCache.Model.Invalidation

  test "twenty effective writes share a fixed job/deadline, and neither replays nor unchanged writes open a batch" do
    {_community, article, _, actor} = mock_article(:post)
    first = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, first)
    PostUpvoteFixture.project!(article)
    batch = Repo.get_by!(MemberPreviewBatch, article_id: article.id, type: :upvote)
    job = Repo.get!(Oban.Job, batch.job_id)
    assert job.scheduled_at == batch.available_at
    assert job.state == "scheduled"

    # Model the scheduler invoking a job ahead of its deadline, independent of CI speed.
    Repo.update!(
      Ecto.Changeset.change(batch, available_at: DateTime.add(DateTime.utc_now(), 10, :second))
    )

    assert {:snooze, 1} = Jobs.MemberPreview.perform(job)
    Repo.update!(Ecto.Changeset.change(Repo.reload!(batch), available_at: batch.available_at))

    for n <- 2..20 do
      outcome =
        if rem(n, 2) == 0 do
          CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
        else
          CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
        end

      assert {:ok, %{reaction_outcome: :changed}} = outcome
    end

    PostUpvoteFixture.project!(article)
    assert Repo.reload!(batch) == batch
    due(batch)
    assert {:ok, :pass} = Jobs.MemberPreview.perform(job)
    assert preview(article.id).upvote_preview_revision == 0
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, first)

    assert {:ok, %{reaction_outcome: :unchanged}} =
             CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())

    refute Repo.get_by(MemberPreviewBatch, article_id: article.id)
    assert length(invalidations(batch, article.id)) == 2
  end

  test "Lifeline rescues the current execution and discarded, cancelled, completed or missing jobs are replaced" do
    {_, article, _, user} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, user, Ecto.UUID.generate())
    PostUpvoteFixture.project!(article)
    first = Repo.get_by!(MemberPreviewBatch, article_id: article.id, type: :upvote)
    due(first)
    conf = Oban.Config.new(repo: Repo)
    query = from(j in Oban.Job, where: j.id == ^first.job_id)
    expired = DateTime.add(DateTime.utc_now(), -181, :second)
    Repo.update_all(query, set: [state: "executing", attempt: 1, attempted_at: expired])
    assert {:ok, :pass} = MemberPreviews.recover()
    assert Repo.reload!(first).job_id == first.job_id

    {_, opts} =
      Enum.find(Application.fetch_env!(:groupher_server, Oban)[:plugins], fn
        {Oban.Plugins.Lifeline, _} -> true
        _ -> false
      end)

    assert opts[:rescue_after] == :timer.minutes(3)
    assert {:ok, [%{state: "available"}]} = Oban.Engines.Basic.rescue_jobs(conf, query, opts)
    assert {:ok, :pass} = MemberPreviews.recover()
    assert Repo.reload!(first).batch_id == first.batch_id
    Repo.update_all(query, set: [state: "executing", attempt: 8])
    assert {:ok, [%{state: "discarded"}]} = Oban.Engines.Basic.rescue_jobs(conf, query, opts)

    final =
      Enum.reduce(["discarded", "cancelled", "completed", "missing"], first, fn state, batch ->
        job = Repo.get!(Oban.Job, batch.job_id)

        case state do
          "discarded" -> assert job.state == "discarded"
          "missing" -> Repo.delete!(job)
          _ -> Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id), set: [state: state])
        end

        assert {:ok, :pass} = MemberPreviews.recover()
        current = Repo.reload!(first)
        refute current.batch_id == batch.batch_id
        refute current.job_id == batch.job_id
        assert {:ok, :pass} = Jobs.MemberPreview.perform(job)
        assert Repo.reload!(first).batch_id == current.batch_id
        current
      end)

    assert {:ok, :pass} = Jobs.MemberPreview.perform(Repo.get!(Oban.Job, final.job_id))
    refute Repo.get(MemberPreviewBatch, first.id)
    projection = preview(article.id)
    assert projection.upvote_preview_revision == 1
    assert Enum.map(projection.latest_upvoted_users, & &1["id"]) == [user.id]
  end

  test "profile edits move only the preview revision and preserve membership order" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    PostUpvoteFixture.project!(article)
    flush(:article_id, article.id)
    before = preview(article.id)

    assert {:ok, updated} =
             Accounts.Profiles.update_profile(actor, %{nickname: "Updated preview profile"})

    refute Repo.get_by(MemberPreviewBatch, article_id: article.id)
    actor_id = actor.id

    job =
      Repo.one!(
        from(job in Oban.Job,
          where: job.worker == "GroupherServer.Jobs.ProfileProjection",
          where: job.args["user_id"] == ^actor_id,
          where: job.args["projection"] == "member_preview"
        )
      )

    assert {:ok, _} = Jobs.ProfileProjection.perform(job)
    flush(:article_id, article.id)
    after_edit = preview(article.id)
    assert after_edit.interaction_revision == before.interaction_revision
    assert after_edit.upvote_preview_revision == before.upvote_preview_revision + 1
    assert [member] = after_edit.latest_upvoted_users
    assert member["id"] == actor.id
    assert member["nickname"] == updated.nickname
  end

  test "removing the target deletes pending work and a late worker succeeds" do
    {community, article, _, actor} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article.inner_id,
        mock_comment(),
        actor,
        Ecto.UUID.generate()
      )

    assert {:ok, _} = CMS.Interactions.upvote(comment, actor, Ecto.UUID.generate())
    batch = Repo.get_by!(MemberPreviewBatch, comment_id: comment.id)
    Repo.delete!(Repo.get!(CMS.Model.Comment, comment.id))
    refute Repo.get(MemberPreviewBatch, batch.id)
    assert {:ok, :pass} = Jobs.MemberPreview.perform(Repo.get!(Oban.Job, batch.job_id))
  end

  test "shared Doc and child Comment each invalidate all binding-specific paths on both transitions" do
    {community, doc, _, actor} = mock_article(:doc)
    {:ok, mirror} = mock_community(actor)
    original = Repo.get_by!(ArticleBinding, article_id: doc.id)
    mirrored = GroupherServer.Test.DocsPublicReadFixture.publish_peer(doc, mirror)
    {:ok, hidden} = mock_community(actor)

    Repo.insert!(
      ArticleBinding.changeset(%ArticleBinding{}, %{
        article_id: doc.id,
        community_id: hidden.id,
        inner_id: doc.inner_id + 21
      })
    )

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :doc,
        doc.inner_id,
        mock_comment(),
        actor,
        Ecto.UUID.generate()
      )

    for {subject, target, event} <- [
          {doc, :article_id, :article_content_changed},
          {comment, :comment_id, :comments_content_changed}
        ] do
      command = Ecto.UUID.generate()
      assert {:ok, _} = CMS.Interactions.upvote(subject, actor, command)
      batch = Repo.get_by!(MemberPreviewBatch, [{target, subject.id}])
      due(batch)
      job = Repo.get!(Oban.Job, batch.job_id)
      assert {:ok, :pass} = Jobs.MemberPreview.perform(job)
      assert {:ok, _} = CMS.Interactions.upvote(subject, actor, command)
      assert {:ok, :pass} = Jobs.MemberPreview.perform(job)

      expected =
        for {binding, scope} <- [{original, community}, {mirrored, mirror}],
            phase <- [:pending, :refreshed] do
          id = MemberPreviews.Cache.causation_id(batch.batch_id, phase, binding.id)
          row = Repo.get_by!(Invalidation, causation_id: id)
          assert row.type == event
          assert row.aggregate_id == doc.id
          assert row.payload["article_id"] == doc.id
          assert row.payload["thread"] == "doc"
          assert row.payload["community"] == scope.slug
          assert row.payload["community_id"] == scope.id
          assert row.payload["inner_id"] == binding.inner_id
          row.id
        end

      assert length(Enum.uniq(expected)) == 4

      assert invalidations(batch, doc.id) |> Enum.map(& &1.id) |> Enum.sort() ==
               Enum.sort(expected)
    end
  end

  test "an aborted write or worker publication rolls back the fact, pending transition and cache effects together" do
    {_, article, _, user} = mock_article(:post)

    assert {:error, :abort} =
             Repo.transact(fn ->
               assert {:ok, _} = CMS.Interactions.upvote(article, user, Ecto.UUID.generate())

               event =
                 Repo.one!(
                   from(e in CMS.Interactions.Effects.pending_post_upvotes(),
                     where: e.resource_id == ^article.id
                   )
                 )

               send(self(), {:aborted, event.id})
               {:error, :abort}
             end)

    assert_receive {:aborted, event_id}
    refute Repo.get(CMS.Outbox.Event, event_id)
    refute Repo.get_by(MemberPreviewBatch, article_id: article.id)
    refute Repo.get_by(CMS.Model.ArticleUpvote, article_id: article.id, user_id: user.id)

    assert {:ok, _} = CMS.Interactions.upvote(article, user, Ecto.UUID.generate())
    PostUpvoteFixture.project!(article)
    batch = due(Repo.get_by!(MemberPreviewBatch, article_id: article.id))

    assert {:error, :abort} =
             Repo.transact(fn ->
               assert {:ok, :pass} = CMS.refresh_member_preview(batch.batch_id)
               {:error, :abort}
             end)

    assert Repo.reload!(batch).batch_id == batch.batch_id
    assert preview(article.id).upvote_preview_revision == 0
    assert length(invalidations(batch, article.id)) == 1
    assert {:ok, :pass} = CMS.refresh_member_preview(batch.batch_id)
    assert preview(article.id).upvote_preview_revision == 1
    assert length(invalidations(batch, article.id)) == 2
  end

  defp preview(id) do
    Repo.one!(
      from(p in PostReactionInfo,
        where: p.article_id == ^id,
        select: map(p, [:upvote_preview_revision, :latest_upvoted_users, :interaction_revision])
      )
    )
  end

  defp invalidations(batch, article_id) do
    bindings =
      Repo.all(from(b in ArticleBinding, where: b.article_id == ^article_id, select: b.id))

    ids =
      for binding <- bindings,
          phase <- [:pending, :refreshed],
          do: MemberPreviews.Cache.causation_id(batch.batch_id, phase, binding)

    Repo.all(from(i in Invalidation, where: i.causation_id in ^ids))
  end

  test "initial generation compares stored lists with facts and can resume a queued list" do
    {_community, article, _, author} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, author, Ecto.UUID.generate())
    PostUpvoteFixture.project!(article)
    flush(:article_id, article.id)
    row = from(r in CMS.Model.PostReactionInfo, where: r.article_id == ^article.id)
    Repo.update_all(row, set: [latest_upvoted_users: []])

    assert {:ok, :pass} = CMS.generate_member_previews()
    batch = Repo.get_by!(MemberPreviewBatch, article_id: article.id, type: :upvote)
    assert {:ok, :pass} = CMS.generate_member_previews()
    assert Repo.get_by!(MemberPreviewBatch, article_id: article.id, type: :upvote).id == batch.id
    flush(:article_id, article.id)
    assert [%{"id" => id}] = Repo.one!(select(row, [r], r.latest_upvoted_users))
    assert id == author.id

    assert {:ok, :pass} = CMS.generate_member_previews()
    refute Repo.exists?(from(b in MemberPreviewBatch, where: b.article_id == ^article.id))
  end

  defp due(batch) do
    Repo.update!(Ecto.Changeset.change(Repo.reload!(batch), available_at: DateTime.utc_now()))
  end

  defp flush(target, id) do
    batch = Repo.get_by!(MemberPreviewBatch, [{target, id}])
    due(batch)
    assert {:ok, :pass} = Jobs.MemberPreview.perform(Repo.get!(Oban.Job, batch.job_id))
  end
end
