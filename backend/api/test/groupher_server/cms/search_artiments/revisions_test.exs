Code.require_file("../../../performance/search_s1/engine.exs", __DIR__)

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
    PostPublication,
    SearchRevisionHead,
    SearchRevisionStep
  }

  alias Search.Model.{Document, IndexState}

  setup tags do
    :ok = Sandbox.checkout(Repo)

    if tags[:rebuild_fixture] do
      # 全库维护用例在自己的 Sandbox 快照内从空索引及来源实例开始。
      Repo.delete_all(Document)
      Repo.delete_all(PostPublication)
      Repo.delete_all(BindingInstance)
    end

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
               comment = create_comment(first)
               keys = [key(comment, first.binding) | Enum.reverse(keys)]

               before = shared_lock_keys()

               {{:ok, rows}, initial} =
                 SqlCapture.capture(first.article.id, "batch project", fn ->
                   RevisionProjection.current_in_transaction(keys)
                 end)

               {{:ok, _}, confirmation} =
                 SqlCapture.capture(first.article.id, "batch confirm", fn ->
                   RevisionProjection.persist_current_in_transaction(keys, rows)
                 end)

               expected =
                 for fixture <- fixtures,
                     identity <- [
                       "article_binding:#{fixture.article.id}:#{fixture.community.id}",
                       MutationLock.key(fixture.community, :post, fixture.article.id)
                     ],
                     into: MapSet.new() do
                   <<class_id::32, object_id::32, _::binary>> = :crypto.hash(:sha256, identity)
                   {class_id, object_id}
                 end

               <<class_id::32, object_id::32, _::binary>> =
                 :crypto.hash(:sha256, "comment_lifecycle:#{comment.id}")

               expected = MapSet.put(expected, {class_id, object_id})
               held = shared_lock_keys()
               assert MapSet.subset?(expected, held)
               assert MapSet.difference(held, before) == MapSet.difference(expected, before)

               for capture <- [initial, confirmation] do
                 assert [scoped] =
                          Enum.filter(
                            capture.queries,
                            &String.contains?(
                              &1.normalizedSql,
                              "pg_try_advisory_xact_lock_shared"
                            )
                          )

                 assert scoped.rows == length(fixtures)
               end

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
        {:ok, fixtures} =
          Repo.transact_result(fn -> {:ok, [isolated_start(), isolated_start()]} end)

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

  @tag :rebuild_fixture
  test "后续批次缺证原子回滚，补证后无来源 advisory lock 地重建" do
    assert {:ok, {first, second, row}} =
             Repo.transact_result(fn ->
               first = start()
               second = start()
               comment = create_comment(first)

               [_, _, row] =
                 index([article_key(first), key(comment, first.binding), article_key(second)])

               {:ok, {first, second, row}}
             end)

    before = active_snapshot([first, second])
    previous = Repo.get!(IndexState, "artiments").rebuild_id
    id = second.article.id

    evidence =
      from(s in SearchRevisionStep, where: s.target_type == :article and s.target_ref == ^id)

    assert {1, _} = Repo.update_all(evidence, set: [snapshot_id: Ecto.UUID.generate()])
    assert {:error, :source_mismatch} = Search.Rebuild.run(1)
    assert Repo.get!(IndexState, "artiments").rebuild_id == previous
    assert active_snapshot([first, second]) == before
    assert {1, _} = Repo.update_all(evidence, set: [snapshot_id: row.snapshot_id])

    previous_attribution = System.get_env("SCENARIO_SQL_ATTRIBUTION")
    System.put_env("SCENARIO_SQL_ATTRIBUTION", "1")

    {{:ok, %{active_count: 3, rebuild_id: next}}, capture} =
      try do
        SqlCapture.capture(first.article.id, "rebuild from scratch", fn ->
          Search.Rebuild.run(1)
        end)
      after
        case previous_attribution do
          nil -> System.delete_env("SCENARIO_SQL_ATTRIBUTION")
          value -> System.put_env("SCENARIO_SQL_ATTRIBUTION", value)
        end
      end

    counts = SqlCapture.counts(capture.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "重建两实例")

    assert Enum.any?(
             capture.queries,
             &String.contains?(&1.normalizedSql, "FOR UPDATE SKIP LOCKED")
           )

    refute Enum.any?(capture.queries, &String.contains?(&1.normalizedSql, "advisory_xact_lock"))
    refute next == previous
    assert active_snapshot([first, second]) == before
  end

  test "索引维护与增量写入互斥，冲突立即让出来源锁" do
    parent = self()

    assert {:ok, rows} =
             Repo.transact_result(fn ->
               RevisionProjection.current_in_transaction([article_key(start())])
             end)

    for {lock, action} <- [
          {"FOR SHARE", fn -> Search.Rebuild.run() end},
          {"FOR UPDATE", fn -> Search.persist_documents(rows) end}
        ] do
      owner =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transact_result(fn ->
              query = from(s in IndexState, where: s.index_name == "artiments")

              query =
                if lock == "FOR SHARE",
                  do: lock(query, "FOR SHARE"),
                  else: lock(query, "FOR UPDATE")

              Repo.one!(query)
              send(parent, {:index_locked, self()})
              assert_receive :release, 5_000
              {:ok, :released}
            end)
          end)
        end)

      pid = owner.pid
      assert_receive {:index_locked, ^pid}, 5_000
      assert {:error, :index_unavailable} = action.()
      send(pid, :release)
      assert {:ok, :released} = Task.await(owner)
    end
  end

  @tag :rebuild_fixture
  test "停机重建前后直接使用 S1 排名查询，撤回、重发和评论终局按完整键验证" do
    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixture = start()
               %{article: article, community: community, actor: actor, binding: binding} = fixture
               comment = create_comment(fixture)
               [article_key, comment_key] = keys(article, comment, binding)
               keys = [article_key, comment_key]

               publish_for_rebuild(fixture, "Docker 安装教程")
               assert_rebuild(fixture, keys, 2, 1, "docker 安装教程", [comment_key])

               publish_for_rebuild(fixture, "Kubernetes 安装教程")
               assert_rebuild(fixture, keys, 3, 1, "kubernetes 安装教程", [comment_key])

               assert {:ok, item} = CMS.Articles.trash(article, actor)

               assert {:ok, _} =
                        Revisions.record_in_transaction(Ecto.UUID.generate(), [
                          source(article, :withdraw)
                        ])

               assert_rebuild(fixture, keys, 4, 1, nil, [])

               assert {:ok, _} = CMS.Articles.restore_trashed(item.hash_id, actor)

               assert {:ok, _} =
                        Revisions.record_in_transaction(Ecto.UUID.generate(), [
                          source(article, :restore)
                        ])

               assert_rebuild(fixture, keys, 5, 1, "kubernetes 安装教程", [comment_key])

               assert {:ok, old_rows} = RevisionProjection.current_in_transaction(keys)
               command = Ecto.UUID.generate()

               assert {:ok, _} =
                        CMS.Comments.delete_comment_result(
                          comment,
                          actor,
                          command,
                          community.slug
                        )

               assert {:ok, _} =
                        Revisions.record_in_transaction(operation(command), [
                          resource(article, comment, :delete)
                        ])

               assert_rebuild(fixture, keys, 5, 2, "kubernetes 安装教程", [])

               assert {:error, :stale_revision} =
                        RevisionProjection.persist_current_in_transaction(keys, old_rows)

               assert %{state: :deleted, plain_text: nil} =
                        Repo.get_by!(Document, scope_ref: binding.id, type: :comment)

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

               assert {:ok, _} =
                        Revisions.record_in_transaction(operation, [
                          scope(article, binding, :close),
                          source(article, :destroy)
                        ])

               assert {:ok, _} = RevisionProjection.persist_closed_in_transaction(keys)
               words = for word <- ["docker", "kubernetes", "安装教程", "真实来源"], do: {word, []}
               assert_s1_hits(community.ref, words)
               assert_rebuilt_keys(fixture, [])
               assert_s1_hits(community.ref, words)

               assert {:error, :scope_mismatch} =
                        RevisionProjection.persist_current_in_transaction(keys, old_rows)

               {:ok, :done}
             end)
  end

  @tag :rebuild_fixture
  test "双绑定、解绑与平台审核按原实例保留终局，只恢复仍有资格的评论" do
    assert {:ok, :done} =
             Repo.transact_result(fn ->
               fixture = start()
               %{article: article, community: community, actor: actor, binding: binding} = fixture
               {:ok, other} = mock_community(actor)

               for site <- [community, other] do
                 assert {:ok, _} =
                          GroupherServer.Test.PassportFixture.grant_community(actor, site.slug, %{
                            "article.mirror" => true,
                            "article.unmirror" => true
                          })
               end

               assert {:ok, _} =
                        CMS.mirror_article(
                          other,
                          article.id,
                          [],
                          actor,
                          community,
                          Ecto.UUID.generate()
                        )

               mirror = instance(article, other)

               assert {:ok, _} =
                        Revisions.record_in_transaction(mirror.open_operation_ref, [
                          scope(article, mirror, :open)
                        ])

               comment = create_comment(fixture)
               [article_key, comment_key] = home = keys(article, comment, binding)
               mirrored = keys(article, comment, mirror)
               old = index(home ++ mirrored)
               assert_rebuilt_keys(fixture, home ++ mirrored)

               assert {:ok, _} =
                        CMS.unmirror_article(other, article.id, actor, Ecto.UUID.generate())

               closed = Repo.get!(BindingInstance, mirror.id)

               assert {:ok, _} =
                        Revisions.record_in_transaction(closed.close_operation_ref, [
                          scope(article, mirror, :close)
                        ])

               assert {:ok, _} = RevisionProjection.persist_closed_in_transaction(mirrored)
               assert_rebuilt_keys(fixture, home)

               assert {:error, :scope_mismatch} =
                        RevisionProjection.persist_current_in_transaction(home ++ mirrored, old)

               lifecycle = Repo.get_by!(CMS.Model.CommentLifecycle, comment_id: comment.id)
               apply = Ecto.UUID.generate()

               assert {:ok, block} =
                        CMS.Comments.Lifecycle.apply_review_block(lifecycle, %{
                          operation_ref: apply,
                          scope_key: "platform",
                          type: :manual_hold,
                          source_ref: Ecto.UUID.generate(),
                          source: :human,
                          applied_at: DateTime.utc_now(:second)
                        })

               assert {:ok, _} =
                        Revisions.record_in_transaction(apply, [
                          resource(article, comment, :review)
                        ])

               index(home)
               assert_rebuilt_keys(fixture, [article_key])

               release = Ecto.UUID.generate()

               assert {:ok, :pass} =
                        CMS.Comments.Lifecycle.end_review_blocks(
                          lifecycle,
                          "platform",
                          [block.id],
                          release,
                          "resolved"
                        )

               assert {:ok, _} =
                        Revisions.record_in_transaction(release, [
                          resource(article, comment, :review)
                        ])

               index(home)
               assert_rebuilt_keys(fixture, [article_key, comment_key])

               assert Repo.aggregate(
                        from(d in Document,
                          where: d.scope_ref == ^mirror.id and d.state == :deleted
                        ),
                        :count
                      ) == 2

               {:ok, :done}
             end)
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

               ctx = closed_context(first)

               [article_key, old_comment] = initial
               page = %{scope_ref: first.id, after: nil, limit: 1}

               assert {:ok, [^article_key]} =
                        RevisionHistory.scan_closed_in_transaction(page, ctx)

               assert {:ok, [^old_comment]} =
                        RevisionHistory.scan_closed_in_transaction(
                          %{page | after: article_key},
                          ctx
                        )

               assert {:ok, []} =
                        RevisionHistory.scan_closed_in_transaction(
                          %{page | after: old_comment},
                          ctx
                        )

               assert {:error, :invalid_scope} =
                        RevisionHistory.scan_closed_in_transaction(page, %{
                          ctx
                          | communities: [other.ref]
                        })

               assert {:error, :invalid_scope} =
                        RevisionHistory.scan_closed_in_transaction(page, %{ctx | actor: actor})

               assert {:error, :invalid_scope} =
                        RevisionHistory.scan_closed_in_transaction(page, %{ctx | entry: :list})

               assert {:error, :invalid_scope} =
                        RevisionHistory.scan_closed_in_transaction(page, %{
                          ctx
                          | index_scopes: %{}
                        })

               wrong =
                 put_in(
                   ctx.index_scopes[first.id].physical_binding_id,
                   first.physical_binding_id + 1
                 )

               assert {:error, :invalid_scope} =
                        RevisionHistory.scan_closed_in_transaction(page, wrong)

               assert {:error, :invalid_key} =
                        RevisionHistory.scan_closed_in_transaction(
                          %{page | after: key(later, middle)},
                          ctx
                        )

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

  @tag :rebuild_fixture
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

               page = %{scope_ref: binding.id, after: nil, limit: 100}

               ctx = closed_context(binding)

               {{:ok, first_page}, capture} =
                 SqlCapture.capture(article.id, "closed scan", fn ->
                   RevisionHistory.scan_closed_in_transaction(page, ctx)
                 end)

               counts = SqlCapture.counts(capture.queries)
               assert counts["sql-count"] == 2
               IO.inspect({counts["sql-count"], counts["query-us"]}, label: "历史枚举")
               assert first_page == [article_key(fixture) | Enum.take(keys, 99)]

               assert {:ok, [last]} =
                        RevisionHistory.scan_closed_in_transaction(
                          %{page | after: List.last(first_page)},
                          ctx
                        )

               assert last == List.last(keys)

               assert {:ok, []} =
                        RevisionHistory.scan_closed_in_transaction(%{page | after: last}, ctx)

               output =
                 ExUnit.CaptureIO.capture_io(fn ->
                   Mix.Tasks.Search.Rebuild.run(["--offline"])
                 end)

               assert output =~ "active_count=0"
               assert SearchS1.Engine.fetch_index("真实来源", [community.ref], 10) == []

               assert Repo.aggregate(
                        from(d in Document,
                          where: d.scope_ref == ^binding.id and d.state == :deleted
                        ),
                        :count
                      ) == 101

               {:ok, :done}
             end)
  end

  test "同一父文不同评论共用父头读锁，真实编辑前后对照" do
    {fixture, comments} =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, result} =
          Repo.transact_result(fn ->
            fixture = isolated_start()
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

  defp shared_lock_keys do
    Repo.all(
      from(l in "pg_locks",
        where: l.pid == fragment("pg_backend_pid()") and l.locktype == "advisory",
        where: l.granted and l.mode == "ShareLock" and l.objsubid == 1,
        select: {fragment("?::bigint", l.classid), fragment("?::bigint", l.objid)}
      )
    )
    |> MapSet.new()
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

  defp isolated_start do
    slug = "scope-" <> String.slice(Ecto.UUID.generate(), 0, 12)
    login = "user" <> String.replace(slug, "-", "")

    {:ok, actor} = db_insert(:user, login: login, nickname: login, email: login <> "@example.org")
    {:ok, community} = mock_community(actor, %{slug: slug, title: slug, aka: slug})
    register(mock_article(:post, community, actor))
  end

  defp closed_context(instance) do
    scope = Map.take(instance, [:article_id, :community_ref, :physical_binding_id])

    %Search.Ctx{
      registry: %{},
      entry: :index,
      purpose: :index,
      actor: nil,
      communities: [instance.community_ref],
      index_scopes: %{instance.id => Map.put(scope, :thread, :post)}
    }
  end

  defp index(keys) do
    assert {:ok, rows} = RevisionProjection.current_in_transaction(keys)
    assert {:ok, _} = RevisionProjection.persist_current_in_transaction(keys, rows)
    rows
  end

  defp active_snapshot(fixtures) do
    ids = Enum.map(fixtures, & &1.article.id)

    from(d in Document,
      where: d.article_id in ^ids and d.state == :active,
      order_by: ^Document.key_fields()
    )
    |> Repo.all()
    |> Enum.map(&Map.drop(Map.from_struct(&1), [:__meta__, :inserted_at, :updated_at]))
  end

  defp assert_rebuilt_keys(fixture, expected) do
    snapshot = active_snapshot([fixture])
    keys = Enum.map(snapshot, &{&1.type, &1.thread, &1.resource_ref, &1.scope_ref})
    assert Enum.sort(keys) == Enum.sort(expected)
    assert {:ok, %{active_count: count}} = Search.Rebuild.run(2)
    assert count == length(expected)
    assert active_snapshot([fixture]) == snapshot
  end

  defp publish_for_rebuild(%{article: article, actor: actor, community: community}, title) do
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    public = Repo.get!(ArticlePublic, article.id)
    attrs = %{title: title, body_bag: mock_body_bag(mock_comment("部署说明").json)}

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               copy.id,
               attrs,
               copy.revision,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
               :last_publish_time,
               actor,
               minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
             )

    command = Ecto.UUID.generate()
    source = %{working_copy_id: saved.id, revision: saved.revision}

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               community,
               source,
               public.snapshot_id,
               actor,
               command
             )

    assert {:ok, _} =
             Revisions.record_in_transaction(operation(command), [source(article, :publish)])
  end

  defp assert_rebuild(fixture, [article_key, _] = keys, parent, reply, title, comments) do
    index(keys)
    article_hits = if title, do: [article_key], else: []
    expected = article_hits ++ comments
    incremental = active_snapshot([fixture])
    assert Enum.map(incremental, &{&1.type, &1.thread, &1.resource_ref, &1.scope_ref}) == expected

    for row <- incremental do
      assert row.community_ref == fixture.community.ref
      assert row.binding_revision == 1
      assert row.article_revision == parent

      case row.type do
        :article ->
          assert row.resource_revision == parent
          assert row.title == title and row.plain_text == "部署说明"

        :comment ->
          assert row.resource_revision == reply
          assert row.plain_text == "真实来源"
      end
    end

    words = [
      {"docker", if(title == "docker 安装教程", do: article_hits, else: [])},
      {"kubernetes", if(title == "kubernetes 安装教程", do: article_hits, else: [])},
      {"安装教程", article_hits},
      {"真实来源", comments}
    ]

    assert_s1_hits(fixture.community.ref, words)
    previous = Repo.get!(IndexState, "artiments").rebuild_id
    assert {:ok, %{active_count: count, rebuild_id: next}} = Search.Rebuild.run(1)
    assert count == length(expected)
    refute next == previous
    assert active_snapshot([fixture]) == incremental
    assert_s1_hits(fixture.community.ref, words)
  end

  defp assert_s1_hits(community, words) do
    for {word, expected} <- words do
      hits = SearchS1.Engine.fetch_index(word, [community], 10)

      assert Enum.map(hits, fn {_, type, thread, resource, scope, _} ->
               {type, thread, resource, scope}
             end) == expected
    end
  end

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
