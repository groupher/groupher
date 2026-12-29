defmodule GroupherServer.Test.CMS.Interactions.CommentOutboxContext do
  use GroupherServer.TestMate

  alias GroupherServer.CMS

  alias CMS.Model.{Article, CommandReceipt, CommunitySubscriber}
  alias CMS.Interactions.Model.{InteractionEvent, ConsumerTodo}
  alias CMS.Interactions.Consumers
  alias CMS.Outbox.InteractionDispatcher

  setup do
    {source, post, _, author} = mock_article(:post)
    {:ok, mirror} = db_insert(:community)
    {:ok, actor} = db_insert(:user)

    article = Repo.get!(Article, post.id)

    {:ok, binding} =
      Repo.transact_result(fn ->
        CMS.Articles.BindingPersist.mirror(article, mirror, Ecto.UUID.generate())
      end)

    {:ok, original} =
      CMS.Comments.create_comment(
        source,
        :post,
        article_inner_id(post, source),
        mock_comment(),
        author,
        Ecto.UUID.generate()
      )

    {:ok, comment} =
      FrontDesk.comment(%{
        article: %{community: mirror.slug, thread: :post, inner_id: binding.inner_id},
        inner_id: original.inner_id
      })

    {:ok, ~m(source mirror actor comment)a}
  end

  for reaction <- [:upvote, :emotion] do
    @reaction reaction
    test "#{reaction} freezes Y context and delivery never subscribes to X or Y", context do
      ~m(source mirror actor comment)a = context
      command_id = Ecto.UUID.generate()
      assert {:ok, _} = react(@reaction, comment, actor, command_id)
      event = Repo.get_by!(InteractionEvent, operation_ref: receipt_operation(actor, command_id))
      assert event.community_ref == mirror.id
      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count >= 1
      assert {:ok, _} = Consumers.run(:notification)
      assert {:ok, []} = Consumers.run(:notification)

      if @reaction == :upvote do
        assert %{status: :done} =
                 Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "notification")
      else
        refute Repo.get_by(ConsumerTodo, event_id: event.id, consumer: "notification")
        assert Repo.get_by(ConsumerTodo, event_id: event.id, consumer: "stats")
      end

      refute Repo.get_by(CommunitySubscriber, community_id: mirror.id, user_id: actor.id)
      refute Repo.get_by(CommunitySubscriber, community_id: source.id, user_id: actor.id)
    end
  end

  test "a removed request Community does not redirect a delayed reaction", context do
    ~m(source mirror actor comment)a = context
    command_id = Ecto.UUID.generate()
    assert {:ok, _} = react(:upvote, comment, actor, command_id)
    event = Repo.get_by!(InteractionEvent, operation_ref: receipt_operation(actor, command_id))

    Repo.delete_all(
      from(c in GroupherServer.ReviewBot.Model.ReviewBotConfig,
        where: c.community_id == ^mirror.id
      )
    )

    assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(mirror.slug)

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = Consumers.run(:notification)

    assert %{status: :terminated} =
             Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "notification")

    refute Repo.get_by(CommunitySubscriber, community_id: source.id, user_id: actor.id)
  end

  test "interaction intents carry their request Community", context do
    ~m(mirror actor comment)a = context
    id = Ecto.UUID.generate()
    assert {:ok, _} = react(:upvote, comment, actor, id)
    event = Repo.get_by!(InteractionEvent, operation_ref: receipt_operation(actor, id))
    assert event.community_ref == mirror.id
    assert event.target_type == :comment
    assert event.type == :upvote
    assert event.identity_ref == actor.id
  end

  defp react(:upvote, comment, actor, id), do: CMS.Interactions.upvote(comment, actor, id)

  defp react(:emotion, comment, actor, id) do
    CMS.Interactions.emotion(comment, :heart, actor, id)
  end

  defp receipt_operation(actor, command_id) do
    Repo.get_by!(CommandReceipt, initiator_key: to_string(actor.id), command_id: command_id).operation_ref
  end
end
