Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.ProjectionTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Messaging, Performance}
  alias CMS.Interactions.{Consumers, MemberPreviews, Projection.AsyncStats}
  alias CMS.Interactions.Model.{ConsumerTodo, InteractionEvent}
  alias CMS.Model.CommandReceipt
  alias CMS.Outbox.InteractionDispatcher
  alias Messaging.Model.Notice
  alias Performance.{SqlCapture, SqlCase}

  @moduletag :performance

  @tag :nightly_performance
  @tag scenario_case: "background.projection/post-upvote-publication"
  test "measures actual batch publication and repeated idle delivery separately from the mutation" do
    {_community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, command)

    receipt =
      Repo.get_by!(CommandReceipt, initiator_key: to_string(actor.id), command_id: command)

    event = Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
    notices = from(n in Notice, where: n.article_id == ^post.id and n.user_id == ^owner.id)
    refute Repo.exists?(notices)

    for phase <- ["first", "idle"] do
      {{:ok, :pass}, sample} =
        SqlCapture.capture(Ecto.UUID.generate(), "InteractionPublication", fn ->
          with {:ok, _} <- InteractionDispatcher.dispatch(),
               {:ok, _} <- AsyncStats.run(),
               {:ok, _} <- MemberPreviews.run(),
               {:ok, _} <- Consumers.run(:notification) do
            {:ok, :pass}
          end
        end)

      refute Repo.get!(InteractionEvent, event.id).wakeup_pending
      assert %{status: :done} = Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "stats")

      assert %{status: :done} =
               Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "notification")

      assert %{upvotes_count: 1} = CMS.Interactions.public_state(post)
      assert Repo.aggregate(notices, :count) == 1

      SqlCase.publish("background.projection/post-upvote-publication", sample, %{
        sources: 1,
        roles: 3,
        phase: phase
      })
    end
  end
end
