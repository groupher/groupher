defmodule GroupherServer.Search.SwitchProofTest do
  @moduledoc "用正式 Search 和审核装配演练写权切换、停流恢复及统计回读。"

  use GroupherServer.TestMate, async: false

  # 接管与重建检查整库，演练只能在独立新库启用。
  @moduletag :search_cutover

  alias GroupherServer.{CMS, EventHub, Performance, Repo, Search}
  alias CMS.Interactions.Model.ConsumerProgress

  alias CMS.Model.{
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    Comment,
    CommentLifecycle,
    CommandReceipt,
    CommunityAdmin,
    SearchRevisionStep
  }

  alias EventHub.Model.{Event, WorkItem}
  alias Search.IndexOwnership
  alias Search.Model.Document

  @target %{
    provider: "isolated",
    account: "switch-proof",
    environment: "test",
    index: "artiments"
  }
  @root_events ~w(article.published article.updated article.visibility_changed article.review_changed)
  @fields ~w(type thread scope_ref article_id resource_ref community_ref snapshot_id title plain_text body_version body_hash state article_revision binding_revision resource_revision)a

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})

    keys = [
      :event_hub_live_scopes,
      :search_writer_target,
      :post_comment_joint,
      :direct_preferences
    ]

    previous = for key <- keys, do: {key, Application.fetch_env(:groupher_server, key)}
    sql_attribution = System.get_env("SCENARIO_SQL_ATTRIBUTION")
    System.put_env("SCENARIO_SQL_ATTRIBUTION", "1")

    on_exit(fn ->
      for {key, value} <- previous do
        case value do
          {:ok, saved} -> Application.put_env(:groupher_server, key, saved)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end

      case sql_attribution do
        nil -> System.delete_env("SCENARIO_SQL_ATTRIBUTION")
        saved -> System.put_env("SCENARIO_SQL_ATTRIBUTION", saved)
      end

      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:search, :review])
    registry = EventHub.install_registry!()
    assert {:ok, ^registry} = EventHub.live_registry(:search)
    assert {:ok, ^registry} = EventHub.live_registry(:review)
    assert %{execution: :runner} = registry.listeners.artiment_search
    assert %{execution: :handoff} = registry.listeners.review_handoff

    assert {:ok, %{mode: :legacy}} = IndexOwnership.bind(@target, operation())
    configure_writer(1)

    assert {:ok, attempt} =
             Repo.transact_result(fn ->
               IndexOwnership.prepare(@target, 1, operation(), "old", :upsert, %{
                 keys: ["original"]
               })
             end)

    assert {:ok, %{mode: :draining}} = IndexOwnership.freeze(@target, 1, operation())

    %{registry: registry, attempt: attempt}
  end

  test "四线程全量对账、独占投影、实时统计及停流恢复", %{registry: registry, attempt: attempt} do
    {post, blog, changelog, doc} =
      [:post, :blog, :changelog, :doc]
      |> Enum.map(&publish_fixture/1)
      |> List.to_tuple()

    fixtures = [post | Enum.map([blog, changelog, doc], &with_comment/1)]
    ids = Enum.map(fixtures, & &1.article.id)
    unrelated = publish_fixture(:post)
    unrelated_ids = [unrelated.article.id]
    assert {:error, :legacy_pending} = IndexOwnership.take_over(@target, 1, operation())

    review = review_request(post, registry)
    settle_legacy_roots(ids)
    settle_search_sources(registry, ids)
    settle_legacy_roots(unrelated_ids)
    settle_search_sources(registry, unrelated_ids)

    assert {:ok, registry_for_query} = Search.registry([Search.ArticleIndex])
    ctx = query_ctx(post.site, registry_for_query)
    input = query(:post)
    assert {:ok, %{errors: [_ | _]}} = graphql_search(post.site)
    assert {:error, :source_unavailable} = Search.run_owned_articles(input, ctx, nil)

    {status, drain_sql} =
      Performance.SqlCapture.capture(post.site.ref, "接管待办清点", &IndexOwnership.drain_status/0)

    assert {:ok, %{attempts: %{prepared: true}}} = status
    assert drain_sql.queries != []
    assert Enum.all?(drain_sql.queries, &(&1.verb == "SELECT"))
    IO.inspect(Performance.SqlCapture.counts(drain_sql.queries), label: "接管待办 SQL")
    assert {:error, :legacy_pending} = IndexOwnership.take_over(@target, 1, operation())
    assert {:ok, sending} = IndexOwnership.start(@target, attempt)
    assert {:ok, %{attempts: %{unknown: true}}} = IndexOwnership.drain_status()
    assert {:error, :legacy_pending} = IndexOwnership.take_over(@target, 1, operation())
    assert {:error, :stale_search_attempt} = IndexOwnership.start(@target, attempt)
    assert {:ok, submitted} = IndexOwnership.submitted(@target, sending, "original-task")
    assert {:ok, %{attempts: %{submitted: true}}} = IndexOwnership.drain_status()
    assert {:error, :legacy_pending} = IndexOwnership.take_over(@target, 1, operation())
    assert {:ok, confirmed} = IndexOwnership.confirmed(@target, submitted, "original-task")
    assert confirmed.request_digest == attempt.request_digest

    assert {:ok, %{mode: :owned, generation: 2}} =
             IndexOwnership.take_over(@target, 1, operation())

    configure_writer(2)

    assert {:ok, %{attempts: %{prepared: false, submitted: false, unknown: false}}} =
             IndexOwnership.drain_status()

    assert {:error, :search_writer_mismatch} =
             IndexOwnership.confirmed(@target, submitted, "original-task")

    assert {:error, :legacy_frozen} = CMS.SearchArtiments.upsert([])
    assert {:error, :legacy_frozen} = CMS.SearchArtiments.delete([])
    assert {:error, :legacy_frozen} = CMS.SearchArtiments.update_metrics([])
    assert {:ok, 0} = CMS.Interactions.Consumers.Publications.enqueue_due_reconciliations()

    incremental = documents(ids)
    unrelated_documents = documents(unrelated_ids)
    assert map_size(incremental) == 7
    assert incremental == authority_documents(fixtures)
    assert_topic_version(post, incremental)
    assert map_size(unrelated_documents) == 1
    assert unrelated_documents == authority_documents([unrelated])

    assert {:ok, %{data: %{"searchOwnedArticles" => %{"endCursor" => before_rebuild}}}} =
             graphql_search(post.site)

    assert is_binary(before_rebuild)

    old_version = Search.PgArticles.version()
    assert is_binary(old_version)
    assert {:ok, %{rebuild_id: version}} = Search.Rebuild.run(2)
    assert version != old_version

    assert {:ok, %{errors: [%{extensions: %{code: "SEARCH_CURSOR_EXPIRED"}}]}} =
             graphql_search(post.site, before_rebuild)

    assert Search.PgArticles.version() == version
    assert documents(ids) == incremental
    assert documents(unrelated_ids) == unrelated_documents

    page = %{cursor: %{first: 1}}
    assert {:ok, %{end_cursor: shadow_cursor}} = Search.run(input, ctx, page)

    assert {:error, :cursor_query_mismatch} =
             Search.run_owned_articles(input, ctx, %{cursor: %{first: 1, after: shadow_cursor}})

    configure_writer(1)
    assert {:error, :source_unavailable} = Search.suggest_owned_articles(input, ctx)
    configure_writer(2)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:review])
    EventHub.install_registry!()
    assert {:ok, %{errors: [_ | _]}} = graphql_search(post.site)
    assert {:error, :source_unavailable} = Search.run_owned_articles(input, ctx, nil)
    Application.put_env(:groupher_server, :event_hub_live_scopes, [:search, :review])
    EventHub.install_registry!()

    assert {:error, :capability_unavailable} =
             Search.run_owned_articles(input, %{ctx | purpose: :index}, nil)

    expired = %{ctx | deadline: System.monotonic_time(:millisecond) - 1}
    assert {:error, :budget_exceeded} = Search.run_owned_articles(input, expired, nil)

    assert {:ok, %{end_cursor: owned_cursor}} = Search.run_owned_articles(input, ctx, page)
    assert_live_result(input, ctx, post.article.id, 0, 0)
    post_id = post.article.id

    assert {:ok,
            %{
              data: %{
                "searchOwnedArticles" => %{
                  "entries" => [%{"id" => ^post_id, "upvotesCount" => 0, "commentsCount" => 0}],
                  "endCursor" => graphql_cursor
                }
              }
            }} = graphql_search(post.site)

    assert is_binary(graphql_cursor)
    assert_text_highlight(post.site)
    assert_text_highlight(post.site, "alert(1)")

    for fixture <- fixtures do
      assert_detail_path(fixture)
    end

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               post.site,
               :post,
               post.article.inner_id,
               mock_comment("统计和正文分开"),
               post.actor,
               operation()
             )

    assert {:ok, _} = CMS.Interactions.upvote(post.article, post.actor, operation())
    GroupherServer.Test.PostUpvoteFixture.project!(post.article)
    assert documents(ids) == incremental

    {_, sample} =
      Performance.SqlCapture.capture(post.site.ref, "接管后的统计回读", fn ->
        assert_live_result(input, ctx, post.article.id, 1, 1)
      end)

    assert Enum.count(sample.queries, &(&1.normalizedSql =~ "article_stats")) >= 1
    assert Enum.all?(sample.queries, &(&1.verb == "SELECT"))
    IO.inspect(Performance.SqlCapture.counts(sample.queries), label: "切换查询 SQL")

    refute Repo.exists?(
             from(p in ConsumerProgress, where: p.consumer == "search" and p.target_ref in ^ids)
           )

    assert {:ok, %{mode: :paused, generation: 3}} = IndexOwnership.pause(@target, 2, operation())
    configure_writer(3)
    assert is_nil(Search.PgArticles.version())
    assert {:ok, %{errors: [_ | _]}} = graphql_search(post.site)
    assert {:error, :source_unavailable} = Search.run_owned_articles(input, ctx, nil)
    assert {:error, :source_unavailable} = Search.suggest_owned_articles(input, ctx)
    assert {:error, :projection_paused} = Search.Rebuild.run(2)

    assert {:ok, _} =
             CMS.Comments.delete_comment_result(comment, post.actor, operation(), post.site.slug)

    assert documents(ids) == incremental

    assert {:ok, %{mode: :owned, generation: 4}} =
             IndexOwnership.resume_projection(@target, 3, operation())

    configure_writer(4)

    assert {:ok, %{errors: [%{extensions: %{code: "SEARCH_CURSOR_EXPIRED"}}]}} =
             graphql_search(post.site, graphql_cursor)

    assert {:error, :cursor_query_mismatch} =
             Search.run_owned_articles(input, ctx, %{cursor: %{first: 1, after: owned_cursor}})

    settle_search_sources(registry, ids)
    assert_live_result(input, ctx, post.article.id, 1, 0)

    assert %{state: :deleted, plain_text: nil} =
             Repo.get_by!(Document, resource_ref: Integer.to_string(comment.id), type: :comment)

    assert {:ok, _} = CMS.Interactions.undo_upvote(post.article, post.actor, operation())
    GroupherServer.Test.PostUpvoteFixture.project!(post.article)
    assert_live_result(input, ctx, post.article.id, 0, 0)

    assert_mirror_closes(post, registry)
    assert_current_excerpt_after_publish(post, registry)
    assert_reply_search_rights(post, registry)

    assert {:ok, _} =
             CMS.Dashboard.update(post.site, :enable, %{post: false}, post.actor, operation())

    assert {:ok,
            %{
              data: %{"searchOwnedArticles" => nil},
              errors: [%{extensions: %{code: "SEARCH_REJECTED"}}]
            }} = graphql_search(post.site)

    assert {:ok, _} =
             CMS.Dashboard.update(post.site, :enable, %{post: true}, post.actor, operation())

    assert {:ok, _} = CMS.Articles.trash(post.article, post.actor)
    assert_no_excerpts(post.site)

    assert %{status: :completed} = Repo.get!(WorkItem, review.id)
    assert {:ok, 0} = CMS.Interactions.Consumers.Publications.enqueue_due_reconciliations()

    refute Repo.exists?(
             from(e in CMS.Outbox.Event,
               where: e.event == "article.search_sync" and e.resource_id in ^ids
             )
           )
  end

  defp assert_text_highlight(site, token \\ "<script>") do
    assert {:ok, %{data: %{"searchOwnedArticles" => %{"entries" => [hit]}}}} =
             graphql_search(site, nil, token)

    assert hit["digest"] =~ "<script>alert(1)</script>"

    assert [
             %{
               "field" => "PLAIN_TEXT",
               "segments" => [
                 %{"text" => before, "matched" => false},
                 %{"text" => ^token, "matched" => true},
                 %{"text" => following, "matched" => false}
               ]
             }
           ] = hit["highlights"]

    assert before <> token <> following == hit["digest"]
  end

  defp assert_mirror_closes(%{site: site, article: article, actor: actor}, registry) do
    {:ok, mirror} = mock_community(actor)

    for community <- [site, mirror] do
      assert {:ok, _} =
               GroupherServer.Test.PassportFixture.grant_community(
                 actor,
                 community.slug,
                 %{"article.mirror" => true}
               )
    end

    assert {:ok, _} = CMS.mirror_article(mirror, article.id, [], actor, site, operation())
    settle_search_sources(registry, [article.id])
    assert_text_highlight(mirror)
    assert {:ok, _} = CMS.unmirror_article(mirror, article.id, actor, operation())
    assert_no_excerpts(mirror)
    assert_text_highlight(site)
  end

  defp assert_current_excerpt_after_publish(
         %{site: site, article: article, actor: actor},
         registry
       ) do
    public = Repo.get!(ArticlePublic, article.id)

    original =
      Repo.get_by!(Document,
        type: :article,
        thread: :post,
        resource_ref: article.id,
        community_ref: site.ref
      )

    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    replacement = mock_body_bag(mock_rich_text("handoffneedle 当前公开正文"))

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               site,
               copy.id,
               %{body_bag: replacement},
               copy.revision,
               actor,
               operation()
             )

    assert_text_highlight(site)

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
               :last_publish_time,
               actor,
               minutes: -60
             )

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               site,
               %{working_copy_id: saved.id, revision: saved.revision},
               public.snapshot_id,
               actor,
               operation()
             )

    assert_no_excerpts(site)
    settle_search_sources(registry, [article.id])

    assert {:ok, %{data: %{"searchOwnedArticles" => %{"entries" => [%{"digest" => digest}]}}}} =
             graphql_search(site)

    ctx = %Search.Ctx{
      registry: %{},
      entry: :match,
      purpose: :subscription_match,
      actor: actor.id,
      communities: [site.ref],
      anchor: DateTime.utc_now()
    }

    rule = Map.put(query(:post), "text", "alert(1)")
    assert {:ok, {:matched, proof}} = Search.match(original, rule, ctx)
    assert proof.snapshot_id == original.snapshot_id
    assert proof.current_snapshot_id != original.snapshot_id
    assert proof.index_watermark > original.article_revision
    assert {:ok, {:not_matched, _}} = Search.match(original, Map.put(rule, "text", "当前公开正文"), ctx)
    assert digest =~ "当前公开正文"
    refute digest =~ "<script>"
  end

  defp assert_reply_search_rights(
         %{site: site, article: article, actor: actor, binding: binding},
         registry
       ) do
    Application.put_env(:groupher_server, :direct_preferences, true)
    Application.put_env(:groupher_server, :post_comment_joint, true)
    assert CMS.Comments.NoticeFact.enabled?(%Comment{thread: :post})

    assert {:ok, replier} = db_insert(:user)

    assert {:ok, root} =
             CMS.Comments.create_comment(
               site,
               :post,
               article.inner_id,
               mock_comment("jointreplyneedle root"),
               actor,
               operation()
             )

    assert_reply_source_rollback(root, replier)
    command = operation()

    {result, sql} =
      Performance.SqlCapture.capture(site.ref, "回复登记搜索与站内来源", fn ->
        CMS.Comments.reply_comment(root, mock_comment("jointreplyneedle reply"), replier, command)
      end)

    assert {:ok, reply} = result
    reply_id = to_string(reply.id)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)
    operation = receipt.operation_ref

    assert %{
             payload: %{
               "article_id" => article_id,
               "scope_ref" => scope_ref,
               "resource_ref" => ^reply_id,
               "target_type" => "comment",
               "thread" => "post",
               "phase" => "current",
               "article_revision" => article_revision,
               "binding_revision" => binding_revision,
               "resource_revision" => 1
             },
             dispatch_status: :pending
           } = Repo.get_by!(Event, operation_ref: operation, type: "artiment_search_source")

    assert article_id == article.id
    assert scope_ref == binding.id
    assert article_revision > 1
    assert binding_revision > 0

    assert %{
             payload: %{
               "comment_id" => comment_id,
               "article_ref" => ^article_id,
               "scope_ref" => ^scope_ref
             }
           } = Repo.get_by!(Event, operation_ref: operation, type: "post_comment_started")

    assert comment_id == reply.id
    assert %Event{} = Repo.get_by!(Event, operation_ref: operation, type: "post_comment_opened")

    assert Enum.count(
             sql.queries,
             &(&1.verb == "INSERT" and &1.source == "search_revision_steps")
           ) == 1

    assert Enum.count(sql.queries, &(&1.verb == "INSERT" and &1.source == "event_hub_events")) >=
             3

    IO.inspect(Performance.SqlCapture.counts(sql.queries), label: "回复原发生 SQL")

    settle_search_sources(registry, [article.id])

    assert {:ok,
            %{data: %{"searchOwnedComments" => %{"entries" => entries, "endCursor" => cursor}}}} =
             graphql_comments(site, nil)

    graph_reply = Enum.find(entries, &(&1["id"] == reply_id))

    assert graph_reply["path"] == %{
             "innerId" => to_string(reply.inner_id),
             "article" => %{
               "community" => site.slug,
               "thread" => "POST",
               "innerId" => to_string(article.inner_id)
             }
           }

    assert {:ok, %{errors: [%{extensions: %{code: "SEARCH_CURSOR_EXPIRED"}}]}} =
             graphql_search(site, cursor, "jointreplyneedle")

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: reply.id)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(lifecycle, %{
                 operation_ref: operation(),
                 scope_key: "platform",
                 type: :manual_hold,
                 source_ref: operation(),
                 source: :human,
                 applied_at: DateTime.utc_now(:second)
               })
             end)

    assert Repo.exists?(
             from(d in Document,
               where: d.type == :comment and d.resource_ref == ^reply_id and d.state == :active
             )
           )

    root_id = to_string(root.id)

    assert {:ok, %{data: %{"searchOwnedComments" => %{"entries" => [%{"id" => ^root_id}]}}}} =
             graphql_comments(site, nil)

    assert {:ok, %{data: %{"searchOwnedComments" => %{"entries" => author_entries}}}} =
             graphql_comments(site, replier)

    assert Enum.any?(author_entries, &(&1["id"] == reply_id))

    assert {:ok, %{mode: :paused, generation: 5}} = IndexOwnership.pause(@target, 4, operation())
    configure_writer(5)

    assert {:ok, %{errors: [%{extensions: %{code: "SEARCH_UNAVAILABLE"}}]}} =
             graphql_comments(site, replier)

    assert {:ok, %{mode: :owned, generation: 6}} =
             IndexOwnership.resume_projection(@target, 5, operation())

    configure_writer(6)

    assert {:ok, %{errors: [%{extensions: %{code: "SEARCH_CURSOR_EXPIRED"}}]}} =
             graphql_comments(site, nil, cursor)
  end

  defp assert_reply_source_rollback(root, replier) do
    command = operation()

    assert {:error, {:discard_reply, reply_id, operation}} =
             Repo.transact_result(fn ->
               assert {:ok, discarded} =
                        CMS.Comments.reply_comment(
                          root,
                          mock_comment("rollbackreplyneedle"),
                          replier,
                          command
                        )

               receipt = Repo.get_by!(CommandReceipt, command_id: command)
               operation = receipt.operation_ref

               assert Repo.get_by!(SearchRevisionStep,
                        operation_ref: operation,
                        target_type: :comment
                      )

               assert Repo.get_by!(Event,
                        operation_ref: operation,
                        type: "artiment_search_source"
                      )

               assert Repo.get_by!(Event, operation_ref: operation, type: "post_comment_started")

               {:error, {:discard_reply, discarded.id, operation}}
             end)

    refute Repo.get(Comment, reply_id)
    refute Repo.get_by(CommandReceipt, command_id: command)
    refute Repo.exists?(from(e in Event, where: e.operation_ref == ^operation))
    refute Repo.exists?(from(step in SearchRevisionStep, where: step.operation_ref == ^operation))
  end

  defp graphql_comments(site, viewer, cursor \\ nil) do
    document = """
    query OwnedComments($community: String!, $cursor: String) {
      searchOwnedComments(text: "jointreplyneedle", communityRef: $community, thread: POST, pagi: {cursor: {first: 5, after: $cursor}}) {
        endCursor
        entries { id path { innerId article { community thread innerId } } }
      }
    }
    """

    Absinthe.run(document, GroupherServerWeb.Schema,
      variables: %{"community" => site.ref, "cursor" => cursor},
      context: %{cur_user: viewer}
    )
  end

  defp assert_no_excerpts(site) do
    assert {:ok, %{data: %{"searchOwnedArticles" => %{"entries" => []}}}} =
             graphql_search(site)
  end

  defp publish_fixture(thread) do
    {:ok, actor} = db_insert(:user)
    {:ok, site} = mock_community(actor)

    attrs =
      mock_attrs(thread, %{
        title: "handoffneedle #{thread}",
        body: mock_comment("handoffneedle <script>alert(1)</script>").json
      })

    assert {:ok, article} = create_published_article(site, thread, attrs, actor)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)
    %{site: site, article: article, actor: actor, binding: binding}
  end

  defp with_comment(%{article: article, actor: actor} = fixture) do
    assert {:ok, comment} =
             CMS.Comments.create_comment(
               article.thread,
               article,
               mock_comment("原范围搜索正文"),
               actor,
               operation()
             )

    Map.put(fixture, :comment, comment)
  end

  defp review_request(fixture, registry) do
    %{site: site, article: article} = fixture
    {:ok, reviewer} = db_insert(:user)

    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      community_id: site.id,
      user_id: reviewer.id,
      permissions: %{"review.decide" => true}
    })
    |> Repo.insert!()

    command = operation()

    assert {:ok, %{request_count: 1}} =
             CMS.recheck_review_target(
               "article:#{article.id}",
               "community:#{site.id}",
               reviewer,
               command
             )

    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    event =
      Repo.get_by!(Event,
        operation_ref: receipt.operation_ref,
        type: "artiment_review_registered"
      )

    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(WorkItem, event_id: event.id)
    assert {:ok, claim} = EventHub.WorkItems.claim(work.id)

    assert {:ok, [%{status: :completed}]} =
             EventHub.Runner.run(registry, :review_handoff, [claim])

    work
  end

  defp settle_legacy_roots(ids) do
    roots =
      Repo.all(
        from(e in CMS.Outbox.Event, where: e.event in @root_events and e.resource_id in ^ids)
      )

    for root <- roots do
      assert {:ok, :pass} =
               CMS.Outbox.Workflow.Article.perform(%Oban.Job{
                 args: %{"event_id" => root.id},
                 attempt: 1,
                 max_attempts: 3
               })
    end
  end

  defp settle_search_sources(registry, ids) do
    events =
      Repo.all(
        from(e in Event,
          where:
            e.type == "artiment_search_source" and e.dispatch_status == :pending and
              e.payload["article_id"] in ^ids,
          order_by: [desc: e.id]
        )
      )

    assert events != []

    for event <- events do
      assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    end

    assert {:ok, handled} = EventHub.consume(registry, :artiment_search, 0, length(events))
    assert length(handled) == length(events)
    assert Enum.all?(handled, &(&1.status == :completed))
    assert {:ok, []} = EventHub.consume(registry, :artiment_search, 0, 1)
  end

  defp documents(ids) do
    Repo.all(from(d in Document, where: d.article_id in ^ids and d.state == :active))
    |> keyed_documents()
  end

  defp authority_documents(fixtures) do
    assert {:ok, projected} =
             Repo.transact_result(fn ->
               rows =
                 Enum.flat_map(fixtures, fn %{article: article, binding: binding} = fixture ->
                   assert {:ok, {keys, rows}} =
                            CMS.search_rebuild_batch({binding, article.thread}, nil, 10)

                   assert Enum.sort(keys) == Enum.sort(authority_keys(fixture))

                   Enum.map(rows, fn row ->
                     assert {:ok, normalized} = Document.prepare(row)
                     normalized
                   end)
                 end)

               {:ok, rows}
             end)

    keyed_documents(projected)
  end

  defp authority_keys(%{article: article, binding: binding, comment: comment}) do
    [
      {:article, article.thread, article.id, binding.id},
      {:comment, article.thread, Integer.to_string(comment.id), binding.id}
    ]
  end

  defp authority_keys(%{article: article, binding: binding}) do
    [{:article, article.thread, article.id, binding.id}]
  end

  defp keyed_documents(rows) do
    Map.new(rows, fn row ->
      key = {row.type, row.thread, row.resource_ref, row.scope_ref}
      {key, Map.take(row, @fields)}
    end)
  end

  defp assert_topic_version(post, documents) do
    resource = Map.fetch!(documents, {:article, :post, post.article.id, post.binding.id})

    ctx = %Search.Ctx{
      registry: %{},
      purpose: :subscription_match,
      entry: :match,
      actor: post.actor.id,
      communities: [post.site.ref],
      anchor: DateTime.utc_now()
    }

    input = Map.put(query(:post), "communities", [post.site.ref])
    assert {:ok, rule} = Search.validate_topic(input, post.site.ref, post.actor.id)
    assert {:ok, {:matched, proof}} = Search.match(resource, rule, ctx)
    assert byte_size(proof.body_hash) == 64
    assert proof.index_version == Search.OwnedArtiments.version()

    assert {:ok, {:not_matched, _}} =
             Search.match(resource, Map.put(input, "text", "absentword"), ctx)

    assert {:ok, {:not_ready, _}} =
             Search.match(
               %{resource | article_revision: resource.article_revision + 1},
               rule,
               ctx
             )

    assert {:ok, {:not_ready, _}} =
             Search.match(%{resource | snapshot_id: operation()}, rule, ctx)
  end

  defp assert_live_result(input, ctx, id, votes, comments) do
    assert {:ok, %{entries: [result]}} = Search.run_owned_articles(input, ctx, nil)
    assert {:ok, [%{hits: [suggestion]}]} = Search.suggest_owned_articles(input, ctx)

    for hit <- [result, suggestion] do
      assert %{key: {:article, :post, ^id, _}, upvotes_count: ^votes, comments_count: ^comments} =
               hit
    end
  end

  defp assert_detail_path(%{site: site, article: article}) do
    thread = article.thread |> Atom.to_string() |> String.upcase()

    document = """
    query OwnedSearchPath($community: String!, $thread: ArticleThread!) {
      searchOwnedArticles(text: "handoffneedle", communityRef: $community, thread: $thread) {
        entries { id path { community thread innerId } }
      }
    }
    """

    variables = %{"community" => site.ref, "thread" => thread}

    assert {:ok,
            %{data: %{"searchOwnedArticles" => %{"entries" => [%{"id" => id, "path" => path}]}}}} =
             Absinthe.run(document, GroupherServerWeb.Schema, variables: variables, context: %{})

    assert id == article.id

    assert path == %{
             "community" => site.slug,
             "thread" => thread,
             "innerId" => to_string(article.inner_id)
           }

    detail_field = Atom.to_string(article.thread)

    detail =
      "query OwnedSearchDetail($article: ArticlePathInput!) { #{detail_field}(article: $article) { id } }"

    assert {:ok, %{data: %{^detail_field => %{"id" => ^id}}}} =
             Absinthe.run(detail, GroupherServerWeb.Schema,
               variables: %{"article" => path},
               context: %{}
             )
  end

  defp graphql_search(site, cursor \\ nil, text \\ "handoffneedle") do
    document = """
    query OwnedSearch($community: String!, $cursor: String, $text: String!) {
      searchOwnedArticles(text: $text, communityRef: $community, thread: POST, pagi: {cursor: {first: 1, after: $cursor}}) {
        endCursor
        entries { id title digest highlights { field segments { text matched } } upvotesCount commentsCount }
      }
    }
    """

    Absinthe.run(document, GroupherServerWeb.Schema,
      variables: %{"community" => site.ref, "cursor" => cursor, "text" => text},
      context: %{}
    )
  end

  defp query(thread) do
    filters =
      for {field, value} <- [{"type", "article"}, {"thread", Atom.to_string(thread)}],
          do: %{"field" => field, "op" => "eq", "value" => value}

    %{
      "version" => 1,
      "text" => "handoffneedle",
      "sources" => [%{"resource" => "artiment", "filter" => %{"and" => filters}}]
    }
  end

  defp query_ctx(site, registry) do
    %Search.Ctx{
      registry: registry,
      purpose: :global_search,
      entry: :global,
      actor: nil,
      communities: [site.ref]
    }
  end

  defp configure_writer(generation) do
    Application.put_env(
      :groupher_server,
      :search_writer_target,
      Map.put(@target, :generation, generation)
    )
  end

  defp operation, do: Ecto.UUID.generate()
end
