Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.ProjectionTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Jobs, Messaging, Performance}
  alias CMS.Model.CommandReceipt
  alias CMS.Outbox.Event
  alias Jobs.CMSOutboxInteraction
  alias Messaging.Model.Notice
  alias Performance.{SqlCapture, SqlCase}

  @moduletag :performance

  @tag :nightly_performance
  @tag scenario_case: "background.projection/post-upvote-delivery"
  test "measures the actual post-vote worker and its replay separately from the mutation" do
    {_community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, command)

    receipt =
      Repo.get_by!(CommandReceipt, initiator_key: to_string(actor.id), command_id: command)

    event =
      Repo.get_by!(Event,
        event: "interaction.post_upvote_added",
        operation_ref: receipt.operation_ref
      )

    notices =
      from(notice in Notice, where: notice.article_id == ^post.id and notice.user_id == ^owner.id)

    refute Repo.exists?(notices)

    job = %Oban.Job{args: %{"event_id" => event.id}, attempt: 1, max_attempts: 8}

    for phase <- ["first", "replay"] do
      {{:ok, :pass}, sample} =
        SqlCapture.capture(Ecto.UUID.generate(), "CMSOutboxInteraction", fn ->
          CMSOutboxInteraction.perform(job)
        end)

      assert %Event{status: :done, projections_applied_at: %DateTime{}} =
               Repo.get!(Event, event.id)

      assert Repo.aggregate(notices, :count) == 1

      SqlCase.publish("background.projection/post-upvote-delivery", sample, %{
        phase: phase,
        event: "interaction.post_upvote_added",
        jobs: 1
      })
    end
  end
end
