Code.require_file("../../performance/search_s1/engine.exs", __DIR__)

defmodule GroupherServer.Search.StaleIndexTest.Provider do
  @moduledoc false
  @behaviour GroupherServer.Search.Provider

  alias GroupherServer.{CMS, Repo, Search}
  alias Search.Model.IndexState

  @impl true
  def search_resources do
    spec = Enum.find(CMS.search_resources(), &(&1.resource == :artiment))
    [%{spec | structured_only: false} |> Map.merge(%{index: true, engine: __MODULE__})]
  end

  @impl true
  def search_capabilities(ctx) do
    with {:ok, %{artiment: scopes}} <- CMS.search_capabilities(ctx) do
      {:ok, %{artiment: Enum.filter(scopes, &(&1.selectors.type == :article))}}
    end
  end

  @impl true
  def search(query, ctx, candidates) when is_list(candidates) do
    CMS.confirm_search_articles(query, ctx, candidates)
  end

  def search(_, _, _), do: {:error, :capability_unavailable}

  @impl true
  def suggest(_, _), do: {:error, :capability_unavailable}

  @impl true
  defdelegate scan_keys(page, ctx), to: CMS

  @impl true
  defdelegate documents(keys, ctx), to: CMS

  def version, do: Repo.get!(IndexState, "artiments").rebuild_id

  def fetch(query, _, position, size) do
    after_key = if position, do: List.to_tuple(position)
    rows = SearchS1.Engine.fetch_articles(query.text, query.scopes, after_key, size)

    candidates =
      for {score, type, thread, id, scope, snapshot} <- rows do
        %{
          key: {type, thread, id, scope},
          revision: snapshot,
          position: [score, Atom.to_string(type), Atom.to_string(thread), id, scope, snapshot]
        }
      end

    if hook = Process.delete({__MODULE__, :after_fetch}), do: hook.(candidates)
    {:ok, %{candidates: candidates, exhausted: length(rows) < size}}
  end
end

