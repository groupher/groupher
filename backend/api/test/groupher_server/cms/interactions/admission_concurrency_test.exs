defmodule GroupherServer.Test.CMS.Interactions.AdmissionConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, Analysis, CMS, Repo}
  alias Analysis.Model.MetricEvent
  alias CMS.Articles.{BindingPersist, MutationLock}
  alias CMS.Interactions.{MemberPreviews, Model.MemberPreviewBatch}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleUpvote,
    ArticleWorkingCopy,
    Comment,
    CommentUpvote,
    ArticlePublic,
    CommentReactionInfo,
    DocReactionInfo
  }

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 60_000
  @query_event [:groupher_server, :repo, :query]

  setup do
    id = make_ref()
    :ok = :telemetry.attach(id, @query_event, &__MODULE__.on_query/4, nil)
    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  for {target, existing?} <- [
        {:article, false},
        {:article, true},
        {:comment, false},
        {:comment, true}
      ] do
    test "a #{target} vote (existing projection #{existing?}) commits during deferred comment review" do
      Sandbox.unboxed_run(Repo, fn ->
        {community, post, _, author} = mock_article(:post)
        cleanup_sites([community])
        {:ok, voter} = db_insert(:user)
        target = if unquote(target) == :article, do: post, else: create_comment(post, author)

        if unquote(existing?) do
          assert {:ok, _} = CMS.Interactions.upvote(target, author, Ecto.UUID.generate())
        end

        comment = create_comment(post, author)

        event =
          Repo.one!(
            from(e in CMS.Outbox.Event,
              where: e.event == "comment.post_created" and e.data["comment_id"] == ^comment.id
            )
          )

        with_paused_command(
          :comment_review,
          fn -> CMS.Comments.PostCreated.project(event) end,
          fn holder ->
            assert_vote_commits(holder, target, voter)
          end
        )
      end)
    end
  end

  test "a Post comment in A can commit during B's read-only transition and waits for A's transition" do
    Sandbox.unboxed_run(Repo, fn ->
      {a, post, _, owner} = mock_article(:post)
      {:ok, b} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      cleanup_sites([b, a])

      assert {:ok, _} =
               Repo.transact(fn -> BindingPersist.mirror(Repo.get!(Article, post.id), b) end)

      parent = self()

      for site <- [b, a] do
        update = fn ->
          Repo.transact(fn ->
            {1, _} =
              Repo.update_all(
                from(c in CMS.Model.CommunityLifecycle, where: c.community_id == ^site.id),
                set: [state: :read_only]
              )

            {:ok, :done}
          end)
        end

        task =
          with_paused_command(:site_read_only, update, fn holder ->
            writer =
              connection(fn ->
                send(parent, {:comment_writer, backend_pid()})
                create_comment_command(post, actor)
              end)

            assert_receive {:comment_writer, backend}, 2_000

            if site.id == b.id do
              assert {:ok, {:ok, _}} = Task.yield(writer, 3_000)
              nil
            else
              assert eventually(fn ->
                       Enum.any?(activity([backend]), fn {_, _, _, blockers} ->
                         holder in blockers
                       end)
                     end)

              writer
            end
          end)

        if task do
          assert {:error, %{reason: :ancestor_community_not_writable}} = Task.await(task)
        end
      end

      assert 1 ==
               Repo.aggregate(
                 from(c in Comment, where: c.article_id == ^post.id and c.author_id == ^actor.id),
                 :count
               )
    end)
  end

  test "a Post upvote commits its metric while automatic subscription locks the same Community" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _, _owner} = mock_article(:post)
      cleanup_sites([community])
      {:ok, subscriber} = db_insert(:user)
      {:ok, voter} = db_insert(:user)

      with_paused_command(
        :subscription_community,
        fn -> CMS.Communities.subscribe_ifnot(community, subscriber) end,
        fn holder -> assert_vote_commits(holder, post, voter) end
      )

      assert vote_event(post, voter).community_id == community.id
    end)
  end

  test "a plain Post comment commits in A while B's binding removal holds the graph revision" do
    Sandbox.unboxed_run(Repo, fn ->
      {a, public, _, owner} = mock_article(:post)
      {:ok, b} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      cleanup_sites([b, a])
      post = Repo.get!(Article, public.id)
      a_binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: a.id)
      assert {:ok, _} = Repo.transact(fn -> BindingPersist.mirror(post, b) end)

      with_paused_command(
        :unmirror_revision,
        fn -> Repo.transact(fn -> BindingPersist.unmirror(post, b) end) end,
        fn _holder ->
          writer = connection(fn -> create_comment_command(public, actor) end)
          assert {:ok, {:ok, comment}} = Task.yield(writer, 3_000)

          event =
            Repo.get_by!(CMS.Outbox.Event, event: "comment.post_created", resource_id: post.id)

          assert event.data["comment_id"] == comment.id
          assert {event.data["community_id"], event.data["binding_id"]} == {a.id, a_binding.id}
        end
      )

      refute Repo.get_by(ArticleBinding, article_id: post.id, community_id: b.id)
    end)
  end

  test "a Post comment rejects a removed request binding even while another binding survives" do
    Sandbox.unboxed_run(Repo, fn ->
      {a, public, _, owner} = mock_article(:post)
      {:ok, b} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      cleanup_sites([b, a])
      post = Repo.get!(Article, public.id)
      assert {:ok, _} = Repo.transact(fn -> BindingPersist.mirror(post, b) end)
      parent = self()

      writer =
        with_paused_command(
          :binding_deleted,
          fn -> Repo.transact(fn -> BindingPersist.unmirror(post, a) end) end,
          fn holder ->
            writer =
              connection(fn ->
                send(parent, {:comment_writer, backend_pid()})
                create_comment_command(public, actor)
              end)

            assert_receive {:comment_writer, backend}, 2_000

            assert eventually(fn ->
                     Enum.any?(activity([backend]), fn {_, _, _, blockers} ->
                       holder in blockers
                     end)
                   end)

            writer
          end
        )

      assert {:error, _reason} = Task.await(writer)
      refute Repo.exists?(from(c in Comment, where: c.article_id == ^post.id))
      assert Repo.get_by!(ArticleBinding, article_id: post.id, community_id: b.id)
    end)
  end

  test "a Post upvote in A commits while removal of its B binding is uncommitted" do
    Sandbox.unboxed_run(Repo, fn ->
      {a, public, _, owner} = mock_article(:post)
      {:ok, b} = mock_community(owner)
      cleanup_sites([b, a])
      {:ok, voter} = db_insert(:user)
      post = Repo.get!(Article, public.id)
      a_binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: a.id)
      assert {:ok, _binding} = Repo.transact(fn -> BindingPersist.mirror(post, b) end)

      with_paused_command(
        :binding_deleted,
        fn -> Repo.transact(fn -> BindingPersist.unmirror(post, b) end) end,
        fn holder ->
          assert_vote_commits(holder, Map.put(public, :community, a), voter)
          event = vote_event(post, voter)
          assert {event.community_id, event.binding_id} == {a.id, a_binding.id}
        end
      )
    end)
  end

  test "removing the requested binding waits until the Post vote and metric commit" do
    Sandbox.unboxed_run(Repo, fn ->
      {a, public, _, owner} = mock_article(:post)
      {:ok, b} = mock_community(owner)
      cleanup_sites([b, a])
      {:ok, voter} = db_insert(:user)
      post = Repo.get!(Article, public.id)
      assert {:ok, _binding} = Repo.transact(fn -> BindingPersist.mirror(post, b) end)
      owner_pid = self()
      target = Map.put(public, :community, b)

      remover =
        with_paused_command(
          :post_upvote,
          fn -> CMS.Interactions.upvote(target, voter, Ecto.UUID.generate()) end,
          fn holder ->
            task =
              connection(fn ->
                send(owner_pid, {:remover, backend_pid()})
                Repo.transact(fn -> BindingPersist.unmirror(post, b) end)
              end)

            assert_receive {:remover, waiter}, 2_000

            assert eventually(fn ->
                     Enum.any?(activity([waiter]), fn {_, _, _, blockers} ->
                       holder in blockers
                     end)
                   end),
                   inspect(activity([holder, waiter]))

            task
          end
        )

      assert {:ok, :done} = Task.await(remover)
      assert voted?(public, voter)
      event = vote_event(post, voter)
      assert event.community_id == b.id
      assert is_nil(event.binding_id)
    end)
  end

  test "an author achievement lock neither holds the Post counter nor lets the same event credit twice" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _, owner} = mock_article(:post)
      cleanup_sites([community])
      {:ok, voter} = db_insert(:user)
      {:ok, next_voter} = db_insert(:user)

      credits =
        from(a in Accounts.Model.Achievement,
          where: a.user_id == ^owner.id,
          select: a.articles_upvotes_count
        )

      before_count = Repo.one(credits) || 0
      assert {:ok, _} = CMS.Interactions.upvote(post, voter, Ecto.UUID.generate())

      event =
        Repo.get_by!(CMS.Outbox.Event,
          resource_id: post.id,
          event: "interaction.post_upvote_added"
        )

      parent = self()

      holder =
        connection(fn ->
          Repo.transact(fn ->
            assert {:ok, :acquired} =
                     Helper.ORM.AdvisoryLock.acquire!("achievement:user:#{owner.id}")

            send(parent, {:achievement_locked, self(), backend_pid()})

            receive do
              :release -> {:ok, :done}
            after
              10_000 -> {:error, :test_barrier_timeout}
            end
          end)
        end)

      assert_receive {:achievement_locked, pid, holder_db}, 2_000

      project = fn ->
        connection(fn ->
          send(parent, {:projector, backend_pid()})
          CMS.Interactions.PostUpvoteDelivery.project(event)
        end)
      end

      first = project.()

      {second, first_db} =
        try do
          assert_receive {:projector, first_db}, 2_000

          assert eventually(fn ->
                   Enum.any?(activity([first_db]), fn {_, _, _, blockers} ->
                     holder_db in blockers
                   end)
                 end)

          pending = Repo.get!(CMS.Outbox.Event, event.id)
          assert pending.preview_requested_at
          assert is_nil(pending.projections_applied_at)
          assert_vote_commits(first_db, post, next_voter)
          second = project.()
          assert_receive {:projector, second_db}, 2_000

          assert eventually(fn ->
                   Enum.any?(activity([second_db]), fn {_, _, _, blockers} ->
                     first_db in blockers
                   end)
                 end)

          {second, first_db}
        after
          send(pid, :release)
        end

      assert first_db != holder_db
      assert {:ok, :done} = Task.await(holder)
      assert {:ok, :applied} = Task.await(first)
      assert {:ok, :already_applied} = Task.await(second)
      assert Repo.one(credits) == before_count + 1
      assert Repo.get!(CMS.Outbox.Event, event.id).projections_applied_at
    end)
  end

  defp vote_event(post, voter) do
    Repo.get_by!(MetricEvent, article_id: post.id, user_id: voter.id, metric: :upvote_added)
  end

  test "a draft save admits an independent vote and only one editor advances the expected revision" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _, author} = mock_article(:post)
      cleanup_sites([community])
      {:ok, voter} = db_insert(:user)
      article = Repo.get!(Article, post.id)
      work = Repo.get_by!(ArticleWorkingCopy, article_id: post.id, scope_type: :default)

      save = fn title ->
        CMS.Articles.save_working_copy(
          article,
          community,
          work.id,
          %{title: title},
          work.revision,
          author,
          Ecto.UUID.generate()
        )
      end

      competitor =
        with_paused_command(:working_copy, fn -> save.("first edit") end, fn holder ->
          assert_vote_commits(holder, post, voter)
          connection(fn -> save.("competing edit") end)
        end)

      assert {:error, %{reason: :article_working_copy_revision_conflict}} = Task.await(competitor)
      assert Repo.get!(ArticleWorkingCopy, work.id).revision == work.revision + 1
    end)
  end

  for target_type <- [:article, :comment] do
    test "platform moderation of a shared Doc excludes a concurrent #{target_type} vote in another community" do
      Sandbox.unboxed_run(Repo, fn ->
        {first, doc, _, author} = mock_article(:doc)
        {:ok, second} = mock_community(author)
        # Published Docs retain immutable Releases and their owner sites. These two
        # tests run only on a disposable database, which owns fixture teardown.
        {:ok, voter} = db_insert(:user)

        {:ok, comment} =
          CMS.Comments.create_comment(
            first,
            :doc,
            doc.inner_id,
            mock_comment(),
            author,
            Ecto.UUID.generate()
          )

        GroupherServer.Test.DocsPublicReadFixture.publish_peer(doc, second)

        assert MutationLock.key(first, :doc, doc.id) == MutationLock.key(second, :doc, doc.id)

        target =
          if unquote(target_type) == :article,
            do: Map.put(doc, :community, second),
            else: %{comment | request_community_slug: second.slug}

        assert {:ok, _} = CMS.Interactions.upvote(target, author, Ecto.UUID.generate())

        {key, schema} =
          if unquote(target_type) == :article,
            do: {:article_id, DocReactionInfo},
            else: {:comment_id, CommentReactionInfo}

        pending =
          from(b in MemberPreviewBatch, where: field(b, ^key) == ^target.id and b.type == :upvote)

        batch = Repo.one!(pending)
        Repo.update_all(pending, set: [available_at: DateTime.utc_now()])
        assert {:ok, :pass} = MemberPreviews.refresh(batch.batch_id)

        counts =
          from(p in schema,
            where: field(p, ^key) == ^target.id,
            select: {p.upvotes_count, p.interaction_revision}
          )

        assert {1, revision} = Repo.one!(counts)

        version =
          Repo.get!(ArticlePublic, doc.id).snapshot_id |> CMS.Review.SnapshotVersion.from_id()

        report = fn ->
          {:ok, reporter} = db_insert(:user)

          GroupherServer.AlertWall.Commands.SubmitReport.execute(
            %{
              owner: :cms,
              target_type: :article,
              target_id: doc.id,
              community_id: nil,
              observed_version: version
            },
            :spam,
            "Shared Doc review",
            reporter,
            Ecto.UUID.generate()
          )
        end

        for _ <- List.duplicate(:report, CMS.Review.Config.report_threshold() - 1) do
          assert {:ok, _} = report.()
        end

        assert {:ok, threshold_report} = report.()
        owner = self()

        review = fn -> GroupherServer.AlertWall.evaluate_report_threshold(threshold_report.id) end

        writer =
          with_paused_command(:review_hold, review, fn holder ->
            task =
              connection(fn ->
                send(owner, {:voter_connection, backend_pid()})
                CMS.Interactions.upvote(target, voter, Ecto.UUID.generate())
              end)

            assert_receive {:voter_connection, backend}, 2_000

            assert eventually(fn -> advisory_wait?(holder, backend) end),
                   inspect(activity([holder, backend]))

            task
          end)

        assert {:error, _} = Task.await(writer)
        refute voted?(target, voter)
        assert voted?(target, author)
        assert {1, ^revision} = Repo.one!(counts)
        refute Repo.exists?(pending)
      end)
    end
  end

  defp cleanup_sites(communities) do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        for community <- communities do
          assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
        end
      end)
    end)
  end

  defp create_comment(post, author) do
    {:ok, comment} = create_comment_command(post, author)
    comment
  end

  defp create_comment_command(post, author) do
    CMS.Comments.create_comment(:post, post, mock_comment(), author, Ecto.UUID.generate())
  end

  defp assert_vote_commits(holder, target, actor) do
    owner = self()

    voter =
      connection(fn ->
        send(owner, {:voter_connection, backend_pid()})
        CMS.Interactions.upvote(target, actor, Ecto.UUID.generate())
      end)

    assert_receive {:voter_connection, backend}, 2_000
    refute backend == holder
    result = Task.yield(voter, 2_000)
    assert match?({:ok, {:ok, _}}, result), inspect({result, activity([holder, backend])})
    assert voted?(target, actor)
  end

  defp voted?(%Comment{id: id}, actor) do
    Repo.exists?(from(f in CommentUpvote, where: f.comment_id == ^id and f.user_id == ^actor.id))
  end

  defp voted?(%{id: id}, actor) do
    Repo.exists?(from(f in ArticleUpvote, where: f.article_id == ^id and f.user_id == ^actor.id))
  end

  defp connection(fun) do
    Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.checkout(fun) end) end)
  end

  defp with_paused_command(point, command, check) do
    owner = self()

    holder =
      connection(fn ->
        Process.put(__MODULE__, {owner, point, backend_pid()})
        command.()
      end)

    assert_receive {:holding, worker, pid}, 5_000

    try do
      check.(pid)
    after
      send(worker, :release)
      assert {:ok, _} = Task.await(holder, 10_000)
    end
  end

  @doc false
  def on_query(_event, _measurements, %{query: query}, _config) do
    case Process.get(__MODULE__) do
      {owner, point, pid} ->
        if pause?(point, query) do
          Process.delete(__MODULE__)
          send(owner, {:holding, self(), pid})

          receive do
            :release -> :ok
          after
            10_000 -> raise "admission barrier timed out"
          end
        end

      nil ->
        :ok
    end
  end

  defp pause?(:site_read_only, query) do
    String.contains?(query, ~s(UPDATE "cms"."community_lifecycles"))
  end

  defp pause?(:binding_deleted, query) do
    String.contains?(query, ~s(DELETE FROM "cms"."article_bindings"))
  end

  defp pause?(:subscription_community, query) do
    query =~ ~s(FROM "cms"."communities") and
      (query =~ "FOR NO KEY UPDATE" or query =~ "FOR UPDATE")
  end

  defp pause?(:unmirror_revision, query) do
    String.contains?(query, ~s(UPDATE "cms"."mentions_graph_state"))
  end

  defp pause?(:post_upvote, query) do
    String.contains?(query, ~s(INSERT INTO "cms"."article_upvotes"))
  end

  defp pause?(:comment_review, query) do
    String.contains?(query, ~s(INSERT INTO "cms"."artiment_reviews"))
  end

  defp pause?(:working_copy, query) do
    String.contains?(query, ~s(INSERT INTO "cms"."article_events"))
  end

  defp pause?(:review_hold, query) do
    String.contains?(query, ~s(INSERT INTO "cms"."article_review_blocks"))
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end

  defp advisory_wait?(holder, waiter) do
    Repo.exists?(
      from(w in "pg_locks",
        join: h in "pg_locks",
        on:
          w.database == h.database and w.classid == h.classid and w.objid == h.objid and
            w.objsubid == h.objsubid,
        where:
          w.pid == ^waiter and h.pid == ^holder and w.locktype == "advisory" and
            h.locktype == "advisory",
        where: not w.granted and h.granted and w.mode == "ShareLock" and h.mode == "ExclusiveLock"
      )
    )
  end

  defp activity(pids) do
    Repo.all(
      from(a in "pg_stat_activity",
        where: a.pid in ^pids,
        select: {a.pid, a.query, a.wait_event, fragment("pg_blocking_pids(?)", a.pid)}
      )
    )
  end

  defp eventually(fun) do
    Enum.any?(1..80, fn _ ->
      fun.() ||
        (
          Process.sleep(15)
          false
        )
    end)
  end
end
