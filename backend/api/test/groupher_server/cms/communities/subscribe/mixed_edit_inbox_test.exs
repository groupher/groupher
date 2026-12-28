defmodule GroupherServer.Test.Subs.MixedEditInboxTest do
  @moduledoc "正式选版与原版本索引的联合功能回归。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Repo, Search, Subs}
  alias CMS.Model.{ArticleWorkingCopy, BindingInstance}
  alias GroupherServer.Performance.SqlCapture
  alias EventHub.Model.Event
  alias Subs.Model.Match

  setup do
    keys = [:event_hub_live_scopes, :event_hub_live_topics, :search_writer_target]
    original = Map.new(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      for {key, value} <- original do
        case value do
          :error -> Application.delete_env(:groupher_server, key)
          {:ok, setting} -> Application.put_env(:groupher_server, key, setting)
        end
      end

      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [
      :direct_mentions,
      :post_subscriptions,
      :search
    ])

    Application.put_env(:groupher_server, :event_hub_live_topics, true)
    EventHub.install_registry!()
    target = %{provider: "isolated", account: "topic", environment: "test", index: "artiments"}
    assert {:ok, state} = Search.IndexOwnership.bind(target, Ecto.UUID.generate())
    Application.put_env(:groupher_server, :search_writer_target, Map.put(target, :generation, 1))
    # 单项沙箱仅验证已接管查询，独立写权切换由 Search 验收。
    Repo.update!(Ecto.Changeset.change(state, mode: :owned))

    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    {:ok, registry} = EventHub.live_registry(:post_subscriptions)
    %{owner: owner, actor: actor, site: site, registry: registry}
  end

  test "私有首发提及冻结原成员，后加入不能取得旧发生", f do
    initial = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    assert {:ok, _} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), initial)

    grant = %{initial | action: :grant, user_id: f.actor.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => member}}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), grant)

    {:ok, late} = db_insert(:user)

    body =
      mock_body_bag(
        Jason.encode!([
          %{
            type: "p",
            id: "m1",
            children:
              Enum.map([f.actor, late], fn user ->
                %{type: "mention", key: "user:#{user.login}", children: [%{text: user.login}]}
              end)
          }
        ])
      )

    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}})
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, body)

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(f.site, :post, attrs, f.owner,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(CMS.Model.PostPublication, target_ref: post.id)
    assert fact.private_boundary == 2

    assert {:ok, _} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), %{
               grant
               | user_id: late.id,
                 boundary: 2
             })

    deliver = fn user ->
      request =
        Repo.get_by!(Event,
          type: "post_direct_requested",
          suboperation_ref:
            Repo.get_by!(CMS.Model.Mentions.Receipt,
              recipient_id: user.id,
              occurrence_ref: fact.occurrence_ref
            ).instance_id
        )

      {:ok, event} = EventHub.source_event(f.registry, request.id, :post_direct_requested, 1)

      {:ok, root} =
        EventHub.source_event(f.registry, request.causation_id, :post_first_visible, 1)

      Repo.transact_result(fn ->
        Subs.project_isolated_post_direct_in_transaction(root, event.payload, event.type)
      end)
    end

    assert {:ok, :mention} = deliver.(f.actor)
    assert {:ok, :withdrawn} = deliver.(late)
    assert {:ok, %{entries: []}} = GroupherServer.Messaging.inbox_page(late.id, :mention, 10, nil)

    assert {:ok, %{entries: [%{id: id}]}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)

    revoke = %{grant | action: :revoke, member_id: member, boundary: 3}
    assert {:ok, _} = CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), revoke)

    assert {:ok, _} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 4
             })

    assert {:error, _} = GroupherServer.Messaging.inbox_detail(f.actor.id, to_string(id))

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)
  end

  test "真实编辑提及与话题双理由只显示一次，撤销订阅保留原提及", f do
    rule = %{
      "version" => 1,
      "communities" => [f.site.ref],
      "text" => "Docker",
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "thread", "op" => "eq", "value" => "post"}
        }
      ]
    }

    request = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: rule}

    assert {:ok, %{current: [topic]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

    attrs =
      mock_attrs(:post, %{
        title: "initial version",
        community_id: f.site.id,
        author: %{user: f.owner}
      })

    assert {:ok, article} = create_published_article(f.site, :post, attrs, f.owner)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: f.site.id)
    initial = index(binding)

    first =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id)
      )

    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    body =
      mock_body_bag(
        Jason.encode!([
          %{
            type: "p",
            id: "m1",
            children: [
              %{type: "mention", key: "user:#{f.actor.login}", children: [%{text: f.actor.login}]}
            ]
          }
        ])
      )

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               f.site,
               copy.id,
               %{title: "Docker release", body_bag: body},
               copy.revision,
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(:last_publish_time, f.owner,
               minutes: -60
             )

    assert {:ok, %{public: public}} =
             CMS.Articles.publish_article(
               article,
               f.site,
               %{working_copy_id: copy.id, revision: saved.revision},
               initial.snapshot_id,
               f.owner,
               Ecto.UUID.generate()
             )

    edit =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id, public.snapshot_id)
      )

    assert {:ok, %{claims: claims}} = claim(f.registry, edit.id)
    assert claims[topic.condition_id] == :pending
    refute Repo.get_by(Match, condition_id: topic.condition_id)
    index(binding)
    assert {:ok, %{claims: claims}} = claim(f.registry, edit.id)
    assert %Match{topic_revision: 2, occurrence_ref: origin} = match = claims[topic.condition_id]
    assert origin == edit.id
    assert match.selection_ref == public.snapshot_id
    assert {:ok, %{claims: replay}} = claim(f.registry, first.id)
    assert replay[topic.condition_id].match_ref == match.match_ref

    assert {:ok, :eligible} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    mention =
      Repo.get_by!(Event,
        type: "article_edit_mention_recorded",
        operation_ref: match.operation_ref
      )

    topic_event =
      Repo.get_by!(Event, type: "subs_post_topic_matched", suboperation_ref: match.match_ref)

    {:ok, direct_registry} = EventHub.live_registry(:direct_mentions)

    {:ok, original} =
      EventHub.source_event(direct_registry, mention.id, :article_edit_mention_recorded, 1)

    assert {:ok, :completed} =
             Repo.transact_result(fn ->
               CMS.Articles.EditMention.handle(original, %{item_key: "main"})
             end)

    assert {:ok, :mention} =
             Repo.transact_result(fn ->
               Subs.TopicInbox.reconcile_in_transaction(f.registry, topic_event.id)
             end)

    {page, sample} =
      SqlCapture.capture("mixed-edit", "inbox-read", fn ->
        GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)
      end)

    IO.inspect({SqlCapture.counts(sample.queries), sample.elapsedUs}, label: "Mixed edit SQL")
    assert {:ok, %{entries: [%{id: id, read_ref: ref}]}} = page

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :notification, 10, nil)

    assert {:error, _} = GroupherServer.Messaging.inbox_detail(f.owner.id, to_string(id))
    assert {:ok, _} = GroupherServer.Messaging.inbox_detail(f.actor.id, to_string(id))
    assert {:ok, %{affected_count: 1}} = GroupherServer.Messaging.confirm_inbox(f.actor.id, ref)

    anchor = %{
      match_ref: match.match_ref,
      scope_ref: match.scope_ref,
      occurrence_type: :edit,
      occurrence_ref: match.operation_ref,
      actor_id: f.owner.id,
      occurred_at: match.occurred_at,
      generation: match.channel_generation
    }

    ref = match.match_ref

    assert {:ok, %{^ref => %{access: :public, eligibility: :eligible}}} =
             Repo.transact_result(fn ->
               Subs.verify_post_topic_reads_in_transaction(f.actor.id, [anchor])
             end)

    assert {:error, :topic_unverified} =
             Repo.transact_result(fn ->
               Subs.verify_post_topic_reads_in_transaction(f.actor.id, [
                 %{anchor | occurrence_ref: edit.id}
               ])
             end)

    request = %{
      action: :cancel,
      subscription_id: topic.subscription_id,
      condition_id: topic.condition_id,
      revision: topic.revision,
      query: nil
    }

    assert {:ok, _} = Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               Subs.TopicInbox.recheck_in_transaction(f.registry, topic_event.id)
             end)

    assert {:ok, %{entries: [%{id: ^id, read: true}]}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)

    assert {:ok, _} = GroupherServer.Messaging.inbox_detail(f.actor.id, to_string(id))
  end

  defp claim(registry, id) do
    Repo.transact_result(fn -> Subs.claim_topic_page_in_transaction(registry, id, 0) end)
  end

  defp index(binding) do
    assert {:ok, {_, [resource]}} =
             Repo.transact_result(fn -> CMS.search_rebuild_batch({binding, :post}, nil, 10) end)

    assert {:ok, _} = Search.persist_documents([resource])
    resource
  end

  defp key(scope, target, snapshot \\ nil) do
    fact = Repo.get_by!(CMS.Model.PostPublication, scope_ref: scope, target_ref: target)

    selection =
      Repo.get_by!(CMS.Model.ArticleEvent,
        article_id: target,
        type: :publish,
        after_snapshot_id: snapshot || fact.selection_ref
      )

    Jason.encode!([fact.occurrence_ref, selection.sequence])
  end
end
