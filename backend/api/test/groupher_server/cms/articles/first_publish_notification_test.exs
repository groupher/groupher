defmodule GroupherServer.Test.CMS.Articles.FirstPublishNotificationTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Jobs, Messaging}
  alias CMS.Model.Article
  alias CMS.Outbox.Event
  alias Jobs.CMSOutboxArticle
  alias Messaging.Model.Notice
  alias Messaging.{NotificationRead, NotificationSnapshot, NotificationStore}

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    {community, view, _, actor} = mock_article(:post)

    article = Repo.get!(Article, view.id)

    event =
      Repo.one!(
        from(row in Event,
          where:
            row.resource_id == ^article.id and
              row.event == "article.first_published_notification"
        )
      )

    %{community: community, article: article, actor: actor, event: event}
  end

  test "actual publication notice survives delivery before outbox completion and root retry", f do
    recipients = f.event.data["notify_user_ids"]
    assert is_list(recipients)
    assert f.event.data["author"]["id"] == author_user_id(f.article.author_id)
    assert recipients != []

    assert {:error, _reason} =
             CMS.Outbox.execute(
               f.event.id,
               fn leased_event ->
                 assert {:ok, :captured} =
                          CMS.Articles.Effects.Publish.deliver_first_publish_notification(
                            leased_event
                          )

                 {:error, :interrupted_before_outbox_completion}
               end,
               on_error: :fail
             )

    assert Repo.get!(Event, f.event.id).status == :failed
    assert_notice_facts(f.event, recipients)
    notice_rows = notice_rows(f.event)

    assert {:ok, %{outcome: :requeued}} =
             with_jobs(fn ->
               CMS.retry_outbox_event(f.event.id, 1, f.actor, "resume first publication notice")
             end)

    job = %Oban.Job{args: %{"event_id" => f.event.id}, attempt: 1, max_attempts: 8}
    assert {:ok, :pass} = CMSOutboxArticle.perform(job)
    assert {:ok, :pass} = CMSOutboxArticle.perform(job)

    assert Repo.get!(Event, f.event.id).status == :done
    assert notice_rows(f.event) == notice_rows
    assert_notice_facts(f.event, recipients)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(hd(recipients))
  end

  defp assert_notice_facts(event, recipients) do
    assert notice_rows(event) == Enum.sort(recipients)

    for recipient <- recipients do
      assert {:ok, [%{shape: "single"}]} = NotificationStore.page(recipient, 10)
      assert {:ok, %{"title" => title}} = NotificationSnapshot.publication(recipient, event.id)
      assert title == event.data["title"]
    end

    refute Repo.exists?(
             from(n in Notice,
               where: n.article_id == ^event.resource_id and n.type == :article_published
             )
           )
  end

  defp notice_rows(event) do
    Repo.all(
      from(r in "publication_recipients",
        where: r.event_id == ^Ecto.UUID.dump!(event.id),
        order_by: r.recipient_id,
        select: r.recipient_id
      ),
      prefix: "messaging"
    )
  end

  defp author_user_id(author_id) do
    Repo.one!(
      from(author in CMS.Model.Author,
        where: author.id == ^author_id,
        select: author.user_id
      )
    )
  end

  defp with_jobs(action) do
    previous = Application.get_env(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)

    try do
      action.()
    after
      Application.put_env(:groupher_server, :env, previous)
    end
  end
end
