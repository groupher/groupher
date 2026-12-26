defmodule GroupherServer.Test.CMS.Interactions.AdmissionConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, Analysis, CMS, Passport, Repo}
  alias CMS.Articles.{BindingPersist, MutationLock}
  alias CMS.Interactions.{Consumers, MemberPreviews, Projection.AsyncStats, Consumers.Effects}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent, ReactionStats}
  alias CMS.Outbox.{InteractionDispatcher, InteractionProgress, InteractionQueue}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleUpvote,
    ArticleWorkingCopy,
    Comment,
    CommentUpvote,
    ArticlePublic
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

  test "checkpoint batch rollback isolates a persistent SQL failure and preserves later targets" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, first, _, owner} = mock_article(:post)
      cleanup_sites([community])
      {_, failing, _, _} = mock_article(:post, community, owner)
      {_, last, _, _} = mock_article(:post, community, owner)
      now = DateTime.utc_now(:second)
      week = Analysis.ArticleInsights.Calendar.floor(now, :week)
      prior = DateTime.add(week, -168, :hour)
      checkpoint = Analysis.Model.InteractionCheckpoint
      progress = Analysis.Model.InteractionProgress
      hour = Analysis.Model.InteractionHour

      [first, failing, last]
      |> Enum.with_index()
      |> Enum.each(fn {article, index} ->
        occurred = DateTime.add(prior, index, :hour)

        Repo.insert!(
          struct(progress, %{
            article_id: article.id,
            type: "upvote",
            emotion: "fixed",
            dirty_from: occurred,
            generation: 1
          })
        )

        # Each row fits bigint, but summing the failing target's two rows
        # overflows the SQL cast during the actual checkpoint transaction.
        values =
          if article.id == failing.id,
            do: [5_000_000_000_000_000_000, 5_000_000_000_000_000_000],
            else: [1]

        Enum.with_index(values)
        |> Enum.each(fn {value, offset} ->
          Repo.insert!(
            struct(hour, %{
              article_id: article.id,
              type: "upvote",
              emotion: "fixed",
              bucket_started_at: DateTime.add(occurred, offset, :hour),
              adds: value,
              net: value
            })
          )
        end)
      end)

      test_pid = self()
      trace = make_ref()

      :ok =
        :telemetry.attach(
          trace,
          @query_event,
          fn _, _, metadata, _ ->
            if self() == test_pid do
              cond do
                String.starts_with?(
                  metadata.query,
                  ~s(INSERT INTO "cms"."analysis_interaction_checkpoints")
                ) and
                    match?({:ok, _}, metadata.result) ->
                  send(test_pid, {:checkpoint_insert, trace})

                match?({:error, %Postgrex.Error{}}, metadata.result) ->
                  send(test_pid, {:checkpoint_sql_failure, trace})

                String.downcase(metadata.query) == "rollback" ->
                  snapshot =
                    Task.async(fn ->
                      Sandbox.unboxed_run(Repo, fn ->
                        {Repo.get_by(checkpoint, article_id: first.id),
                         Repo.get_by!(progress, article_id: first.id).published_until}
                      end)
                    end)
                    |> Task.await(5_000)

                  send(test_pid, {:checkpoint_rollback, trace, snapshot})

                true ->
                  :ok
              end
            end
          end,
          nil
        )

      try do
        failed_id = Repo.get_by!(progress, article_id: failing.id).id

        assert {:error,
                {:interaction_checkpoint_repair_failed,
                 [
                   {:error,
                    {:interaction_checkpoint_target_failed, ^failed_id,
                     %Postgrex.Error{postgres: %{code: :numeric_value_out_of_range}}}}
                 ]}} =
                 CMS.Interactions.Consumers.Analysis.run()

        assert_receive {:checkpoint_insert, ^trace}
        assert_receive {:checkpoint_sql_failure, ^trace}
        assert_receive {:checkpoint_rollback, ^trace, {nil, nil}}
        assert_receive {:checkpoint_insert, ^trace}
        assert_receive {:checkpoint_sql_failure, ^trace}
        assert_receive {:checkpoint_rollback, ^trace, {%{total: 1}, ^week}}
        assert_receive {:checkpoint_insert, ^trace}
      after
        :telemetry.detach(trace)
      end

      for article <- [first, last] do
        assert %{cutoff_at: ^week, total: 1, generation: 1} =
                 Repo.get_by!(checkpoint, article_id: article.id)

        assert %{published_until: ^week, dirty_from: nil, generation: 1} =
                 Repo.get_by!(progress, article_id: article.id)
      end

      assert %{published_until: nil, generation: 1} =
               Repo.get_by!(progress, article_id: failing.id)

      refute Repo.exists?(from(c in checkpoint, where: c.article_id == ^failing.id))

      assert {2, _} =
               Repo.update_all(from(h in hour, where: h.article_id == ^failing.id),
                 set: [adds: 1, net: 1]
               )

      assert {:ok, _} = CMS.Interactions.Consumers.Analysis.run()
      assert {:ok, _} = CMS.Interactions.Consumers.Analysis.run()

      assert %{cutoff_at: ^week, total: 2, generation: 1} =
               Repo.get_by!(checkpoint, article_id: failing.id)

      assert %{published_until: ^week, dirty_from: nil, generation: 1} =
               Repo.get_by!(progress, article_id: failing.id)

      for article <- [first, failing, last] do
        assert Repo.aggregate(from(c in checkpoint, where: c.article_id == ^article.id), :count) ==
                 1
      end
    end)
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

  for thread <- [:post, :blog, :changelog] do
    test "concurrent #{thread} vote and withdrawal replays each commit one Fact change and event" do
      Sandbox.unboxed_run(Repo, fn ->
        {community, article, _, voter} = mock_article(unquote(thread))
        cleanup_sites([community])

        for {run, action, expected} <- [
              {&CMS.Interactions.upvote_result/3, :add, true},
              {&CMS.Interactions.undo_upvote_result/3, :remove, false}
            ] do
          command_id = Ecto.UUID.generate()

          tasks =
            for _ <- 1..2 do
              connection(fn ->
                receive do
                  :start -> run.(article, voter, command_id)
                end
              end)
            end

          Enum.each(tasks, &send(&1.pid, :start))

          for task <- tasks do
            assert {:ok, %{reaction_outcome: :changed, interaction_state: state}} =
                     Task.await(task, 10_000)

            assert state.viewer_has_upvoted == expected
          end

          assert voted?(article, voter) == expected

          receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command_id)

          assert Repo.aggregate(
                   from(e in InteractionEvent,
                     where:
                       e.operation_ref == ^receipt.operation_ref and e.article_ref == ^article.id and
                         e.type == :upvote and e.action == ^action
                   ),
                   :count
                 ) == 1
        end
      end)
    end
  end

  test "concurrent Comment emotion dimensions preserve both Facts and reliable sources" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, author} = mock_article(:post)
      {:ok, actor} = db_insert(:user)
      cleanup_sites([community])

      assert {:ok, comment} =
               CMS.Comments.create_comment(
                 :post,
                 article,
                 mock_comment(),
                 author,
                 Ecto.UUID.generate()
               )

      tasks =
        for emotion <- [:beer, :heart] do
          command_id = Ecto.UUID.generate()

          task =
            connection(fn ->
              receive do
                :start -> CMS.Interactions.emotion_result(comment, emotion, actor, command_id)
              end
            end)

          {emotion, command_id, task}
        end

      Enum.each(tasks, fn {_, _, task} -> send(task.pid, :start) end)

      for {emotion, command_id, task} <- tasks do
        assert {:ok, result} = Task.await(task, 10_000)
        assert result.reaction_outcome == :changed
        receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command_id)

        assert 1 ==
                 Repo.aggregate(
                   from(e in InteractionEvent,
                     where:
                       e.operation_ref == ^receipt.operation_ref and e.target_type == :comment and
                         e.stable_target_ref == ^to_string(comment.id) and e.type == :emotion and
                         e.emotion == ^Atom.to_string(emotion)
                   ),
                   :count
                 )
      end

      assert Repo.all(
               from(f in CMS.Model.CommentUserEmotion,
                 where: f.comment_id == ^comment.id and f.user_id == ^actor.id,
                 select: f.emotion,
                 order_by: f.emotion
               )
             ) == ["beer", "heart"]
    end)
  end

  test "a Post comment in A can commit during B's read-only transition and waits for A's transition" do
    Sandbox.unboxed_run(Repo, fn ->
      {a, post, _, owner} = mock_article(:post)
      {:ok, b} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      cleanup_sites([b, a])

      assert {:ok, _} =
               Repo.transact(fn ->
                 BindingPersist.mirror(Repo.get!(Article, post.id), b, Ecto.UUID.generate())
               end)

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

  test "a Post upvote commits its metric while an explicit subscription locks the same Community" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _, _owner} = mock_article(:post)
      cleanup_sites([community])
      {:ok, subscriber} = db_insert(:user)
      {:ok, voter} = db_insert(:user)

      with_paused_command(
        :subscription_community,
        fn -> CMS.Communities.Subscriptions.Setup.subscribe(community, subscriber) end,
        fn holder -> assert_vote_commits(holder, post, voter) end
      )

      assert vote_event(post, voter).community_ref == community.id
    end)
  end

  test "并行领取同一消费者的有限集合不会重复认领或超过限额" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, first, _, actor} = mock_article(:post)
      cleanup_sites([community])
      {_, second, _, _} = mock_article(:post, community, actor)
      refs = [first.id, second.id]

      for article <- [first, second] do
        assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
      end

      assert {:ok, _} = InteractionDispatcher.dispatch()
      consumer = "s2_claim_#{first.id}"

      assert {2, _} =
               Repo.update_all(
                 from(t in ConsumerTodo,
                   where: t.consumer == "analysis" and t.target_ref in ^refs
                 ),
                 set: [consumer: consumer]
               )

      assert {2, _} =
               Repo.update_all(
                 from(p in ConsumerProgress,
                   where: p.consumer == "preview" and p.target_ref in ^refs
                 ),
                 set: [consumer: consumer]
               )

      for {claim, generation} <- [
            {&InteractionQueue.claim/2, :generation},
            {&InteractionProgress.claim/2, :claim_generation}
          ] do
        tasks =
          for _ <- 1..2 do
            connection(fn ->
              receive do
                :start -> claim.(consumer, 1)
              end
            end)
          end

        Enum.each(tasks, &send(&1.pid, :start))

        claimed =
          Enum.map(tasks, fn task ->
            assert {:ok, [row]} = Task.await(task)
            assert Map.fetch!(row, generation) == 1
            row.id
          end)

        assert length(Enum.uniq(claimed)) == 2
        assert {:ok, []} = claim.(consumer, 1)
      end
    end)
  end

  test "独立消费者读取同一可靠来源时共享锁允许并发交付" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, _author} = mock_article(:post)
      cleanup_sites([community])
      {:ok, actor} = db_insert(:user)
      assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
      assert {:ok, _} = InteractionDispatcher.dispatch()
      event = vote_event(article, actor)
      parent = self()

      holder =
        connection(fn ->
          Repo.transact_result(fn ->
            Repo.one!(from(e in InteractionEvent, where: e.id == ^event.id, lock: "FOR SHARE"))
            send(parent, :source_locked)

            receive do
              :release -> {:ok, :released}
            after
              10_000 -> {:error, :source_lock_timeout}
            end
          end)
        end)

      assert_receive :source_locked, 2_000
      worker = connection(fn -> Consumers.run(:analysis) end)

      result =
        try do
          Task.yield(worker, 3_000)
        after
          send(holder.pid, :release)
          assert {:ok, :released} = Task.await(holder)
        end

      if is_nil(result), do: Task.await(worker, 5_000)
      assert {:ok, {:ok, _}} = result

      assert %{status: :done} =
               Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "analysis")
    end)
  end

  test "订阅资料重建与互动消费者共享账号身份锁可并发完成" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, actor} = db_insert(:user)
      parent = self()

      holder =
        connection(fn ->
          Repo.transact_result(fn ->
            Repo.one!(
              from(u in Accounts.Model.User, where: u.id == ^actor.id, lock: "FOR KEY SHARE")
            )

            send(parent, :identity_locked)

            receive do
              :release -> {:ok, :released}
            after
              10_000 -> {:error, :identity_lock_timeout}
            end
          end)
        end)

      assert_receive :identity_locked, 2_000
      writer = connection(fn -> Accounts.profiles_update_subscribe_state(actor) end)

      result =
        try do
          Task.yield(writer, 3_000)
        after
          send(holder.pid, :release)
          assert {:ok, :released} = Task.await(holder)
        end

      if is_nil(result), do: Task.await(writer, 5_000)
      assert {:ok, {:ok, _}} = result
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

      assert {:ok, _} =
               Repo.transact(fn -> BindingPersist.mirror(post, b, Ecto.UUID.generate()) end)

      with_paused_command(
        :unmirror_revision,
        fn -> Repo.transact(fn -> BindingPersist.unmirror(post, b, Ecto.UUID.generate()) end) end,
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

      assert {:ok, _} =
               Repo.transact(fn -> BindingPersist.mirror(post, b, Ecto.UUID.generate()) end)

      parent = self()

      writer =
        with_paused_command(
          :binding_deleted,
          fn ->
            Repo.transact(fn -> BindingPersist.unmirror(post, a, Ecto.UUID.generate()) end)
          end,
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

      assert {:ok, _binding} =
               Repo.transact(fn -> BindingPersist.mirror(post, b, Ecto.UUID.generate()) end)

      with_paused_command(
        :binding_deleted,
        fn -> Repo.transact(fn -> BindingPersist.unmirror(post, b, Ecto.UUID.generate()) end) end,
        fn holder ->
          assert_vote_commits(holder, Map.put(public, :community, a), voter)
          event = vote_event(post, voter)
          assert {event.community_ref, event.binding_ref} == {a.id, a_binding.id}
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

      assert {:ok, _binding} =
               Repo.transact(fn -> BindingPersist.mirror(post, b, Ecto.UUID.generate()) end)

      b_binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: b.id)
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
                Repo.transact(fn -> BindingPersist.unmirror(post, b, Ecto.UUID.generate()) end)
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
      assert event.community_ref == b.id
      assert event.binding_ref == b_binding.id
    end)
  end

  test "账号非键锁等待成就消费时不会阻塞前台表情外键" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _, owner} = mock_article(:post)
      cleanup_sites([community])
      {:ok, voter} = db_insert(:user)
      {:ok, next_voter} = db_insert(:user)
      assert {:ok, _} = CMS.Interactions.upvote(post, voter, Ecto.UUID.generate())
      assert {:ok, _} = InteractionDispatcher.dispatch()
      event = vote_event(post, voter)
      todo = Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "achievement")
      parent = self()

      holder =
        connection(fn ->
          Repo.transact_result(fn ->
            Repo.one!(
              from(u in Accounts.Model.User, where: u.id == ^owner.id, lock: "FOR NO KEY UPDATE")
            )

            send(parent, {:locked, self(), backend_pid()})

            receive do
              :release -> {:ok, :done}
            after
              10_000 -> {:error, :test_barrier_timeout}
            end
          end)
        end)

      assert_receive {:locked, pid, holder_db}, 2_000

      projector =
        connection(fn ->
          send(parent, {:projector, backend_pid()})
          Effects.run(:achievement)
        end)

      try do
        assert_receive {:projector, first_db}, 2_000

        assert eventually(fn ->
                 Enum.any?(activity([first_db]), fn {_, _, _, blockers} ->
                   holder_db in blockers
                 end)
               end)

        emotion =
          connection(fn ->
            CMS.Interactions.emotion(post, :heart, next_voter, Ecto.UUID.generate())
          end)

        assert {:ok, {:ok, _}} = Task.yield(emotion, 2_000)
        assert %{status: :claimed} = Repo.get!(ConsumerTodo, todo.id)
      after
        send(pid, :release)
      end

      assert {:ok, :done} = Task.await(holder)
      assert {:ok, _} = Task.await(projector)
      assert {:ok, _} = Effects.run(:achievement)
      assert %{status: :done} = Repo.get!(ConsumerTodo, todo.id)

      assert %{articles_upvotes_count: 1} =
               Repo.get_by!(Accounts.Model.Achievement, user_id: owner.id)
    end)
  end

  defp vote_event(post, voter) do
    Repo.get_by!(InteractionEvent,
      article_ref: post.id,
      identity_ref: voter.id,
      type: :upvote,
      action: :add
    )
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

        {key, target_kind} =
          if unquote(target_type) == :article,
            do: {:article_id, "article"},
            else: {:comment_id, "comment"}

        assert {:ok, _} = InteractionDispatcher.dispatch()
        assert {:ok, _} = AsyncStats.run()
        assert {:ok, _} = MemberPreviews.run()

        pending =
          from(p in ConsumerProgress,
            where:
              p.consumer == "preview" and p.target_type == ^target_kind and
                p.target_ref == ^to_string(target.id) and p.requested > p.applied
          )

        counts =
          from(p in ReactionStats,
            where: field(p, ^key) == ^target.id and p.type == "upvote",
            select: {p.count, p.revision}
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

  test "重建发布持锁时另一发布等待，前台撤赞与再赞仍可提交并最终对账" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _, owner} = mock_article(:post)
      cleanup_sites([community])
      {:ok, actor} = db_insert(:user)
      assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
      assert {:ok, _} = InteractionDispatcher.dispatch()
      assert {:ok, _} = AsyncStats.publish([post.id])
      assert {:ok, :scheduled} = AsyncStats.repair(post.id)
      parent = self()

      older =
        connection(fn ->
          Repo.transact_result(fn ->
            assert {:ok, [%{revision: 2}]} = AsyncStats.publish([post.id])
            send(parent, {:rebuild_locked, self(), backend_pid()})

            receive do
              :release -> {:ok, :published}
            after
              10_000 -> {:error, :test_barrier_timeout}
            end
          end)
        end)

      assert_receive {:rebuild_locked, pid, holder_db}, 2_000

      newer =
        connection(fn ->
          send(parent, {:newer, backend_pid()})
          AsyncStats.publish([post.id])
        end)

      try do
        assert_receive {:newer, waiter_db}, 2_000

        assert eventually(fn ->
                 Enum.any?(activity([waiter_db]), fn {_, _, _, blockers} ->
                   holder_db in blockers
                 end)
               end)

        writer =
          connection(fn ->
            with {:ok, _} <- CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate()) do
              CMS.Interactions.upvote(post, owner, Ecto.UUID.generate())
            end
          end)

        assert {:ok, {:ok, _}} = Task.yield(writer, 3_000)
      after
        send(pid, :release)
      end

      assert {:ok, :published} = Task.await(older)
      assert {:ok, []} = Task.await(newer)
      assert {:ok, _} = InteractionDispatcher.dispatch()
      assert {:ok, [%{revision: 3}]} = AsyncStats.publish([post.id])

      assert %{upvotes_count: 1, viewer_has_upvoted: false} =
               CMS.Interactions.viewer_state(post, actor)

      assert %{upvotes_count: 1, viewer_has_upvoted: true} =
               CMS.Interactions.viewer_state(post, owner)

      assert {:ok, []} = AsyncStats.publish([post.id])
    end)
  end

  test "检查点计算持锁期间迟到动作与今天前台写入仍提交，旧检查点随后修正" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _, owner} = mock_article(:post)
      cleanup_sites([community])
      {:ok, actor} = db_insert(:user)

      week =
        GroupherServer.Analysis.ArticleInsights.Calendar.floor(DateTime.utc_now(:second), :week)

      old = DateTime.add(week, -3, :hour)
      Repo.update_all(from(a in Article, where: a.id == ^post.id), set: [inserted_at: old])
      assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
      source = vote_event(post, actor)

      source =
        Repo.update!(Ecto.Changeset.change(source, occurred_at: DateTime.add(old, 1, :hour)))

      assert {:ok, _} = InteractionDispatcher.dispatch()

      assert {:ok, 1} =
               Repo.transact_result(fn ->
                 GroupherServer.Analysis.record_interactions([source])
               end)

      alias Analysis.Model.{InteractionCheckpoint, InteractionHour}
      parent = self()

      checkpoint =
        connection(fn ->
          Repo.transact_result(fn ->
            assert {:ok, _} = GroupherServer.Analysis.repair_interactions()

            assert %{total: 1} =
                     Repo.get_by!(InteractionCheckpoint, article_id: post.id, cutoff_at: week)

            send(parent, {:checkpoint_locked, self(), backend_pid()})

            receive do
              :release -> {:ok, :published}
            after
              10_000 -> {:error, :test_barrier_timeout}
            end
          end)
        end)

      assert_receive {:checkpoint_locked, pid, holder_db}, 3_000

      consumer =
        try do
          writer =
            connection(fn ->
              assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())
              assert {:ok, _} = CMS.Interactions.upvote(post, owner, Ecto.UUID.generate())

              Repo.update_all(
                from(e in InteractionEvent,
                  where: e.article_ref == ^post.id and e.action == :remove
                ),
                set: [occurred_at: DateTime.add(old, 2, :hour)]
              )

              assert {:ok, _} = InteractionDispatcher.dispatch()
              {:ok, :written}
            end)

          assert {:ok, {:ok, :written}} = Task.yield(writer, 3_000)

          consumer =
            connection(fn ->
              send(parent, {:checkpoint_consumer, backend_pid()})
              CMS.Interactions.Consumers.run(:analysis)
            end)

          assert_receive {:checkpoint_consumer, waiter_db}, 2_000

          assert eventually(fn ->
                   Enum.any?(activity([waiter_db]), fn {_, _, _, blockers} ->
                     holder_db in blockers
                   end)
                 end)

          consumer
        after
          send(pid, :release)
        end

      assert {:ok, :published} = Task.await(checkpoint, 10_000)
      assert {:ok, _} = Task.await(consumer, 10_000)
      assert {:ok, _} = GroupherServer.Analysis.repair_interactions()

      assert %{total: 0} =
               Repo.get_by!(InteractionCheckpoint, article_id: post.id, cutoff_at: week)

      assert 1 ==
               Repo.one!(
                 from(h in InteractionHour,
                   where: h.article_id == ^post.id and h.bucket_started_at >= ^week,
                   select: type(sum(h.net), :integer)
                 )
               )

      assert 3 ==
               Repo.aggregate(
                 from(a in GroupherServer.Analysis.Model.InteractionAction,
                   where: a.article_id == ^post.id
                 ),
                 :count
               )
    end)
  end

  for order <- [:detach_first, :analysis_first] do
    test "账号身份脱离与 Analysis 实际入账双连接交错 #{order}" do
      Sandbox.unboxed_run(Repo, fn ->
        {community, post, _, _owner} = mock_article(:post)
        cleanup_sites([community])
        {:ok, actor} = db_insert(:user)
        assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
        assert {:ok, _} = InteractionDispatcher.dispatch()
        event = vote_event(post, actor)
        parent = self()
        detach = fn -> GroupherServer.Analysis.Participation.detach_account(actor.id) end
        analyze = fn -> CMS.Interactions.Consumers.run(:analysis) end

        {lock, first, second} =
          case unquote(order) do
            :detach_first -> {"FOR UPDATE", detach, analyze}
            :analysis_first -> {"FOR KEY SHARE", analyze, detach}
          end

        holder =
          connection(fn ->
            Repo.transact_result(fn ->
              user = from(u in Accounts.Model.User, where: u.id == ^actor.id)

              query =
                if lock == "FOR UPDATE",
                  do: from(u in user, lock: "FOR UPDATE"),
                  else: from(u in user, lock: "FOR KEY SHARE")

              Repo.one!(query)
              send(parent, {:identity_locked, self(), backend_pid()})

              receive do
                :release -> first.()
              after
                10_000 -> {:error, :test_barrier_timeout}
              end
            end)
          end)

        assert_receive {:identity_locked, pid, holder_db}, 2_000

        waiter =
          connection(fn ->
            send(parent, {:identity_waiter, backend_pid()})
            second.()
          end)

        try do
          assert_receive {:identity_waiter, waiter_db}, 2_000

          assert eventually(fn ->
                   Enum.any?(activity([waiter_db]), fn {_, _, _, blockers} ->
                     holder_db in blockers
                   end)
                 end)
        after
          send(pid, :release)
        end

        assert {:ok, _} = Task.await(holder, 10_000)
        assert {:ok, _} = Task.await(waiter, 10_000)
        action = Repo.get!(GroupherServer.Analysis.Model.InteractionAction, event.id)

        participant =
          Repo.get!(GroupherServer.Analysis.Model.ArticleParticipant, action.participant_key)

        assert participant.user_id == nil
        assert participant.listing_ref == nil
        assert participant.detached_at
        assert Repo.get!(InteractionEvent, event.id).identity_ref == nil

        assert %{status: :done} =
                 Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "analysis")

        refute voted?(post, actor)
      end)
    end
  end

  for order <- [:retire_first, :write_first] do
    test "Accounts 互动身份退役与真实点赞交错 #{order}" do
      Sandbox.unboxed_run(Repo, fn ->
        {community, post, _, _owner} = mock_article(:post)
        cleanup_sites([community])
        {:ok, actor} = db_insert(:user)
        parent = self()
        retire = fn -> Accounts.retire_interaction_identity(actor.id) end
        write = fn -> CMS.Interactions.upvote(post, actor, Ecto.UUID.generate()) end

        {first, second} =
          case unquote(order) do
            :retire_first -> {retire, write}
            :write_first -> {write, retire}
          end

        holder =
          connection(fn ->
            Repo.transact_result(fn ->
              user = from(u in Accounts.Model.User, where: u.id == ^actor.id)

              lock =
                if unquote(order) == :retire_first,
                  do: from(u in user, lock: "FOR UPDATE"),
                  else: from(u in user, lock: "FOR KEY SHARE")

              Repo.one!(lock)
              send(parent, {:identity_locked, self(), backend_pid()})

              receive do
                :release -> first.()
              after
                10_000 -> {:error, :test_barrier_timeout}
              end
            end)
          end)

        assert_receive {:identity_locked, pid, holder_db}, 2_000

        waiter =
          connection(fn ->
            send(parent, {:identity_waiter, backend_pid()})
            second.()
          end)

        try do
          assert_receive {:identity_waiter, waiter_db}, 2_000

          assert eventually(fn ->
                   Enum.any?(activity([waiter_db]), fn {_, _, _, blockers} ->
                     holder_db in blockers
                   end)
                 end)
        after
          send(pid, :release)
        end

        assert {:ok, _} = Task.await(holder, 10_000)

        case unquote(order) do
          :retire_first -> assert {:error, _} = Task.await(waiter, 10_000)
          :write_first -> assert {:ok, :pass} = Task.await(waiter, 10_000)
        end

        refute voted?(post, actor)
        assert Repo.get!(Accounts.Model.User, actor.id).interaction_detached_at
        refute Repo.exists?(from(e in InteractionEvent, where: e.identity_ref == ^actor.id))
      end)
    end
  end

  test "留存清理与管理员定向重投双连接并行不丢失可靠来源" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _, _owner} = mock_article(:post)
      cleanup_sites([community])
      {:ok, actor} = db_insert(:user)
      {:ok, root} = db_insert(:user)
      alias Passport.Model.GlobalPassport

      Repo.insert!(
        GlobalPassport.changeset(%GlobalPassport{}, %{user_id: root.id, is_root: true})
      )

      assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
      assert {:ok, _} = InteractionDispatcher.dispatch()
      event = vote_event(post, actor)
      todo = Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "notification")

      Repo.update!(
        Ecto.Changeset.change(todo,
          status: :failed,
          generation: 1,
          attempts: 8,
          failure_reason: "fixture"
        )
      )

      old = ~U[1970-01-01 00:00:01Z]
      now = ~U[1970-01-01 00:03:00Z]

      Repo.update_all(from(e in InteractionEvent, where: e.id == ^event.id),
        set: [inserted_at: old]
      )

      Repo.update_all(
        from(r in CMS.Model.CommandReceipt, where: r.operation_ref == ^event.operation_ref),
        set: [identity_expires_at: old, expires_at: old]
      )

      :ok = GroupherServer.Test.InteractionCacheFixture.configure!()
      assert {:ok, _} = AsyncStats.publish([post.id])

      for _ <- 1..4 do
        assert {:ok, _} = MemberPreviews.run()

        for role <- [:analysis, :ticket, :achievement, :search, :cache],
            do: assert({:ok, _} = CMS.Interactions.Consumers.run(role))
      end

      refute Repo.exists?(
               from(p in ConsumerProgress,
                 where:
                   p.target_ref == ^post.id and
                     (p.requested > p.applied or p.status in [:claimed, :failed])
               )
             )

      refute Repo.exists?(
               from(t in ConsumerTodo,
                 where:
                   t.event_id == ^event.id and t.id != ^todo.id and
                     t.status not in [:done, :terminated]
               )
             )

      Repo.update_all(
        from(t in ConsumerTodo, where: t.event_id == ^event.id and t.id != ^todo.id),
        set: [completed_at: old]
      )

      previous = Application.get_env(:groupher_server, :interaction_retention_seconds)
      Application.put_env(:groupher_server, :interaction_retention_seconds, 60)
      parent = self()

      try do
        retry =
          connection(fn ->
            Repo.transact_result(fn ->
              assert {:ok, %{outcome: :requeued}} =
                       CMS.retry_interaction_work(
                         :todo,
                         todo.id,
                         1,
                         root,
                         "Parallel retention probe"
                       )

              send(parent, {:retried, self()})

              receive do
                :release -> {:ok, :done}
              after
                10_000 -> {:error, :test_barrier_timeout}
              end
            end)
          end)

        assert_receive {:retried, pid}, 2_000

        try do
          cleanup = connection(fn -> CMS.prune_interaction_sources(now, 100) end)
          assert {:ok, {:ok, %{events: 0}}} = Task.yield(cleanup, 3_000)
        after
          send(pid, :release)
        end

        assert {:ok, :done} = Task.await(retry)
        assert Repo.get!(InteractionEvent, event.id)
        assert %{status: :pending} = Repo.get!(ConsumerTodo, todo.id)
        assert {:ok, %{events: 0}} = CMS.prune_interaction_sources(now, 100)
      after
        Application.put_env(:groupher_server, :interaction_retention_seconds, previous)
        # Restore fixture wall-clock metadata so later runs cannot age it accidentally.
        Repo.update_all(from(e in InteractionEvent, where: e.id == ^event.id),
          set: [inserted_at: DateTime.utc_now(:second)]
        )
      end
    end)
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