defmodule GroupherServer.Search.StaleIndexTest do
  @moduledoc "固定索引消费在 T1 前，真实 PG 召回与 CMS 当前 Gate 分别取证。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Performance, Repo, Search, Test}

  alias CMS.Model.{
    ArticleEvent,
    ArticleLifecycle,
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    CommandReceipt
  }

  alias CMS.Outbox.Event
  alias CMS.SearchArtiments.{RevisionProjection, Revisions}
  alias Performance.SqlCapture
  alias Search.Model.Document
  alias __MODULE__.Provider

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    {:ok, registry} = Search.registry([Provider])

    ctx = %Search.Ctx{
      registry: registry,
      purpose: :global_search,
      entry: :global,
      actor: nil,
      communities: [site.ref]
    }

    %{site: site, owner: owner, ctx: ctx}
  end

  test "同分候选分页，公开改版后停消费仍召回旧选版但两个入口都跳过", fixture do
    previous = System.get_env("SCENARIO_SQL_ATTRIBUTION")
    System.put_env("SCENARIO_SQL_ATTRIBUTION", "1")

    on_exit(fn ->
      if previous do
        System.put_env("SCENARIO_SQL_ATTRIBUTION", previous)
      else
        System.delete_env("SCENARIO_SQL_ATTRIBUTION")
      end
    end)

    %{ctx: ctx, site: site, owner: owner} = fixture
    changed = seed(fixture, :post, "secret needle")
    stable = seed(fixture, :post, "public needle")
    input = input("post")

    assert {:ok, %{entries: [first], end_cursor: cursor, has_next_page: true}} =
             Search.run(input, ctx, %{cursor: %{first: 1}})

    assert {:ok, %{entries: [second], has_next_page: false}} =
             Search.run(input, ctx, %{cursor: %{first: 1, after: cursor}})

    assert Enum.sort([first.key, second.key]) == Enum.sort([changed.key, stable.key])

    filtered =
      update_in(
        input,
        ["sources", Access.at(0), "filter", "and"],
        &(&1 ++ [%{"field" => "title", "op" => "prefix", "value" => "public"}])
      )

    assert_results(filtered, ctx, [stable.key])
    publish_new_snapshot(changed.article, site, owner)
    before = baseline([changed, stable])
    assert_candidate_keys(input, ctx, [changed.key, stable.key])

    {run, capture} =
      SqlCapture.capture(site.ref, "stale index run", fn -> Search.run(input, ctx, nil) end)

    assert {:ok, %{entries: [%{key: key}], has_next_page: false}} = run
    assert key == stable.key

    {suggest, suggest_capture} =
      SqlCapture.capture(site.ref, "stale index suggest", fn -> Search.suggest(input, ctx) end)

    assert {:ok, [%{hits: [%{key: ^key}]}]} = suggest
    refute inspect(run) =~ "secret"
    refute inspect(suggest) =~ "secret"
    assert_read_queries(capture, :run)
    assert_read_queries(suggest_capture, :suggest)
    assert baseline([changed, stable]) == before

    assert {:ok, %{entries: []}} = Search.run(input("post", "secret"), ctx, nil)
    assert {:ok, [%{hits: []}]} = Search.suggest(input("post", "secret"), ctx)

    assert {:ok, _} = Repo.transact(fn -> consume(changed.key) end)
    assert_candidate_keys(input, ctx, [stable.key])
    assert_results(input("post", "replacement"), ctx, [changed.key])
  end

  test "同一候选撤销一人的审核权限，另一人仍命中，读取不改索引与队列", fixture do
    %{ctx: ctx, site: site} = fixture
    restricted = seed(fixture, :post, "restricted needle")
    allowed = seed(fixture, :post, "public needle")
    {:ok, first} = db_insert(:user)
    {:ok, second} = db_insert(:user)

    for actor <- [first, second] do
      assert {:ok, _} =
               Test.PassportFixture.grant_community(actor, site.slug, %{"review.read" => true})
    end

    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: restricted.article.id)

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.apply_review_block(lifecycle, %{
                 operation_ref: Ecto.UUID.generate(),
                 scope_key: "community:#{site.id}",
                 community_id: site.id,
                 type: :manual_hold,
                 source_ref: Ecto.UUID.generate(),
                 source: :human,
                 applied_at: DateTime.utc_now(:second)
               })
             end)

    assert_results(input("post"), %{ctx | actor: first.id}, [restricted.key, allowed.key])

    assert {:ok, _} =
             Test.PassportFixture.grant_community(first, site.slug, %{"review.read" => false})

    before = baseline([restricted, allowed])
    assert_candidate_keys(input("post"), ctx, [restricted.key, allowed.key])

    for {actor, keys} <- [{first, [allowed.key]}, {second, [restricted.key, allowed.key]}] do
      current = %{ctx | actor: actor.id}
      assert_results(input("post"), current, keys)
    end

    assert baseline([restricted, allowed]) == before
  end

  test "召回后撤回单条内容，当次 run 与 suggest 保留其他合法候选", fixture do
    stable = seed(fixture, :post, "public needle")
    input = input("post")
    ctx = fixture.ctx

    Enum.reduce([:run, :suggest], [], fn entry, removed ->
      target = seed(fixture, :post, "removed needle")

      Process.put({Provider, :after_fetch}, fn candidates ->
        assert Enum.any?(candidates, &(&1.key == target.key))
        assert {:ok, _} = CMS.Articles.trash(target.article, fixture.owner)
      end)

      assert [key] = keys(entry, input, ctx)
      assert key == stable.key
      removed = [target.key | removed]
      assert_candidate_keys(input("post", "removed"), ctx, removed)
      removed
    end)
  end

  test "发现后停用 Docs，两个入口均在 PG 召回前拒绝", fixture do
    %{site: site, owner: owner, ctx: ctx} = fixture
    doc = seed(fixture, :doc, "doc needle")
    input = input("doc")
    assert {:ok, %{artiment: [_ | _]}} = Search.capabilities(ctx)
    assert_results(input, ctx, [doc.key])

    assert {:ok, _} =
             CMS.Dashboard.update(site, :enable, %{doc: false}, owner, Ecto.UUID.generate())

    for execute <- [fn -> Search.run(input, ctx, nil) end, fn -> Search.suggest(input, ctx) end] do
      assert {{:error, :capability_unavailable}, capture} =
               SqlCapture.capture(site.ref, "doc revoked", execute)

      assert [%{source: "communities", verb: "SELECT"}] = capture.queries
    end
  end

  defp seed(%{site: site, owner: owner}, :doc, title) do
    attrs = mock_attrs(:doc, %{title: title, body: mock_comment("needle").json})
    assert {:ok, doc} = create_published_article(site, :doc, attrs, owner)
    binding = Repo.get_by!(BindingInstance, article_id: doc.id, community_id: site.id)
    key = {:article, :doc, doc.id, binding.id}
    scope = Map.take(binding, [:article_id, :community_ref, :physical_binding_id])

    ctx = %Search.Ctx{
      registry: %{},
      entry: :index,
      purpose: :index,
      actor: nil,
      communities: [site.ref],
      index_scopes: %{binding.id => Map.put(scope, :thread, :doc)}
    }

    assert {:ok, [row]} = CMS.documents([key], ctx)

    assert {:ok, _} =
             Search.persist_documents([
               Map.merge(row, %{article_revision: 1, binding_revision: 1, resource_revision: 1})
             ])

    %{article: doc, key: key}
  end

  defp seed(%{site: site, owner: owner}, thread, title) do
    attrs = mock_attrs(thread, %{title: title, body: mock_comment("needle stale content").json})

    assert {:ok, info} =
             Repo.transact(fn ->
               assert {:ok, article} = create_published_article(site, thread, attrs, owner)

               binding =
                 Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)

               event = Repo.get_by!(ArticleEvent, article_id: article.id, type: :create)

               article_fact = %{
                 target_type: :article,
                 article_id: article.id,
                 thread: thread,
                 action: :create
               }

               scope_fact =
                 %{article_fact | target_type: :binding, action: :open}
                 |> Map.put(:scope_ref, binding.id)

               assert {:ok, _} =
                        Revisions.record_in_transaction(event.operation_ref, [
                          article_fact,
                          scope_fact
                        ])

               key = {:article, thread, article.id, binding.id}
               assert {:ok, _} = consume(key)
               {:ok, %{article: article, key: key}}
             end)

    info
  end

  defp publish_new_snapshot(article, site, owner) do
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    public = Repo.get!(ArticlePublic, article.id)
    attrs = %{title: "replacement", body_bag: mock_body_bag(mock_comment("fresh content").json)}

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               site,
               copy.id,
               attrs,
               copy.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(:last_publish_time, owner,
               minutes: -60
             )

    assert {:ok, _} =
             Repo.transact(fn ->
               command = Ecto.UUID.generate()

               assert {:ok, _} =
                        CMS.Articles.publish_article(
                          article,
                          site,
                          %{working_copy_id: saved.id, revision: saved.revision},
                          public.snapshot_id,
                          owner,
                          command
                        )

               operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref

               Revisions.record_in_transaction(operation, [
                 %{target_type: :article, article_id: article.id, thread: :post, action: :publish}
               ])
             end)
  end

  defp consume(key) do
    with {:ok, rows} <- RevisionProjection.current_in_transaction([key]) do
      RevisionProjection.persist_current_in_transaction([key], rows)
    end
  end

  defp input(thread, text \\ "needle") do
    filters =
      for {field, value} <- [{"type", "article"}, {"thread", thread}],
          do: %{"field" => field, "op" => "eq", "value" => value}

    %{
      "version" => 1,
      "text" => text,
      "sources" => [%{"resource" => "artiment", "filter" => %{"and" => filters}}]
    }
  end

  defp assert_candidate_keys(input, ctx, expected) do
    {:ok, query} = Search.Query.decode(input)
    {:ok, [plan]} = Search.Plan.build(query, ctx, :run)
    assert {:ok, %{candidates: candidates}} = Provider.fetch(plan.query, ctx, nil, 64)
    assert Enum.sort(Enum.map(candidates, & &1.key)) == Enum.sort(expected)
  end

  defp assert_results(input, ctx, expected) do
    for entry <- [:run, :suggest] do
      assert Enum.sort(keys(entry, input, ctx)) == Enum.sort(expected)
    end
  end

  defp keys(:run, input, ctx) do
    assert {:ok, %{entries: entries}} = Search.run(input, ctx, nil)
    Enum.map(entries, & &1.key)
  end

  defp keys(:suggest, input, ctx) do
    assert {:ok, [%{hits: hits}]} = Search.suggest(input, ctx)
    Enum.map(hits, & &1.key)
  end

  defp baseline(articles) do
    ids = Enum.map(articles, & &1.article.id)
    events = Repo.all(from(e in Event, where: e.resource_id in ^ids, order_by: e.id))
    event_ids = Enum.map(events, & &1.id)
    jobs = Repo.all(from(j in Oban.Job, where: j.args["event_id"] in ^event_ids, order_by: j.id))

    {Repo.all(from(d in Document, where: d.article_id in ^ids, order_by: d.scope_ref)), events,
     jobs}
  end

  defp assert_read_queries(capture, entry) do
    assert Enum.all?(capture.queries, &(&1.verb == "SELECT"))
    engine = Enum.filter(capture.queries, &String.contains?(&1.normalizedSql, "to_tsvector"))
    assert [%{rows: 2, normalizedSql: sql}] = engine
    assert sql =~ ~s("search"."documents")

    assert Enum.count(
             capture.queries,
             &String.contains?(&1.normalizedSql, "article_review_blocks")
           ) == 1

    counts = SqlCapture.counts(capture.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "过期候选 #{entry} SQL")
  end
end
