defmodule GroupherServer.Search.MatchDirectTest do
  @moduledoc "用原生 Post、绑定、标签和 Gate 对照指定资源的直接匹配。"
  use GroupherServer.TestMate, async: false

  require Ecto.Query
  alias GroupherServer.{CMS, Performance, Repo, Search, Test}
  alias CMS.Model.{ArticleLifecycle, ArticlePublic, ArticleWorkingCopy, BindingInstance}
  alias Performance.SqlCapture
  alias Search.Ctx

  setup do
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
          Search.match_many(resource, batch, ctx)
        end)

      counts = SqlCapture.counts(capture.queries)
      assert counts["sql-count"] == 1
      IO.inspect({size, counts["sql-count"], counts["query-us"]}, label: "M1 批量")
      assert {:ok, ^results} = Search.match_many(resource, Enum.reverse(batch), ctx)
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
             Search.match_many(
               resource,
               [%{key: "extra", query: hd(candidates).query} | candidates],
               ctx
             )
  end

  test "不同锚点与无效条件独立核验，禁止未开放统计和时间字段", fixture do
    %{resource: resource, ctx: ctx} = fixture
    rule = query(leaf("state", "published"))
    later = DateTime.add(ctx.anchor, 60, :second)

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

    assert {:ok, results} = Search.match_many(resource, candidates, ctx)
    assert {:ok, ^results} = Search.match_many(resource, Enum.reverse(candidates), ctx)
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
               Search.match_many(resource, Enum.reverse(candidates), ctx)
             end)

    assert %{
             "archived" => {:ok, {:not_matched, before_state}},
             "tagged" => {:ok, {:not_matched, before_tag}},
             "unsupported" => {:error, :invalid_filter},
             "fulltext" => {:error, :unsupported_match_condition}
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
             Search.match_many(resource, candidates, ctx)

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
             Search.match_many(resource, candidates, ctx)

    assert after_state.lifecycle == {:archived, lifecycle.version + 1}
    assert after_state.snapshot_id == resource.snapshot_id

    assert after_state.tag_digest == after_tag.tag_digest and
             tag_same.tag_digest == after_tag.tag_digest

    assert_direct_key(archived, fixture, true)

    assert {:error, :invalid_candidate_key} =
             Search.match_many(resource, List.duplicate(hd(candidates), 2), ctx)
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
    %{site: site, article: article, owner: owner, ctx: ctx, resource: resource} = fixture
    rule = query(leaf("state", "published"))
    unknown = Ecto.UUID.generate()

    assert {:ok, {:not_ready, pending}} =
             Search.match(%{resource | snapshot_id: unknown}, rule, ctx)

    assert pending.requested_snapshot_id == unknown
    assert pending.snapshot_id == resource.snapshot_id

    assert {:ok, :inaccessible} =
             Search.match(%{resource | scope_ref: resource.scope_ref + 1}, rule, ctx)

    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert %{operation_ref: operation} =
             Repo.get_by!(CMS.Model.ArticleEvent, article_id: article.id, type: :create)

    assert %{operation_ref: ^operation, after_snapshot_id: snapshot} =
             Repo.get_by!(CMS.Model.ArticleEvent, article_id: article.id, type: :publish)

    assert snapshot == resource.snapshot_id
    head = publish_edit(article, site, copy, owner, resource.snapshot_id, "另一个公开版本")
    assert {:ok, {:superseded, proof}} = Search.match(resource, rule, ctx)
    assert proof.requested_snapshot_id == resource.snapshot_id
    assert proof.snapshot_id == head.snapshot_id

    assert {:ok, {:matched, _}} =
             Search.match(%{resource | snapshot_id: head.snapshot_id}, rule, ctx)

    title = query(%{"field" => "title", "op" => "prefix", "value" => "另一个"})

    assert {:ok, {:matched, _}} =
             Search.match(%{resource | snapshot_id: head.snapshot_id}, title, ctx)

    assert_direct_key(title, fixture, true)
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
    assert {:ok, {:matched, _}} = Search.match(old, rule, other_ctx)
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
    assert {:ok, {:matched, _}} = Search.match(%{old | scope_ref: fresh.id}, rule, other_ctx)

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
             Search.match_many(resource, candidates, ctx)

    assert owner_proof.recipient_id == owner.id
    assert reviewer_proof.recipient_id == reviewer.id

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
             Search.match_many(resource, candidates, ctx)

    assert {:ok, _} =
             Test.PassportFixture.grant_community(reviewer, site.slug, %{"review.read" => false})

    assert {{:ok, %{"owner" => {:ok, :inaccessible}, "reviewer" => {:ok, :inaccessible}}},
            capture} =
             SqlCapture.capture(article.id, "Post match 分读者", fn ->
               Search.match_many(resource, candidates, ctx)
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
        Search.match_many(resource, batch, ctx)
      end)

    counts = SqlCapture.counts(capture.queries)
    assert counts["sql-count"] == 2
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "M1 32 条分读者")
    assert {:ok, ^results} = Search.match_many(resource, Enum.reverse(batch), ctx)
    assert map_size(results) == 32

    for entry <- batch do
      assert results[entry.key] == {:ok, :inaccessible}
    end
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
