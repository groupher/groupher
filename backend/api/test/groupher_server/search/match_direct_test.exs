Code.require_file("../../support/binding_match_facts.exs", __DIR__)

defmodule GroupherServer.Search.MatchDirectTest do
  @moduledoc "用原生 Post、绑定、标签和 Gate 对照指定资源的直接匹配。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Performance, Repo, Search, Test}
  alias CMS.Model.ArticleEvent
  alias CMS.Model.{ArticleLifecycle, ArticlePublic, ArticleWorkingCopy, BindingInstance}
  alias CMS.Outbox.Event
  alias Performance.SqlCapture
  alias Search.Ctx

  setup tags do
    if tags[:committed], do: %{}, else: fixture()
  end

  defp fixture do
    {site, article, _, owner} = mock_article(:post)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)
    head = Repo.get!(ArticlePublic, article.id)
    anchor = ~U[2026-12-26 12:00:00Z]

    ctx = %Ctx{
      registry: %{},
      entry: :match,
      purpose: :subscription_match,
      actor: owner.id,
      communities: [site.ref],
      anchor: anchor
    }

    resource = %{
      type: :article,
      thread: :post,
      article_id: article.id,
      scope_ref: binding.id,
      community_ref: site.ref,
      snapshot_id: head.snapshot_id
    }

    %{site: site, article: article, owner: owner, ctx: ctx, resource: resource, binding: binding}
  end

  test "Post 字段权威声明与实际准入一致，未知字段和其他资源不推断下线" do
    fields = CMS.direct_match_fields()
    assert Map.keys(fields) |> Enum.sort() == [:state, :tag, :thread, :title, :type]

    for field <- Map.keys(fields) do
      assert {:ok, :available} =
               Search.match_field_status({:article, :post}, Atom.to_string(field))
    end

    for field <- ["upvotes", "inserted_at"] do
      assert {:ok, :not_admitted} = Search.match_field_status({:article, :post}, field)
    end

    assert {:ok, :unknown} = Search.match_field_status({:article, :post}, "missing")
    assert {:ok, :unknown} = Search.match_field_status({:comment, :post}, "title")
    assert {:ok, :unknown} = Search.match_field_status({:article, :doc}, "tag")
  end

  test "仅明确的永久下线终止旧条件，缺失声明和临时缺少实现保持独立" do
    fields = CMS.direct_match_fields()
    statuses = CMS.direct_match_statuses()

    assert {:ok, :unknown} =
             Search.Match.resolve_status("tag", Map.delete(statuses, :tag), fields)

    assert {:ok, :temporarily_unavailable} =
             Search.Match.resolve_status("tag", statuses, Map.delete(fields, :tag))

    assert {:ok, :temporarily_unavailable} =
             Search.Match.resolve_status(
               "tag",
               %{statuses | tag: :temporarily_unavailable},
               fields
             )

    assert {:ok, :retired} =
             Search.Match.resolve_status(
               "tag",
               %{statuses | tag: :retired},
               Map.delete(fields, :tag)
             )
  end

  test "同一资源的 1、10、32 条条件共享读取，反序和单项匹配按键等价", fixture do
    %{resource: resource, ctx: ctx, article: article} = fixture

    candidates =
      for n <- 1..32 do
        state = if rem(n, 2) == 0, do: "published", else: "archived"
        %{key: "candidate-#{n}", query: query(leaf("state", state))}
      end

    for size <- [1, 10, 32] do
      batch = Enum.take(candidates, size)

      {{:ok, results}, capture} =
        SqlCapture.capture(article.id, "M1 批量", fn ->
          Search.batch_match(resource, batch, ctx)
        end)

      counts = SqlCapture.counts(capture.queries)
      assert counts["sql-count"] == 1
      IO.inspect({size, counts["sql-count"], counts["query-us"]}, label: "M1 批量")
      assert {:ok, ^results} = Search.batch_match(resource, Enum.reverse(batch), ctx)
      assert map_size(results) == size

      for entry <- batch do
        assert {:ok, {outcome, proof}} = Map.fetch!(results, entry.key)
        assert proof.candidate_key == entry.key
        assert proof.recipient_id == ctx.actor
        assert proof.anchor == ctx.anchor
        assert {:ok, {^outcome, single}} = Search.match(resource, entry.query, ctx)
        assert %{single | candidate_key: entry.key} == proof
      end
    end

    assert {:error, :invalid_match_request} =
             Search.batch_match(
               resource,
               [%{key: "extra", query: hd(candidates).query} | candidates],
               ctx
             )
  end

  test "不同锚点与无效条件独立核验，禁止未开放统计和时间字段", fixture do
    %{resource: resource, ctx: ctx} = fixture
    rule = query(leaf("state", "published"))
    later = DateTime.add(ctx.anchor, 60, :second)

    fields = CMS.direct_match_fields()
    assert Map.has_key?(fields, :tag)
    assert Map.has_key?(fields, :state)
    refute Map.has_key?(fields, :upvotes)
    refute Map.has_key?(fields, :inserted_at)

    candidates = [
      %{key: "first", query: rule},
      %{key: "later", query: rule, anchor: later},
      %{key: "invalid", query: rule, actor: nil},
      %{key: "votes", query: query(leaf("upvotes", 0))},
      %{
        key: "time",
        query:
          query(%{
            "field" => "inserted_at",
            "op" => "gte",
            "value" => DateTime.to_iso8601(ctx.anchor)
          })
      }
    ]

    assert {:ok, results} = Search.batch_match(resource, candidates, ctx)
    assert {:ok, ^results} = Search.batch_match(resource, Enum.reverse(candidates), ctx)
    assert {:ok, {:matched, %{anchor: first}}} = results["first"]
    assert first == ctx.anchor
    assert {:ok, {:matched, %{anchor: ^later}}} = results["later"]
    assert {:error, :invalid_match_context} = results["invalid"]
    assert {:error, :invalid_filter} = results["votes"]
    assert {:error, :invalid_filter} = results["time"]
    assert_direct_key(rule, fixture, true)
  end

  test "相同快照的标签和状态独立变化，反序输入依候选键回传实际凭据", fixture do
    %{site: site, article: article, owner: owner, ctx: ctx, resource: resource, binding: binding} =
      fixture

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    tagged = query(leaf("tag", tag.slug))
    archived = query(leaf("state", "archived"))
    mixed = query(%{"or" => [leaf("tag", tag.slug), %{"not" => leaf("body", "needle")}]})

    candidates = [
      %{key: "archived", query: archived},
      %{key: "unsupported", query: mixed},
      %{key: "tagged", query: tagged},
      %{key: "fulltext", query: Map.put(tagged, "text", "needle")}
    ]

    assert {{:ok, results}, capture} =
             SqlCapture.capture(article.id, "Post match 多条件", fn ->
               Search.batch_match(resource, Enum.reverse(candidates), ctx)
             end)

    assert %{
             "archived" => {:ok, {:not_matched, before_state}},
             "tagged" => {:ok, {:not_matched, before_tag}},
             "unsupported" => {:error, :invalid_filter},
             "fulltext" => {:ok, {:not_ready, _}}
           } = results

    assert before_tag.candidate_key == "tagged"
    assert before_state.candidate_key == "archived"
    assert before_tag.condition_digest != before_state.condition_digest
    assert before_tag.resource_key == {:article, :post, article.id, binding.id}
    assert before_tag.snapshot_id == resource.snapshot_id
    assert before_tag.recipient_id == ctx.actor and before_tag.anchor == ctx.anchor
    assert [%{verb: "SELECT", source: "articles"}] = capture.queries
    counts = SqlCapture.counts(capture.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "M1 同收件人")

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())

    assert {:ok,
            %{
              "tagged" => {:ok, {:matched, after_tag}},
              "archived" => {:ok, {:not_matched, still_published}}
            }} =
             Search.batch_match(resource, candidates, ctx)

    assert after_tag.tag_digest != before_tag.tag_digest
    assert after_tag.lifecycle == before_tag.lifecycle
    assert after_tag.condition_digest == before_tag.condition_digest
    assert still_published.snapshot_id == resource.snapshot_id
    assert_direct_key(tagged, fixture, true)

    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:ok, {:not_matched, removed}} = Search.match(resource, tagged, ctx)
    assert removed.tag_digest == before_tag.tag_digest
    assert removed.lifecycle == after_tag.lifecycle
    assert_direct_key(tagged, fixture, false)

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: article.id)
    assert {:ok, _} = CMS.Articles.Lifecycle.transition(article, :archived, lifecycle.version)

    assert {:ok,
            %{
              "archived" => {:ok, {:matched, after_state}},
              "tagged" => {:ok, {:matched, tag_same}}
            }} =
             Search.batch_match(resource, candidates, ctx)

    assert after_state.lifecycle == {:archived, lifecycle.version + 1}
    assert after_state.snapshot_id == resource.snapshot_id

    assert after_state.tag_digest == after_tag.tag_digest and
             tag_same.tag_digest == after_tag.tag_digest

    assert_direct_key(archived, fixture, true)

    assert {:error, :invalid_candidate_key} =
             Search.batch_match(resource, List.duplicate(hd(candidates), 2), ctx)
  end

  test "草稿创建快照未公开，编辑后首发不能证明草稿曾公开", fixture do
    %{site: site, owner: owner, ctx: ctx, resource: resource} = fixture
    attrs = %{title: "草稿", body_bag: mock_body_bag(mock_comment("草稿正文").json)}

    assert {:ok, %{article: article, working_copy: work}} =
             CMS.Articles.create_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    created = Repo.get_by!(CMS.Model.ArticleEvent, article_id: article.id, type: :create)

    public = publish_edit(article, site, work, owner, nil, "公开标题")
    refute created.after_snapshot_id == public.snapshot_id
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)

    target = %{
      resource
      | article_id: article.id,
        scope_ref: binding.id,
        snapshot_id: created.after_snapshot_id
    }

    rule = query(leaf("state", "published"))
    assert {:ok, {:not_ready, _}} = Search.match(target, rule, ctx)

    assert {:ok, {:matched, _}} =
             Search.match(%{target | snapshot_id: public.snapshot_id}, rule, ctx)

    copy = Repo.get!(ArticleWorkingCopy, work.id)
    current = publish_edit(article, site, copy, owner, public.snapshot_id, "再次发布")

    assert {:ok, {:superseded, proof}} =
             Search.match(%{target | snapshot_id: public.snapshot_id}, rule, ctx)

    assert proof.snapshot_id == current.snapshot_id
    assert {:ok, {:not_ready, _}} = Search.match(target, rule, ctx)
  end

  test "未知版本未就绪，已知旧发布被替代，缺失绑定不披露凭据", fixture do
    %{ctx: ctx, resource: resource} = fixture
    rule = query(leaf("state", "published"))
    unknown = Ecto.UUID.generate()

    assert {:ok, {:not_ready, pending}} =
             Search.match(%{resource | snapshot_id: unknown}, rule, ctx)

    assert pending.requested_snapshot_id == unknown
    assert pending.snapshot_id == resource.snapshot_id

    assert {:ok, :inaccessible} =
             Search.match(%{resource | scope_ref: resource.scope_ref + 1}, rule, ctx)

    created = Repo.get_by!(ArticleEvent, article_id: fixture.article.id, type: :create)
    published = Repo.get_by!(ArticleEvent, article_id: fixture.article.id, type: :publish)
    assert published.operation_ref == created.operation_ref
    assert published.after_snapshot_id == resource.snapshot_id

    next = publish_title(fixture, resource, "另一个公开版本")
    assert {:ok, {:superseded, proof}} = Search.match(resource, rule, ctx)
    assert proof.requested_snapshot_id == resource.snapshot_id
    assert proof.snapshot_id == next.snapshot_id

    assert {:ok, {:matched, _}} = Search.match(next, rule, ctx)

    title = query(%{"field" => "title", "op" => "prefix", "value" => "另一个"})

    assert {:ok, {:matched, _}} = Search.match(next, title, ctx)

    assert_direct_key(title, fixture, true)
  end

  test "MEH-09：V2 短暂命中，V3 先执行时只有当前失配可用于首次认领", fixture do
    rule = query(%{"field" => "title", "op" => "prefix", "value" => "话题命中"})
    v2 = publish_title(fixture, fixture.resource, "话题命中 V2")
    assert {:matched, _} = topic_match(fixture, v2, rule)

    v3 = publish_title(fixture, v2, "无关 V3")
    assert {:not_matched, current} = topic_match(fixture, v3, rule)
    assert {:superseded, delayed} = topic_match(fixture, v2, rule)
    assert delayed.snapshot_id == current.snapshot_id
    assert delayed.requested_snapshot_id == v2.snapshot_id

    unknown = %{v3 | snapshot_id: Ecto.UUID.generate()}
    assert {:not_ready, pending} = topic_match(fixture, unknown, rule)
    assert pending.snapshot_id == current.snapshot_id
    assert pending.requested_snapshot_id == unknown.snapshot_id
  end

  test "真实设撤及维护追加观察，停采期间改名造成缺口时不续写", fixture do
    key = :isolated_tag_match_facts
    Application.put_env(:groupher_server, key, true)
    on_exit(fn -> Application.delete_env(:groupher_server, key) end)
    %{site: site, owner: owner, article: article, resource: resource} = fixture

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    history = fn ->
      Repo.all(
        from(f in CMS.Model.BindingMatchFact,
          where: f.instance_id == ^resource.scope_ref,
          order_by: [asc: f.revision]
        )
      )
    end

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    [baseline, assigned] = history.()
    assert {baseline.revision, baseline.type, baseline.tags} == {1, "baseline", []}
    assert {assigned.revision, assigned.type, assigned.operation_index} == {2, "tags", 1}
    assert assigned.operation_ref == baseline.operation_ref
    assert assigned.tags == [%{"id" => tag.id, "slug" => tag.slug}]

    operation = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Communities.Tags.Maintenance.remove(article, tag.id, operation)
    assert [^baseline, ^assigned, removed] = history.()
    assert removed.revision == 3 and removed.tags == [] and removed.operation_ref == operation

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    before_gap = history.()
    assert length(before_gap) == 4

    Application.put_env(:groupher_server, key, false)

    assert {:ok, _} =
             CMS.Communities.update_tag(tag.id, %{slug: "tag-gap"}, owner, Ecto.UUID.generate())

    Application.put_env(:groupher_server, key, true)
    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert history.() == before_gap

    assert {:pending, :coverage_unverified} =
             Test.BindingMatchFacts.interval(before_gap, 1, 4, :unverified)
  end

  test "正式标签改名与撤下按原绑定连续登记并核验原操作" do
    keys = [:event_hub_live_scopes, :event_hub_live_topics]
    previous = Map.new(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      for {key, value} <- previous do
        case value do
          {:ok, old} -> Application.put_env(:groupher_server, key, old)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end

      GroupherServer.EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [
      :direct_mentions,
      :post_subscriptions,
      :search
    ])

    Application.put_env(:groupher_server, :event_hub_live_topics, true)
    GroupherServer.EventHub.install_registry!()
    {:ok, owner} = db_insert(:user)
    {:ok, site} = mock_community(owner)

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    attrs =
      mock_attrs(:post, %{community_id: site.id, author: %{user: owner}, community_tags: [tag.id]})

    attrs =
      attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(mock_rich_text("initial")))

    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(CMS.Model.PostPublication, target_ref: article.id)

    history = fn ->
      Repo.transact_result(fn ->
        CMS.post_topic_tag_history_in_transaction(fact.occurrence_ref)
      end)
    end

    assert {:ok, %{head: 1, rows: [baseline]}} = history.()
    assert baseline.tags == [%{"id" => tag.id, "slug" => tag.slug}]
    rename = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Communities.update_tag(tag.id, %{slug: "renamed-topic"}, owner, rename)
    assert {:ok, _} = CMS.Communities.update_tag(tag.id, %{slug: "renamed-topic"}, owner, rename)
    assert {:ok, %{head: 2, rows: [^baseline, renamed]}} = history.()
    assert renamed.tags == [%{"id" => tag.id, "slug" => "renamed-topic"}]

    assert renamed.operation_ref ==
             Repo.get_by!(CMS.Model.CommandReceipt, command_id: rename).operation_ref

    remove = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, owner, remove)
    assert {:ok, %{head: 3, rows: [^baseline, ^renamed, removed]}} = history.()
    assert removed.tags == []

    # 撤下使用 direct_pipeline，操作身份来自原事件。
    event = Repo.get!(GroupherServer.EventHub.Model.Event, removed.event_id)
    assert removed.operation_ref == event.operation_ref
    assert removed.operation_ref != renamed.operation_ref

    assert Enum.all?([baseline, renamed, removed], &(&1.snapshot_id == fact.selection_ref))
    assert Enum.all?([renamed, removed], &(&1.type == "tags" and &1.event_id != nil))
  end

  test "MEH-09：实例锁内采集设撤标签，按步骤去重并拒绝缺口", fixture do
    %{site: site, article: article, owner: owner, resource: resource} = fixture

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    record = fn type, operation, step, callback ->
      {result, capture} =
        SqlCapture.capture(article.id, "MEH-09 标签事实", fn ->
          Test.BindingMatchFacts.record(resource, type, operation, step, callback)
        end)

      counts = SqlCapture.counts(capture.queries)
      IO.inspect({type, counts["sql-count"], counts["query-us"]}, label: "MEH-09 采集")
      result
    end

    operation = Ecto.UUID.generate()
    set = fn -> CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate()) end
    unset = fn -> CMS.Communities.unset_tag(article, tag.id, owner, Ecto.UUID.generate()) end
    assert {:error, :baseline_missing} = record.("tags", operation, 0, set)
    assert {:ok, 1} = record.("baseline", Ecto.UUID.generate(), 0, fn -> {:ok, article} end)
    assert {:ok, 2} = record.("tags", operation, 0, set)
    rule = query(leaf("tag", tag.slug))
    assert {:matched, first} = topic_match(fixture, resource, rule)
    assert {:ok, 3} = record.("tags", operation, 1, unset)
    assert {:not_matched, _} = topic_match(fixture, resource, rule)
    assert {:error, :duplicate_step} = record.("tags", operation, 0, set)
    assert {:not_matched, _} = topic_match(fixture, resource, rule)
    assert {:ok, 4} = record.("tags", Ecto.UUID.generate(), 0, set)
    assert {:matched, ^first} = topic_match(fixture, resource, rule)

    assert {:ok, 5} =
             record.("publish", Ecto.UUID.generate(), 0, fn ->
               {:ok, publish_title(fixture, resource, "标签恢复后发布")}
             end)

    rows =
      Repo.all(
        from(f in CMS.Model.BindingMatchFact,
          where: f.instance_id == ^resource.scope_ref,
          order_by: [asc: f.revision]
        )
      )

    tags = [%{"id" => tag.id, "slug" => tag.slug}]

    assert [
             [1, "baseline", [], _, _],
             [2, "tags", ^tags, _, _],
             [3, "tags", [], _, _],
             [4, "tags", ^tags, _, _],
             [5, "publish", ^tags, snapshot, _]
           ] = Enum.map(rows, &[&1.revision, &1.type, &1.tags, &1.snapshot_id, &1.occurred_at])

    assert snapshot == Repo.get!(ArticlePublic, article.id).snapshot_id
    assert Enum.all?(rows, &(&1.occurred_at.utc_offset == 0))
    assert {:ok, ^rows} = Test.BindingMatchFacts.interval(rows, 1, 5, :isolated)

    assert {:pending, :history_gap} =
             Test.BindingMatchFacts.interval(List.delete_at(rows, 2), 1, 5, :isolated)

    assert {:pending, :history_gap} = Test.BindingMatchFacts.interval(tl(rows), 2, 5, :isolated)

    for invalid <- [
          [%{hd(rows) | type: "tags"} | tl(rows)],
          [%{hd(rows) | revision: 0} | tl(rows)],
          List.update_at(rows, 1, &%{&1 | type: "baseline"}),
          List.update_at(rows, 2, &%{&1 | instance_id: resource.scope_ref + 1})
        ] do
      assert {:pending, :history_gap} = Test.BindingMatchFacts.interval(invalid, 1, 5, :isolated)
    end

    assert {:pending, :history_gap} = Test.BindingMatchFacts.interval(tl(rows), 1, 5, :isolated)
    assert {:pending, :history_gap} = Test.BindingMatchFacts.interval(rows, 1, 6, :isolated)

    assert {:ok, ^rows} =
             Test.BindingMatchFacts.interval(Enum.reverse([hd(rows) | rows]), 1, 5, :isolated)

    assert {:pending, :history_gap} = Test.BindingMatchFacts.interval([], 1, 1, :isolated)

    head = Repo.get!(ArticlePublic, article.id)
    target = %{resource | snapshot_id: head.snapshot_id}
    assert {:matched, _} = topic_match(fixture, target, rule)

    assert {:ok, renamed} =
             CMS.Communities.update_tag(
               tag.id,
               %{slug: "renamed-topic"},
               owner,
               Ecto.UUID.generate()
             )

    assert renamed.slug == "renamed-topic"
    assert {:not_matched, _} = topic_match(fixture, target, rule)
    assert {:matched, _} = topic_match(fixture, target, query(leaf("tag", renamed.slug)))
    assert {:ok, _} = CMS.Communities.delete_tag(tag.id, owner, Ecto.UUID.generate())
    assert {:not_matched, _} = topic_match(fixture, target, query(leaf("tag", renamed.slug)))

    assert 5 ==
             Repo.aggregate(
               from(f in CMS.Model.BindingMatchFact, where: f.instance_id == ^resource.scope_ref),
               :max,
               :revision
             )

    assert {:pending, :coverage_unverified} =
             Test.BindingMatchFacts.interval(rows, 1, 5, :unverified)
  end

  test "MEH-09：改名和删除覆盖同社区的多个实例，维护绕行保持待核实", fixture do
    %{site: site, article: article, owner: owner, resource: resource} = fixture
    {_, second, _, _} = mock_article(:post, site, owner)
    instance = Repo.get_by!(BindingInstance, article_id: second.id, community_id: site.id)

    other = %{
      resource
      | article_id: second.id,
        scope_ref: instance.id,
        snapshot_id: Repo.get!(ArticlePublic, second.id).snapshot_id
    }

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    for {target, post} <- [{resource, article}, {other, second}] do
      assert {:ok, 1} =
               Test.BindingMatchFacts.record(target, "baseline", Ecto.UUID.generate(), 0, fn ->
                 {:ok, post}
               end)

      assert {:ok, 2} =
               Test.BindingMatchFacts.record(target, "tags", Ecto.UUID.generate(), 0, fn ->
                 CMS.Communities.set_tag(post, tag.id, owner, Ecto.UUID.generate())
               end)
    end

    operation = Ecto.UUID.generate()

    rename = fn ->
      CMS.Communities.update_tag(tag.id, %{slug: "topic-shared"}, owner, Ecto.UUID.generate())
    end

    assert {:ok, renamed} = Test.BindingMatchFacts.record_taxonomy(tag, operation, rename)
    assert Map.new(renamed) == %{resource.scope_ref => 3, other.scope_ref => 3}

    assert {:error, :duplicate_step} =
             Test.BindingMatchFacts.record_taxonomy(tag, operation, rename)

    for target <- [resource, other] do
      assert {:not_matched, _} = topic_match(fixture, target, query(leaf("tag", tag.slug)))
      assert {:matched, _} = topic_match(fixture, target, query(leaf("tag", "topic-shared")))
    end

    assert {:ok, removed} =
             Test.BindingMatchFacts.record_taxonomy(tag, Ecto.UUID.generate(), fn ->
               CMS.Communities.delete_tag(tag.id, owner, Ecto.UUID.generate())
             end)

    assert Map.new(removed) == %{resource.scope_ref => 4, other.scope_ref => 4}

    histories =
      for target <- [resource, other] do
        rows =
          Repo.all(
            from(f in CMS.Model.BindingMatchFact,
              where: f.instance_id == ^target.scope_ref,
              order_by: [asc: f.revision]
            )
          )

        assert [
                 [1, [], _],
                 [2, [_], _],
                 [3, [%{"slug" => "topic-shared"}], ^operation],
                 [4, [], _]
               ] =
                 Enum.map(rows, &[&1.revision, &1.tags, &1.operation_ref])

        assert {:ok, ^rows} = Test.BindingMatchFacts.interval(rows, 1, 4, :isolated)

        assert {:not_matched, _} =
                 topic_match(fixture, target, query(leaf("tag", "topic-shared")))

        rows
      end

    [left, right] = histories

    assert {:pending, :history_gap} =
             Test.BindingMatchFacts.interval([hd(left) | tl(right)], 1, 4, :isolated)

    assert {:ok, external} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Communities.Tags.Maintenance.add(article, external.id, Ecto.UUID.generate())

    assert {:matched, _} = topic_match(fixture, resource, query(leaf("tag", external.slug)))
    assert {:not_matched, _} = topic_match(fixture, other, query(leaf("tag", external.slug)))

    assert {:pending, :coverage_unverified} =
             Test.BindingMatchFacts.interval([], 1, 4, :unverified)
  end

  test "MEH-09：维护命令按真实操作引用采集，绕行的设撤仍缺连续证明", fixture do
    %{site: site, article: article, owner: owner, resource: resource} = fixture

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, 1} =
             Test.BindingMatchFacts.record(resource, "baseline", Ecto.UUID.generate(), 0, fn ->
               {:ok, article}
             end)

    rule = query(leaf("tag", tag.slug))
    assert {:not_matched, before} = topic_match(fixture, resource, rule)

    for {action, revision, outcome} <- [{:add, 2, :matched}, {:remove, 3, :not_matched}] do
      operation = Ecto.UUID.generate()

      assert {:ok, ^revision} =
               Test.BindingMatchFacts.record(resource, "tags", operation, 0, fn ->
                 case action do
                   :add -> CMS.Communities.Tags.Maintenance.add(article, tag.id, operation)
                   :remove -> CMS.Communities.Tags.Maintenance.remove(article, tag.id, operation)
                 end
               end)

      assert {^outcome, _} = topic_match(fixture, resource, rule)

      fact =
        Repo.get_by!(CMS.Model.BindingMatchFact,
          instance_id: resource.scope_ref,
          revision: revision
        )

      assert fact.operation_ref == operation
      assert fact.snapshot_id == resource.snapshot_id
      event = Repo.get_by!(Event, operation_ref: operation, event: "community.taxonomy_changed")
      assert event.resource_id == to_string(site.id)
      assert event.data["thread"] == "post"
    end

    rows =
      Repo.all(
        from(f in CMS.Model.BindingMatchFact,
          where: f.instance_id == ^resource.scope_ref,
          order_by: [asc: f.revision]
        )
      )

    assert {:ok, ^rows} = Test.BindingMatchFacts.interval(rows, 1, 3, :isolated)
    assert {:ok, _} = CMS.Communities.Tags.Maintenance.add(article, tag.id, Ecto.UUID.generate())
    assert {:matched, _} = topic_match(fixture, resource, rule)

    assert {:ok, _} =
             CMS.Communities.Tags.Maintenance.remove(article, tag.id, Ecto.UUID.generate())

    assert {:not_matched, ^before} = topic_match(fixture, resource, rule)

    assert {:pending, :coverage_unverified} =
             Test.BindingMatchFacts.interval(rows, 1, 3, :unverified)
  end

  test "MEH-09：创建时的批量标签只作为基线，之前的区间无法追溯", fixture do
    %{site: site, owner: owner, resource: resource} = fixture

    tags =
      for _ <- 1..2 do
        assert {:ok, tag} =
                 CMS.Communities.create_tag(
                   site,
                   :post,
                   mock_attrs(:community_tag),
                   owner,
                   Ecto.UUID.generate()
                 )

        tag
      end

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})
    attrs = Map.put(attrs, :community_tags, Enum.map(tags, & &1.id))
    command = Ecto.UUID.generate()

    assert {:ok, post} =
             create_published_article(site, :post, attrs, owner, command_id: command)

    instance = Repo.get_by!(BindingInstance, article_id: post.id, community_id: site.id)
    public = Repo.get!(ArticlePublic, post.id)

    target = %{
      resource
      | article_id: post.id,
        scope_ref: instance.id,
        snapshot_id: public.snapshot_id
    }

    assert {:pending, :history_gap} = Test.BindingMatchFacts.interval([], 1, 1, :isolated)

    receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command)

    assert {:ok, 1} =
             Test.BindingMatchFacts.record(target, "baseline", receipt.operation_ref, 0, fn ->
               {:ok, post}
             end)

    row = Repo.get_by!(CMS.Model.BindingMatchFact, instance_id: target.scope_ref, revision: 1)
    assert row.snapshot_id == public.snapshot_id
    assert row.tags == Enum.map(Enum.sort_by(tags, & &1.id), &%{"id" => &1.id, "slug" => &1.slug})
    assert {:ok, [^row]} = Test.BindingMatchFacts.interval([row], 1, 1, :isolated)
    assert {:pending, :history_gap} = Test.BindingMatchFacts.interval([row], 0, 1, :isolated)

    for tag <- tags do
      assert {:ok, {:matched, _}} =
               Search.match(target, query(leaf("tag", tag.slug)), fixture.ctx)
    end
  end

  @tag committed: true
  test "MEH-09：两个连接竞争同一实例，迟到写入从最新修订继续" do
    alias Ecto.Adapters.SQL.Sandbox

    Sandbox.unboxed_run(Repo, fn ->
      {site, article, _, owner} = mock_article(:post)
      instance = Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)
      scope = %{article_id: article.id, community_ref: site.ref, scope_ref: instance.id}

      assert {:ok, tag} =
               CMS.Communities.create_tag(
                 site,
                 :post,
                 mock_attrs(:community_tag),
                 owner,
                 Ecto.UUID.generate()
               )

      try do
        assert {:ok, 1} =
                 Test.BindingMatchFacts.record(scope, "baseline", Ecto.UUID.generate(), 0, fn ->
                   {:ok, article}
                 end)

        parent = self()

        run = fn role, change ->
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.checkout(fn ->
                pid =
                  Repo.one!(
                    from(a in "pg_stat_activity",
                      where: a.pid == fragment("pg_backend_pid()"),
                      select: a.pid
                    )
                  )

                send(parent, {role, pid})
                Test.BindingMatchFacts.record(scope, "tags", Ecto.UUID.generate(), 0, change)
              end)
            end)
          end)
        end

        first =
          run.(:first, fn ->
            send(parent, :locked)

            receive do
              :continue -> CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
            after
              10_000 -> {:error, :timeout}
            end
          end)

        assert_receive {:first, holder}, 5000
        assert_receive :locked, 5000

        second =
          run.(:second, fn ->
            CMS.Communities.unset_tag(article, tag.id, owner, Ecto.UUID.generate())
          end)

        assert_receive {:second, waiter}, 5000
        assert holder != waiter

        blocked =
          Enum.any?(1..100, fn _ ->
            waiting =
              Repo.exists?(
                from(a in "pg_stat_activity",
                  where:
                    a.pid == ^waiter and fragment("? = ANY(pg_blocking_pids(?))", ^holder, a.pid)
                )
              )

            unless waiting, do: Process.sleep(20)
            waiting
          end)

        send(first.pid, :continue)
        assert {:ok, 2} = Task.await(first, 10_000)
        assert {:ok, 3} = Task.await(second, 10_000)
        assert blocked

        assert [{1, []}, {2, [%{"id" => id}]}, {3, []}] =
                 Repo.all(
                   from(f in CMS.Model.BindingMatchFact,
                     where: f.instance_id == ^scope.scope_ref,
                     order_by: [asc: f.revision],
                     select: {f.revision, f.tags}
                   )
                 )

        assert id == tag.id
      after
        Repo.delete_all(
          from(f in CMS.Model.BindingMatchFact, where: f.instance_id == ^scope.scope_ref)
        )

        CMS.Communities.delete_tag(tag.id, owner, Ecto.UUID.generate())
      end
    end)
  end

  test "MEH-09：旧条件按权威字段状态暂停、恢复或终止", fixture do
    resource = {:article, :post}
    rule = query(leaf("state", "published"))
    statuses = CMS.direct_match_statuses()
    fields = CMS.direct_match_fields()
    current = Search.match_field_status(resource, "state")

    assert {:matched, proof} = topic_match(fixture, fixture.resource, rule)
    assert {:ok, :available} = current

    for status <- [
          Search.match_field_status(resource, "missing"),
          Search.match_field_status(resource, "upvotes"),
          Search.Match.resolve_status("state", Map.delete(statuses, :state), fields),
          Search.Match.resolve_status("state", statuses, Map.delete(fields, :state)),
          Search.Match.resolve_status(
            "state",
            %{statuses | state: :temporarily_unavailable},
            fields
          )
        ] do
      assert {:pending, ^proof} = recheck_field(status, proof, fixture, rule)
    end

    assert {:matched, ^proof} = recheck_field(current, proof, fixture, rule)
    retired = Search.Match.resolve_status("state", %{statuses | state: :retired}, fields)
    assert {:terminated, ^proof} = terminated = recheck_field(retired, proof, fixture, rule)
    assert ^terminated = recheck_field(current, terminated, fixture, rule)
  end

  defp recheck_field(_, {:terminated, _} = terminal, _, _), do: terminal

  defp recheck_field({:ok, :available}, _proof, fixture, rule) do
    topic_match(fixture, fixture.resource, rule)
  end

  defp recheck_field({:ok, :retired}, proof, _fixture, _rule), do: {:terminated, proof}
  defp recheck_field({:ok, _}, proof, _fixture, _rule), do: {:pending, proof}

  test "MEH-09：撤权重授后旧代次与旧领取权不能写回", fixture do
    %{site: site, owner: owner, article: article, resource: resource} = fixture

    grant = fn enabled ->
      assert {:ok, admin} =
               Test.PassportFixture.grant_community(owner, site.slug, %{"review.read" => enabled})

      admin
    end

    first = grant.(true)
    rule = query(leaf("state", "published"))
    assert {:matched, original} = topic_match(fixture, resource, rule)
    revoked = grant.(false)
    restored = grant.(true)
    assert first.id == restored.id
    assert first.revision < revoked.revision and revoked.revision < restored.revision
    assert {:matched, ^original} = topic_match(fixture, resource, rule)

    next = publish_title(fixture, resource, "授权恢复后的发布")
    assert {:matched, latest} = topic_match(fixture, next, rule)
    assert {:superseded, _} = topic_match(fixture, resource, rule)

    now = DateTime.utc_now(:second)

    target = fn proof ->
      {proof.resource_key, proof.snapshot_id, proof.condition_digest, proof.recipient_id}
      |> :erlang.term_to_binary()
      |> Base.url_encode64()
    end

    progress =
      Repo.insert!(%GroupherServer.EventHub.Model.Progress{
        id: Ecto.UUID.generate(),
        listener_key: "meh09.topic",
        target_key: target.(latest),
        requested: restored.revision,
        captured_requested: restored.revision,
        status: :claimed,
        claim_generation: 2,
        available_at: now,
        oldest_pending_at: now,
        lease_until: DateTime.add(now, 60, :second)
      })

    write = fn proof, generation, claim ->
      key = target.(proof)

      {{count, _}, capture} =
        SqlCapture.capture(article.id, "MEH-09 隔离写回", fn ->
          Repo.update_all(
            from(p in GroupherServer.EventHub.Model.Progress,
              where:
                p.id == ^progress.id and p.target_key == ^key and p.status == :claimed and
                  p.requested == ^generation and p.captured_requested == ^generation and
                  p.claim_generation == ^claim and p.applied < ^generation
            ),
            set: [
              applied: generation,
              status: :pending,
              captured_requested: nil,
              lease_until: nil,
              oldest_pending_at: nil,
              last_applied_at: now
            ]
          )
        end)

      assert [%{verb: "UPDATE", source: "event_hub_progress"}] = capture.queries
      IO.inspect(SqlCapture.counts(capture.queries)["query-us"], label: "MEH-09 写回 SQL 微秒")
      count
    end

    assert write.(latest, first.revision, 2) == 0
    assert write.(original, restored.revision, 2) == 0
    assert write.(latest, restored.revision, 1) == 0
    assert write.(latest, restored.revision, 2) == 1
    assert write.(latest, restored.revision, 2) == 0

    assert Repo.get!(GroupherServer.EventHub.Model.Progress, progress.id).applied ==
             restored.revision
  end

  test "MEH-09：跨发布同一条件的观测与标签中断各自保留", fixture do
    %{site: site, article: article, owner: owner, resource: resource} = fixture

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    rule = query(leaf("tag", tag.slug))
    assert {:ok, :available} = Search.match_field_status({:article, :post}, "tag")
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:matched, start} = topic_match(fixture, resource, rule)
    middle = publish_title(fixture, resource, "标签仍在")
    assert {:matched, ongoing} = topic_match(fixture, middle, rule)
    assert ongoing.tag_digest == start.tag_digest
    assert ongoing.condition_digest == start.condition_digest

    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:not_matched, gap} = topic_match(fixture, middle, rule)
    assert gap.snapshot_id == ongoing.snapshot_id
    refute gap.tag_digest == ongoing.tag_digest

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:matched, ^ongoing} = topic_match(fixture, middle, rule)
    latest = publish_title(fixture, middle, "恢复后发布")
    assert {:matched, current} = topic_match(fixture, latest, rule)
    assert {:superseded, _} = topic_match(fixture, middle, rule)

    {events, _} = continuity_sources(fixture)

    base =
      Enum.find(events, &(&1.type == :publish and &1.after_snapshot_id == resource.snapshot_id))

    head = Enum.max_by(events, & &1.sequence)
    segment = Enum.filter(events, &(&1.sequence > base.sequence))
    assert {:ok, [first, second]} = publication_chain(base, head, segment)
    assert first.after_snapshot_id == gap.snapshot_id
    assert second.after_snapshot_id == current.snapshot_id

    assert {:pending, :tag_interval_unverified} =
             topic_continuity(base, head, segment, start, current)
  end

  test "MEH-09：同键端点凭据相等，无法区分持续命中与 H1→H2→H1", fixture do
    %{site: site, article: article, owner: owner, resource: resource} = fixture

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    rule = query(leaf("tag", tag.slug))
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:matched, h1} = topic_match(fixture, resource, rule)
    assert {:matched, ^h1} = topic_match(fixture, resource, rule)

    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:not_matched, h2} = topic_match(fixture, resource, rule)
    assert h2.tag_digest != h1.tag_digest
    assert h2.resource_key == h1.resource_key

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:matched, ^h1} = topic_match(fixture, resource, rule)

    next = publish_title(fixture, resource, "仅修改标题")
    assert {:matched, latest} = topic_match(fixture, next, rule)
    assert {:superseded, previous} = topic_match(fixture, resource, rule)
    assert latest.snapshot_id != h1.snapshot_id
    assert previous.snapshot_id == latest.snapshot_id

    assert Map.drop(latest, [:snapshot_id, :requested_snapshot_id]) ==
             Map.drop(h1, [:snapshot_id, :requested_snapshot_id])
  end

  test "MEH-09：真实发布链可去重和排序，但不覆盖同一快照内的标签变化", fixture do
    %{site: site, article: article, owner: owner, resource: resource} = fixture

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    rule = query(leaf("tag", tag.slug))
    {before_events, before_effects} = continuity_sources(fixture)
    base = Enum.max_by(before_events, & &1.sequence)
    assert base.after_snapshot_id == resource.snapshot_id

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:matched, start} = topic_match(fixture, resource, rule)
    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:not_matched, _} = topic_match(fixture, resource, rule)
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
    assert {:matched, ^start} = topic_match(fixture, resource, rule)

    {after_events, after_effects} = continuity_sources(fixture)
    assert MapSet.new(after_events) == MapSet.new(before_events)
    new_effects = after_effects -- before_effects
    assert length(new_effects) == 3
    assert length(Enum.uniq_by(new_effects, & &1.operation_ref)) == 3

    for effect <- new_effects do
      assert effect.resource_id == to_string(site.id)

      assert effect.data == %{
               "community" => site.slug,
               "community_id" => site.id,
               "thread" => "post"
             }
    end

    middle = publish_title(fixture, resource, "只修改标题一次")
    latest = publish_title(fixture, middle, "只修改标题两次")
    assert {:matched, current} = topic_match(fixture, latest, rule)
    assert current.resource_key == start.resource_key
    assert current.tag_digest == start.tag_digest

    {events, effects} = continuity_sources(fixture)
    assert MapSet.new(effects) == MapSet.new(after_effects)
    head = Enum.max_by(events, & &1.sequence)
    segment = Enum.filter(events, &(&1.sequence > base.sequence))

    [page] = publication_page(base, head)
    assert {:pending, :article_history_gap} = publication_chain(base, head, [page])

    {rest, last} =
      Enum.map_reduce(tl(segment), page, fn _, cursor ->
        [event] = publication_page(cursor, head)
        {event, event}
      end)

    assert last == head
    assert [page | rest] == Enum.sort_by(segment, & &1.sequence)
    assert publication_page(head, head) == []

    assert {:pending, :tag_interval_unverified} =
             topic_continuity(base, head, rest ++ [page, page], start, current)

    assert {:ok, [first, second]} = publication_chain(base, head, [head | segment])
    assert first.after_snapshot_id == middle.snapshot_id
    assert second.after_snapshot_id == latest.snapshot_id
    assert first.before_snapshot_id == resource.snapshot_id
    assert second.before_snapshot_id == middle.snapshot_id
    assert first.previous_event_id == nil and second.previous_event_id == nil
    assert first.id != second.id and first.operation_ref != second.operation_ref

    missing_middle = Enum.reject(segment, &(&1.id == first.id))

    assert {:pending, :article_history_gap} =
             topic_continuity(base, head, missing_middle, start, current)

    missing_tail = Enum.reject(segment, &(&1.id == head.id))

    assert {:pending, :article_history_gap} =
             topic_continuity(base, head, missing_tail, start, current)

    assert {:pending, :tag_interval_unverified} =
             topic_continuity(base, head, [head | segment], start, current)

    later_ctx = %{fixture.ctx | anchor: DateTime.add(fixture.ctx.anchor, 1, :second)}
    assert {:matched, later} = topic_match(%{fixture | ctx: later_ctx}, latest, rule)

    assert {:pending, :input_boundary_mismatch} =
             topic_continuity(base, head, segment, start, later)

    assert {:matched, other_condition} =
             topic_match(fixture, latest, query(leaf("state", "published")))

    assert {:pending, :input_boundary_mismatch} =
             topic_continuity(base, head, segment, start, other_condition)
  end

  defp continuity_sources(%{article: article, site: site}) do
    resource_id = to_string(site.id)

    {{:ok, sources}, capture} =
      SqlCapture.capture(article.id, "MEH-09 来源记录", fn ->
        events = Repo.all(from(event in ArticleEvent, where: event.article_id == ^article.id))

        effects =
          Repo.all(
            from(effect in Event,
              where:
                effect.resource_type == "community" and effect.resource_id == ^resource_id and
                  effect.event == "community.taxonomy_changed"
            )
          )

        {:ok, {events, effects}}
      end)

    assert capture.status == "collected"

    assert Enum.map(capture.queries, &{&1.verb, &1.source}) ==
             [{"SELECT", "article_events"}, {"SELECT", "outbox_events"}]

    IO.inspect(SqlCapture.counts(capture.queries)["query-us"], label: "MEH-09 来源 SQL 微秒")
    sources
  end

  defp publication_page(cursor, head) do
    assert cursor.article_id == head.article_id

    {events, capture} =
      SqlCapture.capture(cursor.article_id, "MEH-09 发布分页", fn ->
        Repo.all(
          from(event in ArticleEvent,
            where:
              event.article_id == ^cursor.article_id and event.sequence > ^cursor.sequence and
                event.sequence <= ^head.sequence,
            order_by: [asc: event.sequence],
            limit: 1
          )
        )
      end)

    assert Enum.map(capture.queries, &{&1.verb, &1.source}) == [{"SELECT", "article_events"}]
    IO.inspect(SqlCapture.counts(capture.queries)["query-us"], label: "MEH-09 分页 SQL 微秒")
    events
  end

  # 仅验证夹具从真实 ArticleEvent 取得的有界发布链，不生成话题证明。
  defp publication_chain(base, head, delivered) do
    ordered = delivered |> Enum.uniq() |> Enum.sort_by(& &1.sequence)
    publications = Enum.filter(ordered, &(&1.type == :publish))

    linked? =
      [base | ordered]
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.all?(fn [previous, event] ->
        event.article_id == base.article_id and event.sequence == previous.sequence + 1
      end)

    snapshots_linked? =
      [base | publications]
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.all?(fn [previous, event] ->
        event.before_snapshot_id == previous.after_snapshot_id
      end)

    if linked? and snapshots_linked? and List.last(ordered, base) == head do
      {:ok, publications}
    else
      {:pending, :article_history_gap}
    end
  end

  defp topic_continuity(base, head, delivered, start, current) do
    dimensions =
      ~w(resource_key community_ref recipient_id anchor condition_digest matching_semantics_version)a

    if start.snapshot_id == base.after_snapshot_id and
         current.snapshot_id == head.after_snapshot_id and
         Map.take(start, dimensions) == Map.take(current, dimensions) do
      case publication_chain(base, head, delivered) do
        {:ok, _publications} -> {:pending, :tag_interval_unverified}
        {:pending, _} = pending -> pending
      end
    else
      {:pending, :input_boundary_mismatch}
    end
  end

  defp topic_match(fixture, resource, rule) do
    assert {{:ok, %{"topic" => {:ok, {outcome, proof}}}}, capture} =
             SqlCapture.capture(fixture.article.id, "MEH-09 Post match", fn ->
               Search.batch_match(resource, [%{key: "topic", query: rule}], fixture.ctx)
             end)

    assert [%{verb: "SELECT", source: "articles"}] = capture.queries
    counts = SqlCapture.counts(capture.queries)
    IO.inspect({outcome, counts["sql-count"], counts["query-us"]}, label: "MEH-09")
    {outcome, proof}
  end

  defp publish_title(fixture, resource, title) do
    %{article: article, site: site, owner: owner} = fixture
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    public = publish_edit(article, site, copy, owner, resource.snapshot_id, title)
    %{resource | snapshot_id: public.snapshot_id}
  end

  test "不同收件人不共享授权，原范围换绑和越社区规则分别拒绝", fixture do
    %{site: site, article: article, owner: owner, ctx: ctx, resource: resource} = fixture
    {:ok, other} = mock_community(owner)

    for scope <- [site, other] do
      assert {:ok, _} =
               Test.PassportFixture.grant_community(owner, scope.slug, %{"article.mirror" => true})
    end

    assert {:ok, _} = CMS.mirror_article(other, article.id, [], owner, site, Ecto.UUID.generate())
    mirror = Repo.get_by!(BindingInstance, article_id: article.id, community_id: other.id)
    rule = query(leaf("state", "published"))
    assert {:ok, :inaccessible} = Search.match(%{resource | scope_ref: mirror.id}, rule, ctx)

    assert {:error, :unsupported_match_condition} =
             Search.match(resource, Map.put(rule, "communities", [other.ref]), ctx)

    other_ctx = %{ctx | communities: [other.ref]}
    old = %{resource | scope_ref: mirror.id, community_ref: other.ref}
    assert {:ok, {:matched, old_proof}} = Search.match(old, rule, other_ctx)
    assert {:ok, _} = CMS.unmirror_article(other, article.id, owner, Ecto.UUID.generate())
    assert {:ok, :inaccessible} = Search.match(old, rule, other_ctx)
    assert {:ok, _} = CMS.mirror_article(other, article.id, [], owner, site, Ecto.UUID.generate())

    fresh =
      Repo.one!(
        Ecto.Query.from(i in BindingInstance,
          where:
            i.article_id == ^article.id and i.community_id == ^other.id and is_nil(i.closed_at)
        )
      )

    refute fresh.id == mirror.id
    assert {:ok, :inaccessible} = Search.match(old, rule, other_ctx)

    assert {:ok, {:matched, fresh_proof}} =
             Search.match(%{old | scope_ref: fresh.id}, rule, other_ctx)

    assert old_proof.resource_key == {:article, :post, article.id, mirror.id}
    assert fresh_proof.resource_key == {:article, :post, article.id, fresh.id}
    assert old_proof.community_ref == fresh_proof.community_ref

    head =
      Repo.one!(
        from(e in ArticleEvent,
          where: e.article_id == ^article.id,
          order_by: [desc: e.sequence],
          limit: 1
        )
      )

    assert {:pending, :input_boundary_mismatch} =
             topic_continuity(head, head, [], old_proof, fresh_proof)

    {:ok, reviewer} = db_insert(:user)

    assert {:ok, _} =
             Test.PassportFixture.grant_community(reviewer, site.slug, %{"review.read" => true})

    candidates = [
      %{key: "owner", query: rule},
      %{key: "reviewer", query: rule, actor: reviewer.id}
    ]

    assert {:ok,
            %{
              "owner" => {:ok, {:matched, owner_proof}},
              "reviewer" => {:ok, {:matched, reviewer_proof}}
            }} =
             Search.batch_match(resource, candidates, ctx)

    assert owner_proof.recipient_id == owner.id
    assert reviewer_proof.recipient_id == reviewer.id

    assert {:ok, _} =
             Test.PassportFixture.grant_community(reviewer, site.slug, %{"review.read" => false})

    swapped = [
      %{key: "owner", query: rule, actor: reviewer.id},
      %{key: "reviewer", query: rule, actor: owner.id}
    ]

    assert {:ok, %{"owner" => {:ok, {:matched, first}}, "reviewer" => {:ok, {:matched, second}}}} =
             Search.batch_match(resource, swapped, ctx)

    assert first.recipient_id == reviewer.id
    assert second.recipient_id == owner.id
    assert second.candidate_key == "reviewer"

    assert {:ok, _} =
             Test.PassportFixture.grant_community(reviewer, site.slug, %{"review.read" => true})

    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: article.id)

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

    assert_direct_key(rule, %{fixture | ctx: %{ctx | actor: nil}}, false)

    assert {:ok, %{"reviewer" => {:ok, :inaccessible}, "owner" => {:ok, :inaccessible}}} =
             Search.batch_match(resource, candidates, ctx)

    assert {:ok, _} =
             Test.PassportFixture.grant_community(reviewer, site.slug, %{"review.read" => false})

    assert {{:ok, %{"owner" => {:ok, :inaccessible}, "reviewer" => {:ok, :inaccessible}}},
            capture} =
             SqlCapture.capture(article.id, "Post match 分读者", fn ->
               Search.batch_match(resource, candidates, ctx)
             end)

    assert Enum.map(capture.queries, &{&1.verb, &1.source}) ==
             List.duplicate({"SELECT", "articles"}, 2)

    counts = SqlCapture.counts(capture.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "M1 两收件人")

    batch =
      for n <- 1..32 do
        actor = if rem(n, 2) == 0, do: owner.id, else: reviewer.id
        %{key: "recipient-#{n}", query: rule, actor: actor}
      end

    {{:ok, results}, capture} =
      SqlCapture.capture(article.id, "M1 分读者批量", fn ->
        Search.batch_match(resource, batch, ctx)
      end)

    counts = SqlCapture.counts(capture.queries)
    assert counts["sql-count"] == 2
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "M1 32 条分读者")
    assert {:ok, ^results} = Search.batch_match(resource, Enum.reverse(batch), ctx)
    assert map_size(results) == 32

    for entry <- batch do
      assert results[entry.key] == {:ok, :inaccessible}
    end

    assert {:ok, _} =
             Test.PassportFixture.grant_community(reviewer, site.slug, %{"review.read" => true})

    assert {:ok, %{"reviewer" => {:ok, :inaccessible}, "owner" => {:ok, :inaccessible}}} =
             Search.batch_match(resource, Enum.reverse(candidates), ctx)
  end

  defp publish_edit(article, site, work, owner, previous, title) do
    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               site,
               work.id,
               %{title: title},
               work.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(:last_publish_time, owner,
               minutes: -60
             )

    assert {:ok, %{public: public}} =
             CMS.Articles.publish_article(
               article,
               site,
               %{working_copy_id: work.id, revision: saved.revision},
               previous,
               owner,
               Ecto.UUID.generate()
             )

    public
  end

  defp assert_direct_key(rule, fixture, expected?) do
    {:ok, registry} = Search.registry([CMS])
    ctx = %{fixture.ctx | registry: registry, entry: :global, purpose: :global_search}

    assert {:ok, %{entries: rows}} = Search.run(rule, ctx, nil)

    assert Enum.any?(
             rows,
             &(&1.id == fixture.article.id and
                 &1.binding_id == fixture.binding.physical_binding_id)
           ) == expected?
  end

  defp query(filter) do
    %{
      "version" => 1,
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"and" => [leaf("type", "article"), leaf("thread", "post"), filter]}
        }
      ]
    }
  end

  defp leaf(field, value), do: %{"field" => field, "op" => "eq", "value" => value}
end
