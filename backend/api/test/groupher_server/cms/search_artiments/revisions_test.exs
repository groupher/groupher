defmodule GroupherServer.Test.CMS.SearchArtiments.RevisionsTest do
  @moduledoc "隔离来源事务对照。命令接线由夹具显式执行。"
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Performance, Repo, Search}
  alias Performance.SqlCapture
  alias CMS.Articles.MutationLock
  alias CMS.SearchArtiments.{Revisions, RevisionHistory, RevisionProjection}

  alias CMS.Model.{
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    CommandReceipt,
    SearchRevisionHead,
    SearchRevisionStep
  }

  alias Search.Model.{Document, IndexState}

  setup do
    :ok = Sandbox.checkout(Repo)
    :ok
  end

  test "批量确认只锁定实际文章与社区配对，重复范围只锁一次" do
    previous = System.get_env("SCENARIO_SQL_ATTRIBUTION")
    System.put_env("SCENARIO_SQL_ATTRIBUTION", "1")

    on_exit(fn ->
      case previous do
        nil -> System.delete_env("SCENARIO_SQL_ATTRIBUTION")
        value -> System.put_env("SCENARIO_SQL_ATTRIBUTION", value)
      end
    end)

    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixtures = for _ <- 1..3, do: start()
               keys = Enum.map(fixtures, &article_key/1)
               first = hd(fixtures)
               keys = [key(create_comment(first), first.binding) | Enum.reverse(keys)]

               {{:ok, rows}, initial} =
                 SqlCapture.capture(first.article.id, "batch project", fn ->
                   RevisionProjection.current_in_transaction(keys)
                 end)

               {{:ok, _}, confirmation} =
                 SqlCapture.capture(first.article.id, "batch confirm", fn ->
                   RevisionProjection.persist_current_in_transaction(keys, rows)
                 end)

               counts =
                 for capture <- [initial, confirmation] do
                   scoped =
                     Enum.count(
                       capture.queries,
                       &String.contains?(&1.normalizedSql, "pg_try_advisory_xact_lock_shared")
                     )

                   {scoped, SqlCapture.counts(capture.queries)["sql-count"]}
                 end

               IO.inspect(counts, label: "跨社区配对及 SQL")
               assert [{3, _}, {3, _}] = counts

               {:ok, :done}
             end)
  end

  test "真实删除后允许生命周期销毁继续推进墓碑，拒绝复活和重复销毁" do
    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixture = start()
               %{article: article, community: community, actor: actor, binding: binding} = fixture
               comment = create_comment(fixture)
               command = Ecto.UUID.generate()

               assert {:ok, _} =
                        CMS.Comments.delete_comment_result(
                          comment,
                          actor,
                          command,
                          community.slug
                        )

               delete_operation = operation(command)
               delete = resource(article, comment, :delete)
               destroy = resource(article, comment, :destroy)
               document_keys = [key(comment, binding)]
               target = {:comment, to_string(comment.id)}

               assert {:ok, %{^target => 2}} =
                        Revisions.record_in_transaction(delete_operation, [delete])

               assert {:error, :invalid_source} =
                        Revisions.record_in_transaction(Ecto.UUID.generate(), [destroy])

               assert {:ok, [%{state: :deleted, resource_revision: 2}] = tombstones} =
                        RevisionProjection.current_in_transaction(document_keys)

               assert {:ok, _} =
                        RevisionProjection.persist_current_in_transaction(
                          document_keys,
                          tombstones
                        )

               operation = Ecto.UUID.generate()

               assert {:ok, %{state: :destroy}} =
                        CMS.Comments.Lifecycle.transition(comment.id, :destroy, operation)

               assert {{:ok, %{^target => 3}}, capture} =
                        SqlCapture.capture(article.id, "comment destroy revision", fn ->
                          Revisions.record_in_transaction(operation, [destroy])
                        end)

               counts = SqlCapture.counts(capture.queries)
               IO.inspect({counts["sql-count"], counts["query-us"]}, label: "评论销毁修订 SQL")

               assert {:ok, %{^target => 3}} =
                        Revisions.record_in_transaction(operation, [destroy])

               assert {:error, :terminal_deleted} =
                        Revisions.record_in_transaction(Ecto.UUID.generate(), [destroy])

               assert {:error, :invalid_source} =
                        Revisions.record_in_transaction(Ecto.UUID.generate(), [
                          resource(article, comment, :edit)
                        ])

               assert {:ok, [%{state: :deleted, resource_revision: 3}] = tombstones} =
                        RevisionProjection.current_in_transaction(document_keys)

               assert {:ok, _} =
                        RevisionProjection.persist_current_in_transaction(
                          document_keys,
                          tombstones
                        )

               {:ok, :done}
             end)
  end

  test "跨社区批次不等待无关范围写锁，仍与实际范围的写锁互斥" do
    [first, second] =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, fixtures} = Repo.transact_result(fn -> {:ok, [start(), start()]} end)
        fixtures
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Enum.each([first, second], &cleanup_fixture/1)
      end)
    end)

    keys = Enum.map([first, second], &article_key/1)

    assert {:ok, :done} =
             Sandbox.unboxed_run(Repo, fn ->
               Repo.transact_result(fn ->
                 assert {:ok, :pass} =
                          MutationLock.admit(
                            [first.article.id],
                            [second.community.id],
                            :binding_write
                          )

                 readers = for order <- [keys, Enum.reverse(keys)], do: project_async(order)

                 for reader <- readers do
                   assert {:ok, [_, _]} = Task.await(reader, 3_000)
                 end

                 {:ok, :done}
               end)
             end)

    assert {:ok, reader} =
             Sandbox.unboxed_run(Repo, fn ->
               Repo.transact_result(fn ->
                 assert {:ok, :pass} =
                          MutationLock.admit(
                            [first.article.id],
                            [first.community.id],
                            :binding_write
                          )

                 reader = project_async(keys)
                 pid = reader.pid
                 assert_receive {:projecting, ^pid}
                 assert Task.yield(reader, 150) == nil
                 {:ok, reader}
               end)
             end)

    assert {:ok, [_, _]} = Task.await(reader, 3_000)
  end

  test "确认时重取当前选版，重建状态阻止提交，缺证整批拒绝" do
    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixture = start()
               comment = create_comment(fixture)
               keys = keys(fixture.article, comment, fixture.binding)

               {{:ok, [article, reply] = rows}, capture} =
                 SqlCapture.capture(fixture.article.id, "current", fn ->
                   RevisionProjection.current_in_transaction(keys)
                 end)

               counts = SqlCapture.counts(capture.queries)
               IO.inspect({counts["sql-count"], counts["query-us"]}, label: "当前两键")

               assert article.state == :active and reply.state == :active
               assert reply.body_version == 1
               assert {:ok, _} = RevisionProjection.persist_current_in_transaction(keys, rows)

               assert {:error, :stale_revision} =
                        RevisionProjection.persist_current_in_transaction(keys, [
                          article,
                          %{reply | plain_text: "旧正文"}
                        ])

               step =
                 Repo.get_by!(SearchRevisionStep,
                   target_type: :comment,
                   target_ref: to_string(comment.id)
                 )

               Repo.delete!(step)

               assert {:error, :missing_revision} =
                        RevisionProjection.persist_current_in_transaction(keys, rows)

               assert Repo.aggregate(
                        from(d in Document, where: d.article_id == ^fixture.article.id),
                        :count
                      ) == 2

               {:ok, :done}
             end)
  end

  test "重建期间拒绝整批写入并回滚来源事务，保留重建标识" do
    state = Repo.get!(IndexState, "artiments")
    Repo.update!(Ecto.Changeset.change(state, state: :rebuilding))

    assert {:error, :index_unavailable} =
             Repo.transact_result(fn ->
               fixture = start()
               keys = [{:article, :post, fixture.article.id, fixture.binding.id}]
               assert {:ok, rows} = RevisionProjection.current_in_transaction(keys)
               send(self(), {:article, fixture.article.id})
               RevisionProjection.persist_current_in_transaction(keys, rows)
             end)

    assert_receive {:article, id}
    refute Repo.exists?(from(d in Document, where: d.article_id == ^id))
    refute Repo.exists?(from(h in SearchRevisionHead, where: h.article_id == ^id))
    assert Repo.get!(IndexState, "artiments").rebuild_id == state.rebuild_id
  end

  test "创建发布只保存最终选版，重放幂等，遗漏或冲突导致原事务回滚" do
    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixture = start()
               %{article: article, binding: binding} = fixture
               public = Repo.get!(ArticlePublic, article.id)

               assert %{revision: 1, snapshot_id: selected} =
                        Repo.get_by!(SearchRevisionStep,
                          target_type: :article,
                          target_ref: article.id
                        )

               assert selected == public.snapshot_id

               assert {:ok, result} =
                        Revisions.record_in_transaction(
                          binding.open_operation_ref,
                          [source(article, :create), scope(article, binding, :open)]
                        )

               assert result == %{
                        {:article, article.id} => 1,
                        {:binding, to_string(binding.id)} => 1
                      }

               assert {:error, :operation_conflict} =
                        Revisions.record_in_transaction(
                          binding.open_operation_ref,
                          [source(article, :publish)]
                        )

               assert {:error, :duplicate_target} =
                        Revisions.record_in_transaction(
                          Ecto.UUID.generate(),
                          [source(article, :publish), source(article, :review)]
                        )

               assert {:error, :missing_creation} =
                        Revisions.record_in_transaction(Ecto.UUID.generate(), [
                          source(article, :create)
                        ])

               assert {:error, :missing_source} =
                        Revisions.record_in_transaction(
                          Ecto.UUID.generate(),
                          [
                            scope(article, binding, :restore)
                            |> Map.put(:scope_ref, 9_223_372_036_854_775_807)
                          ]
                        )

               {:ok, :done}
             end)
  end

  test "真实发布、编辑与回收恢复只推进父文修订" do
    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixture = start()
               %{article: article, community: community, actor: actor, binding: binding} = fixture
               comment = create_comment(fixture)

               copy =
                 Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

               previous = Repo.get!(ArticlePublic, article.id)

               assert {:ok, saved} =
                        CMS.Articles.save_working_copy(
                          article,
                          community,
                          copy.id,
                          %{title: "二次公开"},
                          copy.revision,
                          actor,
                          Ecto.UUID.generate()
                        )

               assert {:ok, _} =
                        CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
                          :last_publish_time,
                          actor,
                          minutes:
                            -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
                        )

               command = Ecto.UUID.generate()

               assert {:ok, _} =
                        CMS.Articles.publish_article(
                          article,
                          community,
                          %{working_copy_id: saved.id, revision: saved.revision},
                          previous.snapshot_id,
                          actor,
                          command
                        )

               assert {:ok, _} =
                        Revisions.record_in_transaction(operation(command), [
                          source(article, :publish)
                        ])

               assert %{snapshot_id: snapshot} =
                        Repo.get_by!(SearchRevisionStep,
                          target_type: :article,
                          target_ref: article.id,
                          revision: 2
                        )

               assert snapshot == Repo.get!(ArticlePublic, article.id).snapshot_id
               refute snapshot == previous.snapshot_id
               keys = keys(article, comment, binding)

               assert {:ok,
                       [
                         %{article_revision: 2, resource_revision: 2},
                         %{article_revision: 2, resource_revision: 1, binding_revision: 1}
                       ]} = RevisionHistory.current_in_transaction(keys)

               assert {:ok, item} = CMS.Articles.trash(article, actor)

               assert {:ok, _} =
                        Revisions.record_in_transaction(Ecto.UUID.generate(), [
                          source(article, :withdraw)
                        ])

               assert %{state: :withdrawn, revision: 3} =
                        Repo.get_by!(SearchRevisionHead,
                          target_type: :article,
                          target_ref: article.id
                        )

               assert {:ok, _} = CMS.Articles.restore_trashed(item.hash_id, actor)

               assert {:ok, _} =
                        Revisions.record_in_transaction(Ecto.UUID.generate(), [
                          source(article, :restore)
                        ])

               assert %{state: :live, snapshot_id: ^snapshot} =
                        Repo.get_by!(SearchRevisionStep,
                          target_type: :article,
                          target_ref: article.id,
                          revision: 4
                        )

               assert {:ok,
                       [%{article_revision: 4}, %{article_revision: 4, resource_revision: 1}]} =
                        RevisionHistory.current_in_transaction(keys)

               {:ok, :done}
             end)
  end

  test "迁出后编辑与删除，旧范围保留关闭前版本，迁回使用新实例" do
    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixture = start()
               %{article: article, community: community, actor: actor, binding: first} = fixture
               {:ok, other} = mock_community(actor)
               comment = create_comment(fixture)
               initial = keys(article, comment, first)
               assert {:ok, old_rows} = RevisionProjection.current_in_transaction(initial)

               assert {:ok, _} =
                        RevisionProjection.persist_current_in_transaction(initial, old_rows)

               assert {:ok, before_move} = RevisionHistory.current_in_transaction(initial)

               assert {:ok, ^before_move} =
                        RevisionHistory.confirm_current_in_transaction(initial, before_move)

               middle = move(fixture, other)

               assert {:error, :scope_mismatch} =
                        RevisionHistory.confirm_current_in_transaction(initial, before_move)

               assert {:error, :scope_mismatch} = RevisionHistory.current_in_transaction(initial)
               assert {:ok, old} = RevisionHistory.history_in_transaction(initial)
               assert Enum.all?(old, &(&1.binding_revision == 2 and &1.resource_revision == 1))
               assert {:ok, _} = RevisionProjection.persist_closed_in_transaction(initial)

               assert {:error, :scope_mismatch} =
                        RevisionProjection.persist_current_in_transaction(initial, old_rows)

               assert [_, _] =
                        Repo.all(
                          from(d in Document,
                            where:
                              d.scope_ref == ^first.id and d.state == :deleted and
                                is_nil(d.plain_text)
                          )
                        )

               updated = %{fixture | community: other, binding: middle}
               command = Ecto.UUID.generate()

               assert {:ok, _} =
                        CMS.Comments.update_comment_result(
                          comment,
                          mock_comment("修改后的正文"),
                          1,
                          actor,
                          command,
                          other.slug
                        )

               assert {:ok, _} =
                        Revisions.record_in_transaction(operation(command), [
                          resource(article, comment, :edit)
                        ])

               later = create_comment(updated)

               assert {:error, :missing_history} =
                        RevisionHistory.history_in_transaction([key(later, first)])

               assert {:ok, ^old} = RevisionHistory.history_in_transaction(initial)

               assert {:ok, [_, %{resource_revision: 2}]} =
                        RevisionHistory.current_in_transaction(keys(article, comment, middle))

               command = Ecto.UUID.generate()

               assert {:ok, _} =
                        CMS.Comments.delete_comment_result(comment, actor, command, other.slug)

               assert {:ok, _} =
                        Revisions.record_in_transaction(operation(command), [
                          resource(article, comment, :delete)
                        ])

               last = move(updated, community)
               assert first.id < middle.id and middle.id < last.id
               assert first.physical_binding_id == last.physical_binding_id

               assert {:ok, [_, %{resource_revision: 3}]} =
                        RevisionHistory.history_in_transaction(keys(article, comment, middle))

               assert {:ok, ^old} = RevisionHistory.history_in_transaction(initial)

               assert {:ok, [_, %{resource_revision: 3, binding_revision: 1}]} =
                        RevisionHistory.current_in_transaction(keys(article, comment, last))

               assert {:error, :scope_mismatch} = RevisionHistory.current_in_transaction(initial)

               assert {:error, :missing_history} =
                        RevisionHistory.history_in_transaction([
                          {:article, :post, Ecto.UUID.generate(), first.id}
                        ])

               assert {:error, :invalid_batch} = RevisionHistory.history_in_transaction([])

               assert {:error, :invalid_batch} =
                        RevisionHistory.history_in_transaction([hd(initial), hd(initial)])

               {:ok, :done}
             end)
  end

  test "终局批量历史在清理后仍按原键读取，查询数有界" do
    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixture = start()
               %{article: article, binding: binding, community: community} = fixture
               comment = create_comment(fixture)
               first = Repo.get!(CMS.Model.Comment, comment.id)

               fields = [
                 :article_id,
                 :author_id,
                 :thread,
                 :inserted_at,
                 :updated_at,
                 :meta,
                 :emotions
               ]

               rows =
                 for n <- 1..99 do
                   Map.merge(Map.take(first, fields), %{
                     inner_id: first.inner_id + n,
                     floor: first.floor + n
                   })
                 end

               {99, comments} = Repo.insert_all(CMS.Model.Comment, rows, returning: [:id])

               for model <- [CMS.Model.CommentBody, CMS.Model.CommentLifecycle] do
                 row = Repo.get_by!(model, comment_id: first.id)
                 fields = model.__schema__(:fields) -- [:id, :comment_id]

                 rows =
                   for item <- comments, do: Map.put(Map.take(row, fields), :comment_id, item.id)

                 {99, _} = Repo.insert_all(model, rows)
               end

               assert {:ok, _} =
                        Revisions.record_in_transaction(
                          Ecto.UUID.generate(),
                          Enum.map(comments, &resource(article, &1, :create))
                        )

               keys = for item <- [comment | comments], do: key(item, binding)
               lifecycle = Repo.get_by!(CMS.Model.ArticleLifecycle, article_id: article.id)
               operation = Ecto.UUID.generate()

               assert {:ok, _} =
                        CMS.Articles.Lifecycle.transition(article, :destroy, lifecycle.version)

               assert {:ok, :retained} =
                        CMS.Articles.RetainedHistory.remove_workspace(
                          article,
                          community.id,
                          operation
                        )

               assert %{close_operation_ref: ^operation, close_reason: :purge} =
                        Repo.get!(BindingInstance, binding.id)

               assert {:ok, _} =
                        Revisions.record_in_transaction(
                          operation,
                          [scope(article, binding, :close), source(article, :destroy)]
                        )

               refute Repo.get(CMS.Model.ArticleBinding, binding.physical_binding_id)
               assert {:error, :scope_mismatch} = RevisionHistory.current_in_transaction(keys)

               for count <- [1, 10, 50, 100] do
                 selected = Enum.take(keys, count)

                 {{:ok, evidence}, capture} =
                   SqlCapture.capture(article.id, "history", fn ->
                     RevisionHistory.history_in_transaction(selected)
                   end)

                 counts = SqlCapture.counts(capture.queries)
                 assert counts["sql-count"] == 2
                 assert Enum.map(evidence, & &1.resource_ref) == Enum.map(selected, &elem(&1, 2))

                 assert Enum.all?(
                          evidence,
                          &(&1.close_reason == :purge and &1.article_revision == 2 and
                              &1.binding_revision == 2 and &1.resource_revision == 1)
                        )

                 IO.inspect({count, counts["sql-count"], counts["query-us"]}, label: "历史")
               end

               assert {:error, :invalid_batch} =
                        RevisionHistory.history_in_transaction([hd(keys) | keys])

               assert {:ok, _} = RevisionProjection.persist_closed_in_transaction(keys)

               {:ok, :done}
             end)
  end

  test "同一父文不同评论共用父头读锁，真实编辑前后对照" do
    {fixture, comments} =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, result} =
          Repo.transact_result(fn ->
            slug = "scope-" <> String.slice(Ecto.UUID.generate(), 0, 12)
            login = "user" <> String.replace(slug, "-", "")

            {:ok, actor} =
              db_insert(:user, login: login, nickname: login, email: login <> "@example.org")

            {:ok, community} = mock_community(actor, %{slug: slug, title: slug, aka: slug})
            fixture = register(mock_article(:post, community, actor))
            {:ok, {fixture, [create_comment(fixture), create_comment(fixture)]}}
          end)

        result
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        cleanup_fixture(fixture)
      end)
    end)

    before = timed_edits(fixture, comments, 1, false)
    after_write = timed_edits(fixture, comments, 2, true)
    IO.inspect({before, after_write}, label: "双评论真实编辑耗时 μs")

    # 只测证据层，两个不同目标已分别持有同一父文的共享准入。
    parent = self()

    tasks =
      for comment <- comments do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transact_result(fn ->
              assert {:ok, :pass} =
                       MutationLock.admit(
                         [fixture.article.id],
                         [fixture.community.id],
                         :shared
                       )

              assert {:ok, :pass} = MutationLock.lock_comment(comment.id, :exclusive)

              assert {:ok, _} =
                       Revisions.record_in_transaction(
                         Ecto.UUID.generate(),
                         [resource(fixture.article, comment, :review)]
                       )

              send(parent, {:ready, comment.id})

              receive do
                :finish -> {:ok, :done}
              after
                5_000 -> {:error, :timeout}
              end
            end)
          end)
        end)
      end

    try do
      for _ <- tasks, do: assert_receive({:ready, _}, 3_000)
    after
      for task <- tasks, do: send(task.pid, :finish)
    end

    for task <- tasks, do: assert({:ok, :done} = Task.await(task, 5_000))

    assert {:ok, [a, b]} =
             Sandbox.unboxed_run(Repo, fn ->
               Repo.transact_result(fn ->
                 RevisionHistory.current_in_transaction(
                   Enum.map(comments, &key(&1, fixture.binding))
                 )
               end)
             end)

    assert a.resource_revision == 3 and b.resource_revision == 3
    assert a.article_revision == 1 and b.article_revision == 1
  end

  test "来源操作失败回滚身份、Head 与 Step" do
    marker = Ecto.UUID.generate()

    assert {:error, :cancelled} =
             Repo.transact_result(fn ->
               fixture = start()
               send(self(), {marker, fixture.article.id})
               {:error, :cancelled}
             end)

    assert_receive {^marker, id}
    refute Repo.exists?(from(h in SearchRevisionHead, where: h.article_id == ^id))
    refute Repo.exists?(from(h in SearchRevisionStep, where: h.article_id == ^id))
    refute Repo.exists?(from(i in BindingInstance, where: i.article_id == ^id))
  end

  defp timed_edits(fixture, comments, version, track?) do
    tasks =
      for comment <- comments do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            {elapsed, result} =
              :timer.tc(fn ->
                Repo.transact_result(fn ->
                  command = Ecto.UUID.generate()

                  assert {:ok, _} =
                           CMS.Comments.update_comment_result(
                             comment,
                             mock_comment("并发正文 #{comment.id} #{version}"),
                             version,
                             fixture.actor,
                             command,
                             fixture.community.slug
                           )

                  if track? do
                    assert {:ok, _} =
                             Revisions.record_in_transaction(
                               operation(command),
                               [resource(fixture.article, comment, :edit)]
                             )
                  end

                  {:ok, :done}
                end)
              end)

            assert result == {:ok, :done}
            elapsed
          end)
        end)
      end

    Enum.map(tasks, &Task.await(&1, 10_000))
  end

  defp project_async(keys) do
    parent = self()

    Task.async(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.transact_result(fn ->
          send(parent, {:projecting, self()})
          RevisionProjection.current_in_transaction(keys)
        end)
      end)
    end)
  end

  defp cleanup_fixture(fixture) do
    id = fixture.article.id
    Repo.delete_all(from(s in SearchRevisionStep, where: s.article_id == ^id))
    Repo.delete_all(from(h in SearchRevisionHead, where: h.article_id == ^id))
    assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(fixture.community.slug)
    Repo.delete_all(from(i in BindingInstance, where: i.article_id == ^id))
  end

  defp start, do: register(mock_article(:post))

  defp register({community, article, _, actor}) do
    created = Repo.get_by!(CMS.Model.ArticleEvent, article_id: article.id, type: :create)
    binding = instance(article, community)
    assert binding.open_operation_ref == created.operation_ref

    assert {:ok, _} =
             Revisions.record_in_transaction(
               binding.open_operation_ref,
               [source(article, :create), scope(article, binding, :open)]
             )

    %{community: community, article: article, binding: binding, actor: actor}
  end

  defp create_comment(%{article: article, community: community, actor: actor}) do
    command = Ecto.UUID.generate()

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id, community_id: community.id).inner_id,
        mock_comment("真实来源"),
        actor,
        command
      )

    assert {:ok, _} =
             Revisions.record_in_transaction(operation(command), [
               resource(article, comment, :create)
             ])

    comment
  end

  defp move(%{article: article, community: from, binding: old, actor: actor}, destination) do
    command = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.move_article(from, destination, article.id, [], actor, command)

    operation = operation(command)
    fresh = instance(article, destination)
    assert fresh.open_operation_ref == operation

    assert %{close_operation_ref: ^operation, close_reason: :move} =
             Repo.get!(BindingInstance, old.id)

    assert {:ok, _} =
             Revisions.record_in_transaction(
               operation,
               [scope(article, old, :close), scope(article, fresh, :open)]
             )

    fresh
  end

  defp operation(command), do: Repo.get_by!(CommandReceipt, command_id: command).operation_ref

  defp instance(article, community) do
    physical =
      Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id, community_id: community.id)

    assert {:ok, [instance]} =
             CMS.Articles.BindingInstances.resolve_active_scopes_in_transaction([physical])

    instance
  end

  defp source(article, action) do
    %{target_type: :article, article_id: article.id, thread: article.thread, action: action}
  end

  defp resource(article, comment, action) do
    %{
      target_type: :comment,
      article_id: article.id,
      thread: article.thread,
      action: action,
      comment_id: comment.id
    }
  end

  defp scope(article, binding, action) do
    %{
      target_type: :binding,
      article_id: article.id,
      thread: article.thread,
      action: action,
      scope_ref: binding.id
    }
  end

  defp key(comment, binding), do: {:comment, :post, Integer.to_string(comment.id), binding.id}

  defp article_key(fixture), do: {:article, :post, fixture.article.id, fixture.binding.id}

  defp keys(article, comment, binding) do
    [{:article, :post, article.id, binding.id}, key(comment, binding)]
  end
end
