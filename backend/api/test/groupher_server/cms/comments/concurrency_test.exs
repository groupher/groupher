defmodule GroupherServer.Test.CMS.Comments.ConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Model.{ArticleStats, Comment}
  alias GroupherServer.Test
  alias Test.PostUpvoteFixture

  @tag timeout: 90_000
  test "CNT-01 ACT-03 independent connections preserve counts, distinct authors and numbering" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, _} = mock_article(:post)

      users =
        for _ <- 1..4 do
          {:ok, user} = db_insert(:user)
          user
        end

      try do
        comments =
          simultaneous(users, fn actor ->
            CMS.Comments.create_comment(
              community,
              :post,
              article.inner_id,
              mock_comment(),
              actor,
              Ecto.UUID.generate()
            )
          end)

        stats = Repo.get_by!(ArticleStats, article_id: article.id)
        assert stats.comments_count == 4
        assert stats.comments_participants_count == 4
        assert stats.comments_revision == 5
        assert comments |> Enum.map(& &1.inner_id) |> Enum.uniq() |> length() == 4
        assert comments |> Enum.map(& &1.floor) |> Enum.uniq() |> length() == 4
        root = %{hd(comments) | request_community_slug: community.slug}

        simultaneous(users, fn actor ->
          CMS.Comments.reply_comment(root, mock_comment(), actor, Ecto.UUID.generate())
        end)

        root = Repo.get!(Comment, root.id)
        stats = Repo.get_by!(ArticleStats, article_id: article.id)
        assert root.replies_count == 4
        assert root.reply_entries_count == 4
        assert root.replies_revision == 5
        assert length(root.reply_participants) == 4
        assert stats.comments_count == 8
        assert stats.comments_participants_count == 4
        assert stats.comments_revision == 9

        simultaneous(users, fn actor ->
          CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
        end)

        PostUpvoteFixture.project!(article)
        assert CMS.Interactions.public_state(article).upvotes_count == 4

        simultaneous(users, fn actor ->
          CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
        end)

        PostUpvoteFixture.project!(article)
        assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
        projection = CMS.Interactions.public_state(article)
        assert projection.upvotes_count == 0
        assert projection.latest_upvoted_users == []
        assert Repo.get_by!(ArticleStats, article_id: article.id).comments_revision == 9
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  test "concurrent comments by one author count once until their last comment is deleted" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)

      try do
        [first, second] =
          simultaneous([actor, actor], fn user ->
            CMS.Comments.create_comment(
              community,
              :post,
              article.inner_id,
              mock_comment(),
              user,
              Ecto.UUID.generate()
            )
          end)

        assert first.id != second.id

        assert %{comments_count: 2, comments_participants_count: 1} =
                 Repo.get_by!(ArticleStats, article_id: article.id)

        assert {:ok, _} = CMS.Comments.delete_comment(first, actor, Ecto.UUID.generate())

        assert %{comments_count: 1, comments_participants_count: 1} =
                 Repo.get_by!(ArticleStats, article_id: article.id)

        assert {:ok, _} = CMS.Comments.delete_comment(second, actor, Ecto.UUID.generate())

        assert %{comments_count: 0, comments_participants_count: 0} =
                 Repo.get_by!(ArticleStats, article_id: article.id)
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  test "concurrent owner rebuild, upvote and emotion retain both facts and every revision" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)

      try do
        simultaneous([:rebuild, :vote, :emotion], fn
          :rebuild -> CMS.ArticleStats.rebuild_interaction_fields(article)
          :vote -> CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
          :emotion -> CMS.Interactions.emotion(article, :beer, actor, Ecto.UUID.generate())
        end)

        assert Repo.aggregate(
                 from(f in CMS.Model.ArticleUpvote, where: f.article_id == ^article.id),
                 :count
               ) == 1

        assert Repo.aggregate(
                 from(f in CMS.Model.ArticleUserEmotion, where: f.article_id == ^article.id),
                 :count
               ) == 1

        PostUpvoteFixture.project!(article)

        assert {:ok,
                %{
                  upvotes_count: 1,
                  interaction_revision: revision,
                  emotion_counts: counts
                }} =
                 CMS.ArticleStats.fetch(:post, article.id)

        assert revision >= 1
        assert Enum.filter(counts, &(&1.count > 0)) == [%{type: :beer, count: 1}]
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  test "a locked inbox recipient serializes undo and preserves the original notice identity" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, recipient} = mock_article(:post)
      {:ok, actor} = db_insert(:user)
      assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())

      original =
        Repo.get_by!(CMS.Interactions.Model.NoticeOrigin,
          article_ref: article.id,
          actor_id: actor.id,
          recipient_id: recipient.id
        )

      parent = self()

      lock =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transact(fn ->
              Repo.one!(
                from(u in User,
                  where: u.id == ^recipient.id,
                  lock: "FOR NO KEY UPDATE",
                  select: u.id
                )
              )

              send(parent, :recipient_locked)
              assert_receive :release_recipient, 10_000
              {:ok, :released}
            end)
          end)
        end)

      try do
        assert_receive :recipient_locked, 5_000
        command = Ecto.UUID.generate()

        revoke =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              send(parent, :undo_started)
              CMS.Interactions.undo_upvote(article, actor, command)
            end)
          end)

        assert_receive :undo_started, 5_000
        early = Task.yield(revoke, 200)
        send(lock.pid, :release_recipient)
        assert {:ok, :released} = Task.await(lock, 5_000)

        assert is_nil(early)
        assert {:ok, %{reaction_outcome: :changed}} = Task.await(revoke, 5_000)

        assert {:ok, %{reaction_outcome: :changed}} =
                 CMS.Interactions.undo_upvote(article, actor, command)

        updated = Repo.get!(CMS.Interactions.Model.NoticeOrigin, original.fact_ref)
        assert updated.event_id == original.event_id
        assert updated.scope_ref == original.scope_ref
        assert updated.recipient_id == recipient.id
        assert updated.removed_at
        assert updated.remove_event_id
      after
        if Process.alive?(lock.pid), do: send(lock.pid, :release_recipient)
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  defp simultaneous(users, operation) do
    parent = self()

    tasks =
      Enum.map(users, fn user ->
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> operation.(user)
            after
              10_000 -> {:error, :barrier_timeout}
            end
          end)
        end)
      end)

    for _ <- tasks, do: assert_receive({:ready, _pid}, 10_000)
    Enum.each(tasks, &send(&1.pid, :go))

    Enum.map(tasks, fn task ->
      assert {:ok, value} = Task.await(task, 30_000)
      value
    end)
  end
end
