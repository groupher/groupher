defmodule GroupherServer.Test.CMS.Articles.PostSelectionSourceTest do
  @moduledoc "真实首发与编辑在同一来源事务冻结选版和权限边界。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, ReviewBot}
  alias ReviewBot.Model.ReviewBotConfig
  alias CMS.Model.{Article, ArticleEvent, ArticleWorkingCopy, PostPublication}
  alias EventHub.Model.Event

  setup do
    keys = [:event_hub_live_scopes, :event_hub_live_topics]
    previous = Enum.map(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:groupher_server, key, value)
        {key, :error} -> Application.delete_env(:groupher_server, key)
      end)

      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [
      :direct_mentions,
      :post_subscriptions,
      :search
    ])

    Application.put_env(:groupher_server, :event_hub_live_topics, true)
    %{registry: EventHub.install_registry!()}
  end

  test "正式订阅范围为 Doc、Ticket 和引用各提供一个独立工作去向", %{registry: registry} do
    for type <- [:subs_doc_release_scan, :subs_ticket_scan, :subs_reference_scan] do
      assert {:ok, contract} = EventHub.Registry.event(registry, type, 1)
      assert contract.module == GroupherServer.Subs.ResourceEvents
      assert contract.listeners == [:isolated_subs_resource]
      assert {:ok, %{"listeners" => listeners}} = EventHub.Registry.routes(registry, contract)
      assert Map.keys(listeners) == ["isolated_subs_resource"]

      assert %{"execution" => "runner", "isolated" => true, "work" => "work_item"} =
               listeners["isolated_subs_resource"]
    end
  end

  test "引用来源绑定原选版类型，缺失或未知类型拒绝交接", %{registry: registry} do
    assert {:ok, contract} = EventHub.Registry.event(registry, :subs_reference_scan, 1)
    assert :occurrence_type in contract.required
    assert :occurrence_type in contract.persistence.compare

    payload = %{
      "origin_ref" => Ecto.UUID.generate(),
      "community_ref" => "community",
      "target_ref" => Ecto.UUID.generate(),
      "scope_ref" => 1,
      "boundary" => 2,
      "generation" => 1,
      "enabled_from" => 0,
      "cursor" => "first",
      "source_ref" => Ecto.UUID.generate(),
      "source_scope" => 2,
      "snapshot_ref" => Ecto.UUID.generate(),
      "actor_id" => 1
    }

    decode = fn data ->
      EventHub.Payload.decode_fields(contract, data, &EventHub.Registry.validate(contract, &1))
    end

    for type <- ["publication", "edit"] do
      assert {:ok, %{occurrence_type: ^type}} = decode.(Map.put(payload, "occurrence_type", type))
    end

    assert {:error, :invalid_payload} = decode.(payload)
    assert {:error, :invalid_payload} = decode.(Map.put(payload, "occurrence_type", "unknown"))
  end

  test "停流期间撤下再加回同一标签也不能恢复旧覆盖" do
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

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})

    attrs =
      attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(mock_rich_text("initial")))

    attrs = Map.put(attrs, :community_tags, [tag.id])

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(PostPublication, target_ref: post.id)

    history = fn ->
      Repo.transact_result(fn -> CMS.Articles.Tags.MatchFacts.history(fact.occurrence_ref) end)
    end

    assert {:ok, %{head: 1, rows: [%{tags: [%{"id" => id}]}]}} = history.()
    assert id == tag.id
    Application.put_env(:groupher_server, :event_hub_live_topics, false)
    EventHub.install_registry!()
    assert {:ok, _} = CMS.Communities.unset_tag(post, tag.id, owner, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Communities.set_tag(post, tag.id, owner, Ecto.UUID.generate())
    Application.put_env(:groupher_server, :event_hub_live_topics, true)
    EventHub.install_registry!()
    assert {:error, :topic_source_unverified} = history.()
  end

  test "审核放行沿用原发表选版和私有边界，审核期间新增成员不改变来源" do
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    params = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    assert {:ok, %{boundary: initial}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), params)

    assert {:ok, %{community: config}} = ReviewBot.configs_for_target(site.id, :article)

    config
    |> ReviewBotConfig.changeset(%{review_mode: :ai_first, version: config.version + 1})
    |> Repo.update!()

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})

    attrs =
      attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(mock_rich_text("Docker")))

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    selection = Repo.get_by!(ArticleEvent, article_id: post.id, type: :publish)
    identity = [type: "subs_post_topic_selection", operation_ref: selection.operation_ref]
    hold = Repo.get_by!(CMS.Model.ArticleReviewBlock, article_id: post.id, type: :ai_review_hold)
    refute Repo.get_by(Event, identity)
    refute Repo.get_by(PostPublication, target_ref: post.id)

    grant = %{params | action: :grant, user_id: reader.id, boundary: initial}

    assert {:ok, %{boundary: later}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

    assert later > initial

    request = hold.artiment_review_id

    assert {:ok, _} =
             Repo.transact_result(fn -> CMS.Review.Requests.claim_in_transaction(request) end)

    assert {:ok, _} = CMS.Review.apply_result_internal(request, %{"status" => "clear"})

    fact = Repo.get_by!(PostPublication, target_ref: post.id)
    assert fact.private_boundary == initial
    event = Repo.get_by!(Event, identity)
    assert event.payload["publication_ref"] == fact.occurrence_ref
    assert event.payload["sequence"] == selection.sequence
    assert event.payload["selection_ref"] == selection.after_snapshot_id
    assert event.payload["private_boundary"] == initial
  end

  test "私有首发和编辑各登记一次，重复命令保留原边界和三修订", %{registry: registry} do
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    params = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    assert {:ok, %{boundary: initial}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), params)

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})

    attrs =
      attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(mock_rich_text("first")))

    command = Ecto.UUID.generate()

    publish = fn ->
      CMS.Articles.create_and_publish_article(site, :post, attrs, owner, command_id: command)
    end

    assert {:ok, %{article: post}} = publish.()
    assert {:ok, %{article: %{id: id}}} = publish.()
    assert id == post.id
    fact = Repo.get_by!(PostPublication, target_ref: id)
    assert fact.private_boundary == initial
    root = Repo.get_by!(Event, type: "post_first_visible", operation_ref: fact.operation_ref)
    assert root.payload["private_boundary"] == initial
    assert {:ok, %{fact: ^fact}} = CMS.Articles.PostPublicationJoint.source(root.id)
    assert {:error, _} = CMS.check_resource_access(nil, :read, site)
    assert {:error, _} = CMS.check_resource_access(reader, :read, site)

    grant = %{params | action: :grant, user_id: reader.id, boundary: initial}

    assert {:ok, %{boundary: current}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

    article = Repo.get!(Article, id)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               site,
               work.id,
               %{body_bag: mock_body_bag(mock_rich_text("Docker"))},
               work.revision,
               owner,
               Ecto.UUID.generate()
             )

    edit = Ecto.UUID.generate()

    publish_edit = fn ->
      CMS.Articles.publish_article(
        article,
        site,
        %{working_copy_id: work.id, revision: saved.revision},
        fact.selection_ref,
        owner,
        edit
      )
    end

    assert {:ok, _} = publish_edit.()
    assert {:ok, _} = publish_edit.()
    assert Repo.get!(PostPublication, fact.occurrence_ref) == fact

    events =
      Repo.all(
        from(e in Event,
          where:
            e.type == "subs_post_topic_selection" and
              fragment("?->>'publication_ref' = ?", e.payload, ^fact.occurrence_ref),
          order_by: e.inserted_at
        )
      )

    assert length(events) == 2
    [first, second] = Enum.sort_by(events, & &1.payload["sequence"])
    assert first.payload["article_revision"] < second.payload["article_revision"]
    assert first.payload["binding_revision"] == second.payload["binding_revision"]
    assert second.payload["resource_revision"] == second.payload["article_revision"]

    history = fn ->
      Repo.transact_result(fn ->
        CMS.Articles.Tags.MatchFacts.history(fact.occurrence_ref)
      end)
    end

    assert {:ok, %{head: 2, rows: [publication, edit]}} = history.()
    assert publication.type == "publication"
    assert publication.event_id == first.id
    assert publication.private_boundary == initial
    assert edit.type == "selection"
    assert edit.event_id == second.id
    assert edit.private_boundary == current
    assert edit.snapshot_id == second.payload["selection_ref"]

    assert {:error, :rollback} =
             Repo.transact_result(fn ->
               Repo.delete!(edit)
               assert {:error, :topic_source_unverified} = history.()
               {:error, :rollback}
             end)

    for {event, boundary} <- [{first, initial}, {second, current}] do
      selection =
        Repo.get_by!(ArticleEvent,
          article_id: id,
          type: :publish,
          operation_ref: event.operation_ref
        )

      assert event.payload["sequence"] == selection.sequence
      assert event.payload["selection_ref"] == selection.after_snapshot_id
      assert event.payload["private_boundary"] == boundary
      assert %{"listeners" => %{"controlled_topic_scan" => _}} = event.expected_routes
      assert {:ok, evidence} = EventHub.handoff(registry, event.id, %{})
      assert {:ok, ^evidence} = EventHub.handoff(registry, event.id, %{})
    end
  end
end
