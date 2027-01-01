defmodule GroupherServer.Search.MatchTopicContractTest do
  @moduledoc "公开 Post 的话题准入、逐字段同键等价与批量输入凭据。"

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Performance, Repo, Search}
  alias Search.Model.WriterState
  alias CMS.Model.{ArticlePublic, ArticleWorkingCopy, BindingInstance}
  alias Performance.SqlCapture
  alias Search.Ctx

  setup do
    {site, article, _, owner} = mock_article(:post)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)
    publication = Repo.get!(ArticlePublic, article.id)
    {:ok, reader} = db_insert(:user)

    resource = %{
      type: :article,
      thread: :post,
      article_id: article.id,
      scope_ref: binding.id,
      community_ref: site.ref,
      snapshot_id: publication.snapshot_id
    }

    ctx = %Ctx{
      registry: %{},
      purpose: :subscription_match,
      entry: :match,
      actor: reader.id,
      communities: [site.ref],
      anchor: ~U[2026-12-28 00:00:00Z]
    }

    %{resource: resource, ctx: ctx, article: article, site: site, owner: owner, binding: binding}
  end

  test "全文只使用原版证据，缺修订或停流时等待", %{site: site, owner: owner, ctx: ctx} do
    previous = Application.fetch_env!(:groupher_server, :event_hub_live_scopes)

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, previous)
      Application.delete_env(:groupher_server, :search_writer_target)
      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:search])
    EventHub.install_registry!()
    target = %{provider: "isolated", account: "topic", environment: "test", index: "artiments"}
    assert {:ok, state} = Search.IndexOwnership.bind(target, Ecto.UUID.generate())
    Application.put_env(:groupher_server, :search_writer_target, Map.put(target, :generation, 1))
    attrs = mock_attrs(:post, %{title: "Docker alpha"})
    assert {:ok, article} = create_published_article(site, :post, attrs, owner)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)

    assert {:ok, {_, [resource]}} =
             Repo.transact_result(fn -> CMS.search_rebuild_batch({binding, :post}, nil, 10) end)

    assert {:ok, _} = Search.persist_documents([resource])
    rule = query(site.ref, leaf("thread", "eq", "post")) |> Map.put("text", "Docker")
    assert {:ok, {:not_ready, _}} = Search.match(resource, rule, ctx)
    assert {:error, :legacy_frozen} = CMS.SearchArtiments.search(%{text: "Docker"}, nil)

    # 仅在沙箱内构造已接管写权，完整排空由独立接管演练验证。
    assert %WriterState{} = Repo.update!(Ecto.Changeset.change(state, mode: :owned))

    {{:ok, {:matched, proof}}, capture} =
      SqlCapture.capture(article.id, "话题全文", fn -> Search.match(resource, rule, ctx) end)

    assert proof.matching_semantics_version == "post-fulltext:1"
    assert proof.index_watermark == resource.article_revision
    assert proof.snapshot_id == resource.snapshot_id
    IO.inspect(SqlCapture.counts(capture.queries), label: "话题全文 SQL")

    assert {:ok, {:not_matched, _}} =
             Search.match(resource, Map.put(rule, "text", "absentword"), ctx)

    assert {:ok, {:not_ready, _}} =
             Search.match(
               %{resource | binding_revision: resource.binding_revision + 1},
               rule,
               ctx
             )

    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               site,
               copy.id,
               %{title: "updated headline"},
               copy.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
               :last_publish_time,
               owner,
               minutes: -60
             )

    assert {:ok, %{public: public}} =
             CMS.Articles.publish_article(
               article,
               site,
               %{working_copy_id: copy.id, revision: saved.revision},
               resource.snapshot_id,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, {:not_ready, _}} = Search.match(resource, rule, ctx)

    assert {:ok, {_, [updated]}} =
             Repo.transact_result(fn -> CMS.search_rebuild_batch({binding, :post}, nil, 10) end)

    assert {:ok, _} = Search.persist_documents([updated])
    assert {:ok, {:matched, old}} = Search.match(resource, rule, ctx)
    assert old.snapshot_id == resource.snapshot_id
    assert old.current_snapshot_id == public.snapshot_id
    assert old.index_watermark == updated.article_revision
    assert {:ok, {:not_matched, _}} = Search.match(updated, rule, ctx)

    assert {:ok, {:not_matched, _}} =
             Search.match(resource, Map.put(rule, "text", "headline"), ctx)

    assert {:ok, %{mode: :paused}} = Search.IndexOwnership.pause(target, 1, Ecto.UUID.generate())
    Application.put_env(:groupher_server, :search_writer_target, Map.put(target, :generation, 2))
    assert {:ok, {:not_ready, _}} = Search.match(resource, rule, ctx)

    assert {:ok, %{mode: :owned}} =
             Search.IndexOwnership.resume_projection(target, 2, Ecto.UUID.generate())

    Application.put_env(:groupher_server, :search_writer_target, Map.put(target, :generation, 3))
    assert {:ok, {:matched, restored}} = Search.match(resource, rule, ctx)
    assert restored.index_version != old.index_version
  end

  test "当前 Topic 的五个字段逐一验证准入与检索同键真值", fixture do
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

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())

    matrix = [
      {"type", leaf("type", "eq", "article"), true},
      {"thread", leaf("thread", "eq", "post"), true},
      {"state", leaf("state", "eq", "published"), true},
      {"state-miss", leaf("state", "eq", "archived"), false},
      {"title", leaf("title", "prefix", article.title), true},
      {"title-miss", leaf("title", "prefix", Ecto.UUID.generate()), false},
      {"tag", leaf("tag", "eq", tag.slug), true},
      {"tag-miss", leaf("tag", "eq", Ecto.UUID.generate()), false}
    ]

    candidates =
      for {key, condition, _} <- matrix do
        assert {:ok, :available} =
                 Search.match_field_status({:article, :post}, condition["field"])

        assert {:ok, canonical} =
                 Search.validate_topic(query(site.ref, condition), site.ref, ctx.actor)

        %{key: key, query: canonical}
      end

    {{:ok, results}, capture} =
      SqlCapture.capture(article.id, "M1 Topic 逐字段", fn ->
        Search.batch_match(resource, candidates, ctx)
      end)

    assert [%{verb: "SELECT", source: "articles"}] = capture.queries
    counts = SqlCapture.counts(capture.queries)

    IO.inspect({length(candidates), counts["sql-count"], counts["query-us"]},
      label: "M1 Topic SQL"
    )

    assert {:ok, ^results} = Search.batch_match(resource, Enum.reverse(candidates), ctx)

    assert {:ok, registry} = Search.registry([CMS])
    search_ctx = %{ctx | registry: registry, entry: :global, purpose: :global_search}

    for {{key, _, matches?}, candidate} <- Enum.zip(matrix, candidates) do
      outcome = if matches?, do: :matched, else: :not_matched
      assert {:ok, {^outcome, proof}} = Map.fetch!(results, key)
      assert proof.candidate_key == key
      assert proof.resource_key == {:article, :post, article.id, binding.id}
      assert proof.snapshot_id == resource.snapshot_id
      assert proof.requested_snapshot_id == resource.snapshot_id
      assert proof.recipient_id == ctx.actor
      assert proof.anchor == ctx.anchor
      assert is_binary(proof.matching_semantics_version)
      assert byte_size(proof.condition_digest) == 64

      assert {:ok, %{entries: entries}} = Search.run(candidate.query, search_ctx, nil)

      assert Enum.any?(
               entries,
               &(&1.id == article.id and &1.binding_id == binding.physical_binding_id)
             ) == matches?
    end
  end

  test "歧义候选键在读取前拒绝，可信单项输入错误隔离", %{resource: resource, ctx: ctx} do
    rule = query(resource.community_ref, leaf("state", "eq", "published"))
    first = %{key: "first", query: rule}

    for invalid <- [
          first,
          %{first | key: ""},
          %{first | key: <<255>>},
          %{first | key: String.duplicate("a", 129)}
        ] do
      {result, capture} =
        SqlCapture.capture(resource.article_id, "M1 拒绝含歧义键的信封", fn ->
          Search.batch_match(resource, [first, invalid], ctx)
        end)

      assert result == {:error, :invalid_candidate_key}
      assert capture.queries == []
    end

    unsupported = query(resource.community_ref, leaf("upvotes", "eq", 0))
    ambiguous = Map.put(rule, "text", "topic")
    non_utc = %{ctx.anchor | utc_offset: 3600}

    assert {:ok, results} =
             Search.batch_match(
               resource,
               [
                 first,
                 %{key: "non-utc", query: rule, anchor: non_utc},
                 %{key: "unsupported", query: unsupported},
                 %{key: "fulltext", query: ambiguous}
               ],
               ctx
             )

    assert {:ok, {:matched, %{recipient_id: recipient}}} = results["first"]
    assert recipient == ctx.actor
    assert {:error, :invalid_match_context} = results["non-utc"]
    assert {:error, :invalid_filter} = results["unsupported"]
    assert {:ok, {:not_ready, _}} = results["fulltext"]

    assert {:error, :unsupported_match_condition} =
             Search.validate_topic(
               query(resource.community_ref, %{"not" => leaf("state", "eq", "archived")}),
               resource.community_ref,
               ctx.actor
             )
  end

  defp query(community, condition) do
    %{
      "version" => 1,
      "communities" => [community],
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{
            "and" => [leaf("type", "eq", "article"), leaf("thread", "eq", "post"), condition]
          }
        }
      ]
    }
  end

  defp leaf(field, operation, value), do: %{"field" => field, "op" => operation, "value" => value}
end
