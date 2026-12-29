defmodule GroupherServer.Test.CMS.Interactions.InteractionProtocolTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Performance, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Model.{ArticleUpvote, CommandReceipt}
  alias CMS.Outbox.{InteractionDispatcher, InteractionProtocol}
  alias CMS.Tickets.InteractionSources
  alias Performance.SqlCapture

  @threads [:post, :blog, :doc, :changelog]
  @emotions [:downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn]

  setup do
    scopes = Application.get_env(:groupher_server, :event_hub_live_scopes, [])

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:interaction])
    EventHub.install_registry!()
    :ok
  end

  test "正式装配区分关闭与错误范围，拒绝普通持久化与 Runner" do
    assert {:ok, registry} = InteractionProtocol.registry()
    assert {:ok, :checked} = EventHub.check_declarations!()
    assert {:ok, %{events: [event], listeners: [listener]}} = EventHub.describe(registry, [])

    assert %{type: :interaction_change, persistence: nil, listeners: [:interaction_dispatch]} =
             event

    assert %{mode: :source_batch, execution: :interaction} = listener
    assert {:error, :unsupported_execution} = EventHub.consume(registry, listener.key, 0, 1)

    assert {:error, :missing_persistence_policy} =
             Repo.transact_result(fn -> EventHub.persist(registry, event.type, 1, %{}, nil) end)

    assert EventHub.registry!() == registry
    assert {:error, :unknown_event_hub_scope} = EventHub.live_registry(:absent)

    assert_raise ArgumentError, "non-test declaration", fn ->
      EventHub.assemble_isolated!(
        [InteractionProtocol],
        [interaction_dispatch: :interaction],
        [],
        registry.identity
      )
    end

    Application.put_env(:groupher_server, :event_hub_live_scopes, [])
    assert {:ok, ^registry} = EventHub.live_registry(:interaction)
    EventHub.install_registry!()
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:interaction)
    registry = EventHub.registry!()
    assert registry.events == %{}
    assert registry.listeners == %{}
    Application.put_env(:groupher_server, :event_hub_live_scopes, [:absent])
    assert_raise ArgumentError, "unknown live scope", fn -> EventHub.install_registry!() end
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:interaction)
  end

  for thread <- @threads do
    test "#{thread} 文章和评论的增撤路由、实际来源与 Ticket 去向" do
      thread = unquote(thread)
      {_, article, _, author} = mock_article(thread)
      {:ok, actor} = db_insert(:user)

      {:ok, comment} =
        CMS.Comments.create_comment(
          thread,
          article,
          mock_comment("source"),
          author,
          Ecto.UUID.generate()
        )

      {:ok, registry} = InteractionProtocol.registry()
      before_registration = changes(article, actor, [:upvote, :emotion, :collect])
      assert_routes(registry, before_registration, unquote(thread == :post))
      assert {:ok, _} = InteractionSources.register(thread, article.id)

      after_registration = changes(article, actor, [:upvote, :emotion, :collect])
      comments = changes(comment, actor, [:upvote, :emotion])
      assert_routes(registry, after_registration, true)
      assert_routes(registry, comments, true)
      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count == 16

      for event <- before_registration ++ after_registration ++ comments do
        roles = expected(event, true)

        assert roles ==
                 Repo.all(
                   from(t in ConsumerTodo,
                     where: t.event_id == ^event.id,
                     order_by: t.consumer,
                     select: t.consumer
                   )
                 )

        assert %{wakeup_pending: false} = Repo.get!(InteractionEvent, event.id)
      end

      assert {:ok, 0} = InteractionDispatcher.dispatch()

      assert 0 ==
               Repo.aggregate(
                 from(e in EventHub.Model.Event, where: e.type == "interaction_change"),
                 :count
               )
    end
  end

  test "完整情绪字典与原版本，非法维度和错误版本隔离" do
    {_, article, _, actor} = mock_article(:post)
    {:ok, registry} = InteractionProtocol.registry()
    [event | _] = changes(article, actor, [:emotion])

    for emotion <- @emotions do
      source = with_emotion(event, emotion)
      assert_routes(registry, [source], true)
    end

    event_id = event.id

    for changed <- [
          %{event | payload_version: 2},
          %{event | rule_version: 2},
          %{event | action: :reconcile},
          %{event | suboperation_ref: Ecto.UUID.generate()},
          %{event | stable_target_ref: Ecto.UUID.generate()},
          %{event | article_thread: "unknown"},
          with_emotion(event, :upvote)
        ] do
      assert {:ok, %{^event_id => {:error, _}}} = InteractionProtocol.plan(registry, [changed])
    end

    assert {:error, :duplicate_interaction_source} =
             InteractionProtocol.plan(registry, [event, event])
  end

  test "事实、唯一事件、Receipt 一起回滚，重放和无变化不重复发出" do
    {_, article, _, actor} = mock_article(:post)
    command = Ecto.UUID.generate()

    assert {:error, :forced_rollback} =
             Repo.transact_result(fn ->
               assert {:ok, _} = CMS.Interactions.upvote(article, actor, command)
               {:error, :forced_rollback}
             end)

    refute Repo.get_by(CommandReceipt, command_id: command)
    refute Repo.get_by(ArticleUpvote, article_id: article.id, user_id: actor.id)
    refute Repo.get_by(InteractionEvent, article_ref: article.id)
    assert {:ok, %{reaction_outcome: :changed}} = CMS.Interactions.upvote(article, actor, command)
    assert {:ok, %{reaction_outcome: :changed}} = CMS.Interactions.upvote(article, actor, command)

    assert {:ok, %{reaction_outcome: :unchanged}} =
             CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())

    assert 1 ==
             Repo.aggregate(
               from(e in InteractionEvent, where: e.article_ref == ^article.id),
               :count
             )

    assert {:ok, 1} = InteractionDispatcher.dispatch()
    assert {:ok, 0} = InteractionDispatcher.dispatch()
  end

  test "真实点赞批次维持原派发 SQL 和合并代次" do
    for scopes <- [[], [:interaction]] do
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()
      run = &InteractionDispatcher.dispatch/0
      {_, article, _, actor} = mock_article(:post)
      _ = changes(article, actor, [:upvote])
      {{:ok, 2}, sample} = SqlCapture.capture(Ecto.UUID.generate(), "interaction_dispatch", run)
      assert sample.status == "collected" and sample.unattributed == 0
      assert length(sample.queries) > 0

      assert %{requested: 1, applied: 0} =
               Repo.get_by!(ConsumerProgress, consumer: "preview", target_ref: article.id)

      assert %{requested: 1, applied: 0} =
               Repo.get_by!(ConsumerProgress, consumer: "stats", target_ref: article.id)

      assert {:ok, 0} = run.()
    end
  end

  defp changes(target, actor, types) do
    for type <- types, action <- [:add, :remove] do
      command = Ecto.UUID.generate()

      args =
        if type == :emotion, do: [target, :heart, actor, command], else: [target, actor, command]

      name =
        if action == :add,
          do: type,
          else:
            Map.fetch!(
              %{upvote: :undo_upvote, collect: :undo_collect, emotion: :undo_emotion},
              type
            )

      assert {:ok, %{reaction_outcome: :changed}} = apply(CMS.Interactions, name, args)
      receipt = Repo.get_by!(CommandReceipt, command_id: command)
      event = Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)

      assert event.type == type and event.action == action and
               event.stable_target_ref == to_string(target.id)

      event
    end
  end

  defp with_emotion(event, emotion) do
    value = Atom.to_string(emotion)

    %{
      event
      | emotion: value,
        suboperation_ref: String.replace(event.suboperation_ref, "/heart/", "/#{value}/")
    }
  end

  defp assert_routes(registry, events, ticket?) do
    assert {:ok, routes} = InteractionProtocol.plan(registry, events)

    for event <- events do
      assert {:ok, roles} = Map.fetch!(routes, event.id)
      assert Enum.sort(roles) == expected(event, ticket?)
    end
  end

  defp expected(event, ticket?) do
    base = if event.target_type == :article, do: ["analysis", "stats"], else: ["stats"]
    ticket = if ticket? and event.type != :collect, do: ["ticket"], else: []

    effects =
      case {event.target_type, event.type, event.action} do
        {:article, :collect, _} -> ["achievement", "notification"]
        {:article, :upvote, :add} -> ["achievement", "notification"]
        {:article, :upvote, :remove} -> ["notification"]
        {:comment, :upvote, _} -> ["notification"]
        _ -> []
      end

    Enum.sort(base ++ ticket ++ effects)
  end
end
