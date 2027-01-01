Code.require_file("../../../../support/binding_match_facts.exs", __DIR__)
Code.require_file("../../../../support/topic_recheck_probe.exs", __DIR__)

defmodule GroupherServer.Test.Subs.TopicCommandsTest do
  @moduledoc "真实本人命令、原表约束与边界验证。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Messaging, Performance, Subs}
  alias CMS.Model.CommandReceipt
  alias Performance.SqlCapture
  alias Subs.Model.{Condition, Match, RuleDomain, Subscription}

  setup do
    for key <- [
          :subs_community_commands,
          :isolated_topic_commands,
          :post_publication_joint,
          :post_resource_joint,
          :post_comment_joint
        ] do
      old = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case old do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    %{site: site, actor: actor, owner: owner}
  end

  @topics """
  query OwnPostTopics($community: String!) {
    ownPostTopics(community: $community) { subscriptionId conditionId revision paused emailEnabled field keyword }
  }
  """

  @update """
  mutation UpdatePostTopic($community: String!, $commandId: ID!, $action: CommunitySubscriptionAction!,
      $subscriptionId: ID!, $conditionId: ID!, $revision: Int!, $field: PostTopicField, $keyword: String) {
    updatePostTopic(community: $community, commandId: $commandId, action: $action,
      subscriptionId: $subscriptionId, conditionId: $conditionId, revision: $revision,
      field: $field, keyword: $keyword) {
      receipt { subscriptionId conditionId revision }
      current { subscriptionId conditionId revision paused emailEnabled field keyword }
    }
  }
  """

  test "字段下线检查仅处理明确退休的条件，正常条件与原边界保持不变", f do
    assert {:ok, %{current: [condition]}} = change(f, title(f.site, "contains", "Docker"))
    before = Repo.get_by!(RuleDomain, community_ref: f.site.ref)

    assert {:ok, %{checked: 1, retired: 0, next: nil}} =
             Subs.TopicRetirement.retire_page(f.site.ref, 0)

    assert {:ok, %{checked: 0, retired: 0, next: nil}} =
             Subs.TopicRetirement.retire_page(f.site.ref, condition.condition_id)

    assert Repo.get_by!(RuleDomain, community_ref: f.site.ref) == before
    assert {:ok, [^condition]} = Subs.current_topics(f.site, f.actor)
  end

  test "原私有成员实例撤权后重入不能承接旧发生", f do
    initial = %{action: :private, member_id: 0, user_id: 0, boundary: 0}

    assert {:ok, _} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), initial)

    grant = %{action: :grant, member_id: 0, user_id: f.actor.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => id}}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), grant)

    fact = %{community_id: f.site.id, private_boundary: 2}
    row = %{member_id: id, recipient_id: f.actor.id}
    assert :eligible == Subs.TopicMembership.status(row, fact)
    revoke = %{grant | action: :revoke, member_id: id, boundary: 2}
    assert {:ok, _} = CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), revoke)
    assert :revoked == Subs.TopicMembership.status(row, fact)

    assert {:ok, %{receipt: %{"member_id" => renewed}}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 3
             })

    assert :revoked == Subs.TopicMembership.status(%{row | member_id: renewed}, fact)

    assert :eligible ==
             Subs.TopicMembership.status(%{row | member_id: renewed}, %{
               fact
               | private_boundary: 4
             })

    assert :revoked == Subs.TopicMembership.status(%{row | member_id: nil}, fact)
  end

  test "GraphQL 本人话题写后读回、重放及跨账号隔离", f do
    conn = simu_conn(:user, f.actor)
    scope = %{community: f.site.slug}

    request =
      Map.merge(scope, %{
        commandId: Ecto.UUID.generate(),
        action: "SELECT",
        subscriptionId: "0",
        conditionId: "0",
        revision: 0,
        field: "TITLE",
        keyword: " Docker "
      })

    assert %{"receipt" => receipt, "current" => [topic]} = gq_mutation(conn, @update, request)
    assert %{"field" => "TITLE", "keyword" => "Docker", "paused" => false} = topic
    assert [^topic] = gq_query(conn, @topics, scope)
    assert [] = gq_query(simu_conn(:user, f.owner), @topics, scope)

    assert topic["emailEnabled"] == false

    enable =
      Map.merge(scope, %{
        commandId: Ecto.UUID.generate(),
        action: "ENABLE_EMAIL",
        subscriptionId: topic["subscriptionId"],
        conditionId: topic["conditionId"],
        revision: topic["revision"]
      })

    assert %{"current" => [%{"emailEnabled" => true} = enabled]} =
             gq_mutation(conn, @update, enable)

    assert [^enabled] = gq_query(conn, @topics, scope)
    assert %{"current" => [^enabled]} = gq_mutation(conn, @update, enable)
    assert [] = gq_query(simu_conn(:user, f.owner), @topics, scope)

    disable = %{
      enable
      | action: "DISABLE_EMAIL",
        commandId: Ecto.UUID.generate(),
        revision: enabled["revision"]
    }

    assert %{"current" => [%{"emailEnabled" => false} = disabled]} =
             gq_mutation(conn, @update, disable)

    pause = %{
      disable
      | action: "PAUSE",
        commandId: Ecto.UUID.generate(),
        revision: disabled["revision"]
    }

    assert %{"current" => [%{"paused" => true} = paused]} = gq_mutation(conn, @update, pause)
    assert %{"receipt" => ^receipt, "current" => [^paused]} = gq_mutation(conn, @update, request)
    assert [^paused] = gq_query(conn, @topics, scope)
  end

  test "邮件独立授权只覆盖新发生，关闭重开不追认旧匹配", f do
    assert {:ok, %{current: [first]}} = change(f, title(f.site, "prefix", "Topic"))

    assert {:ok, %{current: [first, second]}} =
             change(f, title(f.site, "contains", "evidence", first))

    assert {:ok, %{current: [enabled, other]}} = change(f, action(:enable_email, first))
    assert enabled.email_enabled and not other.email_enabled
    assert enabled.channel_start == first.channel_start
    assert enabled.channel_generation == first.channel_generation
    assert {:error, :stale_subscription} = change(f, action(:enable_email, second))

    assert {:error, _} =
             Subs.update_topic(
               f.site,
               f.owner,
               Ecto.UUID.generate(),
               action(:enable_email, other)
             )

    attrs =
      mock_attrs(:post, %{
        community_id: f.site.id,
        author: %{user: f.owner},
        title: "Topic evidence"
      })

    assert {:ok, post} = create_published_article(f.site, :post, attrs, f.owner)
    source = Repo.get_by!(CMS.Model.PostPublication, target_ref: post.id)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: source.operation_ref
      )

    assert {:ok, %{claims: claims}} =
             EventHub.transact(fn ->
               Subs.claim_topic_page_in_transaction(Subs.TopicEvents.registry!(), root.id, 0)
             end)

    authorized = claims[first.condition_id]
    unauthorized = claims[second.condition_id]
    assert {:ok, %{generation: 1}} = email_authorization(authorized)
    assert {:error, :email_not_authorized} = email_authorization(unauthorized)
    assert {:ok, %{current: [disabled, _]}} = change(f, action(:disable_email, enabled))
    refute disabled.email_enabled
    assert {:error, :email_not_authorized} = email_authorization(authorized)
    assert {:ok, %{current: [reenabled, _]}} = change(f, action(:enable_email, disabled))
    assert reenabled.email_enabled
    assert {:error, :email_not_authorized} = email_authorization(authorized)

    assert {:ok, %{current: [_, paused]}} =
             change(f, action(:pause, %{other | revision: reenabled.revision}))

    assert {:error, :subscription_paused} = change(f, action(:enable_email, paused))
  end

  test "话题条件同容器独立修订，撤销末项结束关系，重放只返回当前选择", f do
    request = topic_request(f.site, "a")
    command = Ecto.UUID.generate()

    {{:ok, %{current: [first], receipt: receipt}}, capture} =
      SqlCapture.capture(f.site.ref, "S4 本人话题", fn ->
        Subs.update_topic(f.site, f.actor, command, request)
      end)

    counts = SqlCapture.counts(capture.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "S4 本人命令")
    assert first.revision == 1
    assert first.condition_id == receipt["condition_id"]

    assert {:ok, %{current: [^first], receipt: ^receipt}} =
             Subs.update_topic(f.site, f.actor, command, request)

    assert {:error, _} = Subs.update_topic(f.site, f.actor, command, topic_request(f.site, "b"))
    assert {:error, _} = change(f, topic_request(f.site, "b"))
    assert {:error, _} = change(f, topic_request(f.site, "a", first))
    assert {:ok, %{current: [a, b]}} = change(f, topic_request(f.site, "b", first))
    assert a.subscription_id == b.subscription_id
    assert a.condition_id != b.condition_id
    assert a.revision == 2 and b.revision == 2

    assert {:ok, %{current: [^a, ^b], receipt: ^receipt}} =
             Subs.update_topic(f.site, f.actor, command, request)

    assert {:ok, nil} = Subs.current_community(f.site, f.actor)
    assert {:ok, 0} = Subs.Query.count(f.site.ref)
    assert {:ok, subscribers} = Subs.community_subscribers(f.site.ref)
    assert Repo.all(subscribers) == []
    assert {:ok, refs} = Subs.community_memberships([f.site.ref], f.actor.id)
    assert refs == MapSet.new()
    assert {:ok, %{current: [paused, active]}} = change(f, action(:pause, a))
    assert paused.paused and not active.paused
    assert {:ok, %{current: [resumed, _]}} = change(f, action(:resume, paused))
    assert resumed.active_period == 2
    assert {:ok, %{current: [remaining]}} = change(f, action(:cancel, resumed))
    assert remaining.condition_id == b.condition_id
    assert {:ok, %{current: []}} = change(f, action(:cancel, remaining))
    assert Repo.get!(Subscription, first.subscription_id).cancelled_at_boundary
    assert {:ok, %{current: [latest]}} = change(f, request)
    assert latest.subscription_id != first.subscription_id
    assert latest.condition_id != first.condition_id
    assert {:error, _} = change(f, action(:resume, first))
    assert Repo.get!(RuleDomain, f.site.ref).boundary == 7
  end

  test "单社区 AND、本人身份、暂停名额和上限均在真实命令中生效", f do
    request = topic_request(f.site, "x")

    assert {:error, _} =
             change(f, %{request | query: %{request.query | "communities" => ["fake"]}})

    assert {:error, _} = change(f, Map.put(request, :recipient, f.actor.id))
    assert {:error, _} = change(f, %{request | query: %{"version" => 1, "sources" => []}})
    assert {:ok, %{current: [first]}} = change(f, request)
    assert {:ok, %{current: [paused]}} = change(f, action(:pause, first))

    last =
      Enum.reduce(2..20, paused, fn index, previous ->
        assert {:ok, %{current: rows}} =
                 change(f, topic_request(f.site, "tag-#{index}", previous))

        List.last(rows)
      end)

    assert {:error, _} = change(f, topic_request(f.site, "overflow", last))
    assert {:ok, rows} = Subs.current_topics(f.site, f.actor)
    assert length(rows) == 20 and hd(rows).paused
    assert {:ok, %{current: remaining}} = change(f, action(:cancel, hd(rows)))
    assert {:ok, %{current: rows}} = change(f, topic_request(f.site, "overflow", hd(remaining)))
    assert length(rows) == 20

    assert Repo.aggregate(
             from(c in Condition, where: c.subscription_id == ^last.subscription_id),
             :count
           ) == 21

    assert Repo.aggregate(
             from(r in CommandReceipt,
               where:
                 r.command == "subs.topic_update" and
                   r.resource_id == ^to_string(f.site.id)
             ),
             :count
           ) == 23
  end

  test "隔离开关关闭时拒绝命令和读取", f do
    Application.put_env(:groupher_server, :isolated_topic_commands, false)
    assert {:error, :subs_disabled} = change(f, topic_request(f.site, "tag"))
    assert {:error, :subs_disabled} = Subs.current_topics(f.site, f.actor)
  end

  test "同一真实首发两个条件各认领一次，目标不同独立，撤销后旧任务不重放", f do
    Application.put_env(:groupher_server, :post_publication_joint, true)
    assert {:ok, %{current: [one]}} = change(f, title(f.site, "prefix", "Topic"))
    assert {:ok, %{current: [one, two]}} = change(f, title(f.site, "contains", "evidence", one))

    for suffix <- ["one", "two"] do
      command = Ecto.UUID.generate()
      attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}})
      attrs = Map.put(attrs, :title, "Topic evidence #{suffix}")

      assert {:ok, post} =
               create_published_article(f.site, :post, attrs, f.owner, command_id: command)

      receipt = Repo.get_by!(CommandReceipt, command_id: command)

      root =
        Repo.get_by!(EventHub.Model.Event,
          type: "post_first_visible",
          operation_ref: receipt.operation_ref
        )

      registry = Subs.TopicEvents.registry!()

      claim = fn ->
        EventHub.transact(fn -> Subs.claim_topic_page_in_transaction(registry, root.id, 0) end)
      end

      {{:ok, %{claims: claims, next: nil} = page}, capture} =
        SqlCapture.capture(post.id, "S4 首发话题", claim)

      counts = SqlCapture.counts(capture.queries)
      IO.inspect({counts["sql-count"], counts["query-us"]}, label: "S4 首发")
      assert {:ok, ^page} = claim.()
      assert map_size(claims) == 2
      assert %Match{} = a = claims[one.condition_id]
      assert %Match{} = b = claims[two.condition_id]
      assert a.match_ref != b.match_ref
      assert a.target_ref == post.id and b.target_ref == post.id
      assert a.occurrence_ref == b.occurrence_ref and a.scope_ref == b.scope_ref
      assert a.topic_snapshot_id == a.selection_ref
      assert a.topic_revision == 1
      assert a.condition_option_type == :post_topic
      refute Map.has_key?(a.topic_evidence, "title")

      assert Repo.aggregate(
               from(e in EventHub.Model.Event,
                 where: e.type == "subs_post_topic_matched" and e.causation_id == ^root.id
               ),
               :count
             ) == 2

      duplicate = %{a | match_ref: Ecto.UUID.generate(), occurrence_ref: Ecto.UUID.generate()}
      attrs = Map.drop(Map.from_struct(duplicate), [:__meta__])
      assert {0, _} = Repo.insert_all(Match, [attrs], on_conflict: :nothing)
    end

    assert Repo.aggregate(
             from(m in Match, where: m.subscription_id == ^one.subscription_id),
             :count
           ) == 4

    first_match =
      Repo.one!(
        from(m in Match,
          where: m.condition_id == ^one.condition_id,
          order_by: m.match_ref,
          limit: 1
        )
      )

    delivery =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: first_match.match_ref
      )

    verify = fn ->
      EventHub.transact(fn ->
        Subs.verify_topic_in_transaction(Subs.TopicEvents.registry!(), delivery.id)
      end)
    end

    assert {:ok, :eligible} = verify.()
    assert {:ok, %{current: [paused, _]}} = change(f, action(:pause, one))
    assert {:ok, :suspended} = verify.()
    assert {:ok, %{current: [resumed, _]}} = change(f, action(:resume, paused))
    assert {:ok, :terminated} = verify.()
    assert {:ok, %{current: [remaining]}} = change(f, action(:cancel, resumed))
    assert remaining.condition_id == two.condition_id
    assert {:ok, %{current: []}} = change(f, action(:cancel, remaining))
    assert {:ok, %{current: [_]}} = change(f, title(f.site, "prefix", "Topic"))

    for match <- Repo.all(from(m in Match, where: m.subscription_id == ^one.subscription_id)) do
      assert {:ok, %{claims: %{}, next: nil}} =
               EventHub.transact(fn ->
                 Subs.claim_topic_page_in_transaction(
                   Subs.TopicEvents.registry!(),
                   match.source_event_id,
                   0
                 )
               end)
    end
  end

  test "可变标签缺完整覆盖时保持待查，作者本人不产生首次命中", f do
    key = :isolated_tag_match_facts
    Application.put_env(:groupher_server, key, true)
    on_exit(fn -> Application.delete_env(:groupher_server, key) end)

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               f.site,
               :post,
               mock_attrs(:community_tag),
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, %{current: [topic]}} = change(f, topic_request(f.site, tag.slug))

    assert {:ok, %{current: [self]}} =
             change(%{f | actor: f.owner}, title(f.site, "prefix", "Topic"))

    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}})
    attrs = Map.merge(attrs, %{title: "Topic with tag", community_tags: [tag.id]})

    assert {:ok, article} =
             create_published_article(f.site, :post, attrs, f.owner, command_id: command)

    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    assert {:ok, %{claims: claims, next: nil}} =
             EventHub.transact(fn ->
               Subs.claim_topic_page_in_transaction(Subs.TopicEvents.registry!(), root.id, 0)
             end)

    assert claims == %{topic.condition_id => :pending, self.condition_id => :skip}

    scope = root.payload["scope_ref"]

    history = fn ->
      Repo.all(
        from(f in CMS.Model.BindingMatchFact,
          where: f.instance_id == ^scope,
          order_by: f.revision
        )
      )
    end

    current = fn ->
      resource = %{
        type: :article,
        thread: :post,
        article_id: article.id,
        scope_ref: scope,
        community_ref: f.site.ref,
        snapshot_id: root.payload["selection_ref"]
      }

      ctx = %GroupherServer.Search.Ctx{
        registry: %{},
        entry: :match,
        purpose: :subscription_match,
        actor: nil,
        communities: [f.site.ref],
        anchor: root.occurred_at
      }

      candidate = %{key: "tag", actor: f.actor.id, query: topic.topic_query}

      assert {:ok, %{"tag" => {:ok, {status, proof}}}} =
               GroupherServer.Search.batch_match(resource, [candidate], ctx)

      {status, proof.tag_digest}
    end

    assert {:matched, digest} = current.()

    for {command, expected} <- [
          {&CMS.Communities.unset_tag/4, :not_matched},
          {&CMS.Communities.set_tag/4, :matched}
        ] do
      identity = Ecto.UUID.generate()
      assert {:ok, _} = command.(article, tag.id, f.owner, identity)
      observed = history.()
      assert {:ok, _} = command.(article, tag.id, f.owner, identity)
      assert history.() == observed
      assert {^expected, _} = current.()

      assert {:ok, %{claims: ^claims, next: nil}} =
               EventHub.transact(fn ->
                 Subs.claim_topic_page_in_transaction(Subs.TopicEvents.registry!(), root.id, 0)
               end)
    end

    rows = history.()
    assert {:matched, ^digest} = current.()
    assert [baseline, assigned, removed, restored] = rows
    assert baseline.tags == []
    assert assigned.tags == restored.tags and assigned.tags != []
    assert removed.tags == []
    assert Enum.map(rows, & &1.revision) == [1, 2, 3, 4]
    assert Enum.uniq(Enum.map(rows, & &1.snapshot_id)) == [root.payload["selection_ref"]]

    assert {:pending, :coverage_unverified} =
             GroupherServer.Test.BindingMatchFacts.interval(rows, 1, 4, :unverified)

    refute Repo.exists?(from(m in Match, where: m.source_event_id == ^root.id))

    refute Repo.exists?(
             from(e in EventHub.Model.Event,
               where:
                 e.causation_id == ^root.id and
                   e.type == "subs_post_topic_matched"
             )
           )
  end

  test "同一首发按本人授权分组，作者和另一收件人不借用首项身份", f do
    Application.put_env(:groupher_server, :post_publication_joint, true)
    {:ok, other} = db_insert(:user)

    [mine, first, second] =
      for actor <- [f.owner, f.actor, other] do
        assert {:ok, %{current: [condition]}} =
                 change(%{f | actor: actor}, title(f.site, "prefix", "Topic"))

        condition
      end

    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}})
    attrs = Map.put(attrs, :title, "Topic with separate recipients")

    assert {:ok, post} =
             create_published_article(f.site, :post, attrs, f.owner, command_id: command)

    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    {{:ok, %{claims: claims}}, capture} =
      SqlCapture.capture(post.id, "S4 多收件人", fn ->
        EventHub.transact(fn ->
          Subs.claim_topic_page_in_transaction(Subs.TopicEvents.registry!(), root.id, 0)
        end)
      end)

    assert claims[mine.condition_id] == :skip
    assert claims[first.condition_id].recipient_id == f.actor.id
    assert claims[second.condition_id].recipient_id == other.id
    assert claims[first.condition_id].match_ref != claims[second.condition_id].match_ref
    assert Enum.count(capture.queries, &(&1.verb == "SELECT" and &1.source == "articles")) >= 3

    assert Repo.all(
             from(m in Match,
               where: m.source_event_id == ^root.id,
               order_by: m.recipient_id,
               select: m.recipient_id
             )
           ) == Enum.sort([f.actor.id, other.id])
  end

  test "规范 JSON 恰好 32 KiB 可保存，超出一个字节返回预算错误", f do
    request = fn extra ->
      predicates =
        0..127
        |> Enum.map(fn index ->
          suffix = if index < rem(extra, 128), do: 1, else: 0
          padding = String.duplicate("x", 230 + div(extra, 128) + suffix)
          "tag #{String.pad_leading(Integer.to_string(index), 3, "0")} \"\\#{padding}"
        end)
        |> Enum.chunk_every(32)
        |> Enum.map(&%{"field" => "tag", "op" => "in", "value" => &1})

      base = topic_request(f.site, "a")
      sources = [%{"resource" => "artiment", "filter" => %{"and" => predicates}}]
      query = Map.merge(base.query, %{"sources" => sources, "text" => "", "sort" => []})
      %{base | query: query}
    end

    assert {:ok, baseline} = Subs.TopicRules.validate(request.(0).query, f.site.ref, f.actor.id)
    extra = 32_768 - byte_size(baseline)
    at_limit = request.(extra)

    assert {:ok, canonical} = Subs.TopicRules.validate(at_limit.query, f.site.ref, f.actor.id)
    assert byte_size(canonical) == 32_768
    assert {:ok, %{current: [condition]}} = change(f, at_limit)
    assert Repo.get!(Condition, condition.condition_id).topic_query == Jason.decode!(canonical)

    beyond = request.(extra + 1)
    assert byte_size(Jason.encode!(beyond.query)) == 32_769

    assert {:error, :budget_exceeded} =
             change(f, %{
               beyond
               | subscription_id: condition.subscription_id,
                 revision: condition.revision
             })
  end

  test "直提及核验只合并同一收件人的社区发布匹配", f do
    key = :direct_preferences
    old = Application.fetch_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      case old do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    assert {:ok, _} =
             GroupherServer.Messaging.update_direct_preferences(f.actor, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    assert {:ok, %{current: [_]}} = change(f, title(f.site, "prefix", "Topic"))

    assert {:ok, _} =
             Subs.update_community(f.site, f.actor, Ecto.UUID.generate(), %{
               action: :select,
               subscription_id: 0,
               revision: 0
             })

    mention = %{
      "type" => "mention",
      "key" => "user:#{f.actor.login}",
      "children" => [%{"text" => f.actor.login}]
    }

    body = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [mention]}]))
    command = Ecto.UUID.generate()

    attrs =
      mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}})
      |> Map.delete(:body)
      |> Map.put(:body_bag, body)
      |> Map.put(:title, "Topic with direct mention")

    assert {:ok, _} = create_published_article(f.site, :post, attrs, f.owner, command_id: command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    assert {:ok, %{claims: claims}} =
             EventHub.transact(fn ->
               Subs.claim_topic_page_in_transaction(Subs.TopicEvents.registry!(), root.id, 0)
             end)

    [%Match{authorization_type: :public_post_topic} = topic] = Map.values(claims)

    refute Map.has_key?(root.expected_routes["listeners"], "controlled_topic_scan")

    assert %EventHub.Model.Event{expected_routes: %{"unused_reason" => _}} =
             Repo.get_by!(EventHub.Model.Event,
               type: "subs_post_topic_matched",
               suboperation_ref: topic.match_ref
             )

    registry = CMS.Articles.PostPublicationJoint.registry!()
    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, [_]} = EventHub.consume(registry, :subs_post_publication, 0, 1)
    community = Repo.get_by!(Match, source_event_id: root.id, authorization_type: :public_post)

    direct =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_direct_requested",
        causation_id: root.id
      )

    assert {:ok, _} = EventHub.handoff(registry, direct.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :isolated_post_direct, 0, 1)

    refs = [topic.match_ref, community.match_ref]

    assert Repo.all(
             from(r in "notice_reasons",
               prefix: "messaging",
               where: r.type == "subscription" and r.instance_ref in ^refs,
               select: {r.instance_ref, r.revoked_at}
             )
           ) == [{community.match_ref, nil}]
  end

  test "话题与资源选项同时启用时，关闭 Post 的旧重查只登记支持的 Match", f do
    assert Subs.Config.topics_enabled?()
    assert Subs.Config.resource_enabled?()
    assert {:ok, %{current: [_]}} = change(f, title(f.site, "prefix", "Topic"))

    assert {:ok, _} =
             Subs.update_community(f.site, f.actor, Ecto.UUID.generate(), %{
               action: :select,
               subscription_id: 0,
               revision: 0
             })

    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}})
    attrs = Map.put(attrs, :title, "Topic before module disable")
    assert {:ok, _} = create_published_article(f.site, :post, attrs, f.owner, command_id: command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    assert {:ok, %{claims: claims}} =
             EventHub.transact(fn ->
               Subs.claim_topic_page_in_transaction(Subs.TopicEvents.registry!(), root.id, 0)
             end)

    [%Match{authorization_type: :public_post_topic} = topic] = Map.values(claims)
    registry = CMS.Articles.PostPublicationJoint.registry!()
    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, [_]} = EventHub.consume(registry, :subs_post_publication, 0, 1)
    community = Repo.get_by!(Match, source_event_id: root.id, authorization_type: :public_post)

    operation = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Dashboard.update_for_operations(f.site, :enable, %{post: false}, operation)

    scope =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_match_recheck_scope",
        operation_ref: operation
      )

    assert {:ok, _} = EventHub.handoff(registry, scope.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :isolated_subs_recheck, 0, 1)

    assert [ref] =
             Repo.all(
               from(e in EventHub.Model.Event,
                 where: e.causation_id == ^scope.id and e.type == "subs_match_recheck",
                 select: e.suboperation_ref
               )
             )

    assert ref == community.match_ref
    refute ref == topic.match_ref

    topic_event =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: topic.match_ref
      )

    topic_registry = Subs.TopicEvents.registry!()

    assert {:ok, :terminated} =
             EventHub.transact(fn ->
               Subs.verify_topic_in_transaction(topic_registry, topic_event.id)
             end)

    assert {:ok, :pending} =
             EventHub.transact(fn ->
               Subs.verify_topic_in_transaction(topic_registry, scope.id)
             end)
  end

  test "退订重查只登记旧条件，租约重领后拒绝旧领取写回", f do
    assert {:ok, %{current: [one]}} = change(f, title(f.site, "prefix", "Topic"))
    assert {:ok, %{current: [one, two]}} = change(f, title(f.site, "contains", "evidence", one))

    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}})
    attrs = Map.put(attrs, :title, "Topic recheck evidence")
    assert {:ok, _} = create_published_article(f.site, :post, attrs, f.owner, command_id: command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    registry = GroupherServer.Test.Subs.TopicRecheckProbe.registry!()
    registry_key = :isolated_topic_recheck_registry
    Application.put_env(:groupher_server, registry_key, registry)
    on_exit(fn -> Application.delete_env(:groupher_server, registry_key) end)

    assert {:ok, %{claims: claims}} =
             EventHub.transact(fn ->
               Subs.claim_topic_page_in_transaction(registry, root.id, 0)
             end)

    cancel_id = Ecto.UUID.generate()

    assert {:ok, %{current: [kept]}} =
             Subs.update_topic(
               f.site,
               f.actor,
               cancel_id,
               action(:cancel, %{two | condition_id: one.condition_id})
             )

    assert kept.condition_id == two.condition_id
    cancel_receipt = Repo.get_by!(CommandReceipt, command_id: cancel_id)

    request =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_choice_changed",
        operation_ref: cancel_receipt.operation_ref
      )

    original_match = claims[one.condition_id]

    original =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: original_match.match_ref
      )

    expected = %{match_ref: original_match.match_ref, event_id: original.id}

    assert {:ok, %{items: [^expected], next: nil}} =
             EventHub.transact(fn ->
               Subs.topic_recheck_page_in_transaction(registry, request.id, nil)
             end)

    kept_event =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: claims[two.condition_id].match_ref
      )

    assert {:ok, :eligible} =
             EventHub.transact(fn ->
               Subs.verify_topic_in_transaction(registry, kept_event.id)
             end)

    assert {:ok, _} = EventHub.handoff(registry, request.id, %{})
    key = :isolated_topic_recheck_probe

    item =
      Repo.get_by!(EventHub.Model.WorkItem, event_id: request.id, listener_key: to_string(key))

    assert {:ok, old} = EventHub.WorkItems.claim(item.id)

    Repo.update!(
      Ecto.Changeset.change(old, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:error, :stale_claim} = EventHub.Runner.run(registry, key, [old])
    assert {:ok, roles} = EventHub.sweep(registry)
    assert %{listener: to_string(key), partition: 0, isolated: true} in roles

    assert {:ok, [%{status: :completed, claim_generation: generation}]} =
             EventHub.consume(registry, key, 0, 1)

    assert generation == old.claim_generation + 1
    assert {:error, :stale_claim} = EventHub.Runner.run(registry, key, [old])
  end

  test "批量只读核验原话题锚点，区分公开历史与旧资格", f do
    assert {:ok, %{current: [one]}} = change(f, title(f.site, "prefix", "Topic"))
    assert {:ok, %{current: [one, two]}} = change(f, title(f.site, "contains", "evidence", one))

    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}})
    attrs = Map.put(attrs, :title, "Topic read evidence")
    assert {:ok, _} = create_published_article(f.site, :post, attrs, f.owner, command_id: command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    assert {:ok, %{claims: claims}} =
             EventHub.transact(fn ->
               Subs.claim_topic_page_in_transaction(Subs.TopicEvents.registry!(), root.id, 0)
             end)

    first = read_anchor(claims[one.condition_id], f.owner.id)
    second = read_anchor(claims[two.condition_id], f.owner.id)
    first_ref = first.match_ref
    second_ref = second.match_ref

    read = fn recipient, anchors ->
      EventHub.transact(fn -> Subs.verify_post_topic_reads_in_transaction(recipient, anchors) end)
    end

    assert {{:ok, %{^first_ref => %{access: :public, eligibility: :eligible}}}, single} =
             SqlCapture.capture(f.site.ref, "S4 话题单依据读证", fn -> read.(f.actor.id, [first]) end)

    assert {{:ok, proofs}, batch} =
             SqlCapture.capture(f.site.ref, "S4 话题批量读证", fn ->
               read.(f.actor.id, [first, second])
             end)

    assert %{^first_ref => %{access: :public, eligibility: :eligible}} = proofs
    assert %{^second_ref => %{access: :public, eligibility: :eligible}} = proofs

    for capture <- [single, batch] do
      assert Enum.count(capture.queries, &(&1.verb == "SELECT")) == 2
      refute Enum.any?(capture.queries, &(&1.verb in ["INSERT", "UPDATE", "DELETE"]))
    end

    same_instant = %{first.occurred_at | microsecond: {0, 6}}
    refute first.occurred_at == same_instant

    assert {:ok, %{^first_ref => %{access: :public, eligibility: :eligible}}} =
             read.(f.actor.id, [%{first | occurred_at: same_instant}])

    for forged <- [
          %{first | occurred_at: DateTime.add(same_instant, 1, :microsecond)},
          %{first | scope_ref: first.scope_ref + 1},
          %{first | occurrence_ref: Ecto.UUID.generate()},
          %{first | actor_id: f.actor.id},
          %{first | generation: first.generation + 1}
        ] do
      assert {:error, :topic_unverified} = read.(f.actor.id, [second, forged])
    end

    assert {:error, :topic_unverified} = read.(f.owner.id, [first])
    assert {:error, :topic_unverified} = read.(f.actor.id, [first, first])

    assert {:ok, %{current: [paused, _]}} = change(f, action(:pause, one))

    assert {:ok, %{^first_ref => %{access: :public, eligibility: :suspended}}} =
             read.(f.actor.id, [first])

    assert {:ok, %{current: [resumed, _]}} = change(f, action(:resume, paused))

    assert {:ok, %{^first_ref => %{access: :public, eligibility: :terminated}}} =
             read.(f.actor.id, [first])

    assert {:ok, %{current: [_]}} = change(f, action(:cancel, resumed))

    assert {:ok, %{^first_ref => %{access: :public, eligibility: :terminated}}} =
             read.(f.actor.id, [first])

    # 原话题交接的真实 Match 进入隔离消息事务，正式 Runner 另行装配。
    fact = Repo.get_by!(CMS.Model.PostPublication, occurrence_ref: second.occurrence_ref)

    assert {:ok, _} =
             EventHub.transact(fn ->
               match = claims[two.condition_id]
               evidence = Subs.ResourceEvents.proof(match, :eligible)

               Messaging.reconcile_isolated_post_subscription_in_transaction(%{
                 recipient_id: f.actor.id,
                 actor_id: f.owner.id,
                 target_ref: fact.target_ref,
                 scope: {:binding, fact.scope_ref},
                 occurred_at: fact.occurred_at,
                 source: {:publication, fact.occurrence_ref, evidence},
                 proof: :confirmed
               })
             end)

    assert {:ok, %{entries: [%{id: display, read_ref: ref}]}} =
             Messaging.inbox_page(f.actor.id, :notification, 10, nil)

    assert {:ok, %{title: "Topic read evidence", url: url}} =
             Messaging.inbox_detail(f.actor.id, Integer.to_string(display))

    assert is_binary(url)

    assert {:error, _} =
             Messaging.inbox_detail(f.owner.id, Integer.to_string(display))

    assert {:ok, %{affected_count: 1}} =
             Messaging.confirm_inbox(f.actor.id, ref)

    initial = claims[two.condition_id].topic_snapshot_id
    article = Repo.get!(CMS.Model.Article, claims[two.condition_id].target_ref)

    work =
      Repo.get_by!(CMS.Model.ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               f.site,
               work.id,
               %{title: "Topic replacement evidence"},
               work.revision,
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, %{public: replacement}} =
             CMS.Articles.publish_article(
               article,
               f.site,
               %{working_copy_id: saved.id, revision: saved.revision},
               initial,
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, %{^second_ref => %{access: :public, eligibility: :pending}}} =
             read.(f.actor.id, [second])

    assert {:ok, %{public: %{snapshot_id: ^initial}}} =
             CMS.Articles.publish_article(
               article,
               f.site,
               %{snapshot_id: initial},
               replacement.snapshot_id,
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, %{^second_ref => %{access: :public, eligibility: :pending}}} =
             read.(f.actor.id, [second])

    second_event =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: second_ref
      )

    assert {:ok, :pending} =
             EventHub.transact(fn ->
               Subs.verify_topic_in_transaction(Subs.TopicEvents.registry!(), second_event.id)
             end)

    stored =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: first_ref
      )

    forged =
      stored
      |> Ecto.Changeset.change(payload: Map.put(stored.payload, "recipient_id", f.owner.id))
      |> Repo.update!()

    assert {:error, :topic_unverified} = read.(f.actor.id, [first, second])
    Repo.delete!(forged)
    assert {:error, :topic_unverified} = read.(f.actor.id, [first, second])
  end

  defp read_anchor(match, actor_id) do
    %{
      match_ref: match.match_ref,
      scope_ref: match.scope_ref,
      occurrence_ref: match.occurrence_ref,
      actor_id: actor_id,
      occurred_at: match.occurred_at,
      generation: match.channel_generation
    }
  end

  defp title(site, op, value, previous \\ %{subscription_id: 0, revision: 0}) do
    request = topic_request(site, value, previous)
    filter = %{"field" => "title", "op" => op, "value" => value}

    %{
      request
      | query: %{request.query | "sources" => [%{"resource" => "artiment", "filter" => filter}]}
    }
  end

  defp change(f, request), do: Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

  defp topic_request(site, slug, previous \\ %{subscription_id: 0, revision: 0}) do
    filter = %{"field" => "tag", "op" => "eq", "value" => slug}

    query = %{
      "version" => 1,
      "communities" => [site.ref],
      "sources" => [%{"resource" => "artiment", "filter" => filter}]
    }

    %{
      action: :select,
      subscription_id: previous.subscription_id,
      revision: previous.revision,
      condition_id: 0,
      query: query
    }
  end

  defp email_authorization(match) do
    EventHub.transact(fn ->
      Subs.email_authorization_in_transaction(match.match_ref, match.recipient_id)
    end)
  end

  defp action(action, current) do
    %{
      action: action,
      subscription_id: current.subscription_id,
      revision: current.revision,
      condition_id: current.condition_id,
      query: nil
    }
  end
end
