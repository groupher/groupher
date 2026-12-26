defmodule GroupherServer.Search.MatchDirectTest do
  @moduledoc "用原生 Post、绑定、标签和 Gate 对照指定资源的直接匹配。"
  use GroupherServer.TestMate, async: false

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

  defp topic_match(fixture, resource, rule) do
    assert {{:ok, %{"topic" => {:ok, {outcome, proof}}}}, capture} =
             SqlCapture.capture(fixture.article.id, "MEH-09 Post match", fn ->
               Search.match_many(resource, [%{key: "topic", query: rule}], fixture.ctx)
             end)

    assert [%{verb: "SELECT", source: "articles"}] = capture.queries
    counts = SqlCapture.counts(capture.queries)
    IO.inspect({outcome, counts["sql-count"], counts["query-us"]}, label: "MEH-09")
    {outcome, proof}
  end

  defp publish_title(fixture, resource, title) do
    %{article: article, site: site, owner: owner} = fixture
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               site,
               copy.id,
               %{title: title},
               copy.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(:last_publish_time, owner,
               minutes: -60
             )

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               site,
               %{working_copy_id: saved.id, revision: saved.revision},
               resource.snapshot_id,
               owner,
               Ecto.UUID.generate()
             )

    %{resource | snapshot_id: Repo.get!(ArticlePublic, article.id).snapshot_id}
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

    {:ok, reviewer} = db_insert(:user)

    assert {:ok, _} =
             Test.PassportFixture.grant_community(reviewer, site.slug, %{"review.read" => true})

    candidates = [
      %{key: "owner", query: rule},
      %{key: "reviewer", query: rule, actor: reviewer.id}
    ]

    assert {:ok, %{"reviewer" => {:ok, {:matched, _}}}} =
             Search.match_many(resource, candidates, ctx)

    assert {:ok, _} =
             Test.PassportFixture.grant_community(reviewer, site.slug, %{"review.read" => false})

    assert {{:ok, %{"owner" => {:ok, {:matched, _}}, "reviewer" => {:ok, :inaccessible}}},
            capture} =
             SqlCapture.capture(article.id, "Post match 分读者", fn ->
               Search.match_many(resource, candidates, ctx)
             end)

    assert Enum.map(capture.queries, &{&1.verb, &1.source}) ==
             List.duplicate({"SELECT", "articles"}, 2)

    counts = SqlCapture.counts(capture.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "M1 两收件人")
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
