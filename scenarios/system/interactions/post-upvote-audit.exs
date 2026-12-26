defmodule PostUpvoteAudit do
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Messaging, Repo, Subs}
  alias GroupherServer.Seed.Target
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Model.{Community, CommunitySubscriber}
  alias Messaging.Notices.Dedup

  def run([article, slug, phase]) when phase in ["vote", "undo"] do
    mark(:validate_target)

    unless System.get_env("RUNNER_ENVIRONMENT") == "github-hosted" and
             System.get_env("GITHUB_JOB") == "scenarios" and System.get_env("CI") == "true",
           do: fail(:runner_identity)

    unless slug == System.get_env("SCENARIO_SEED_RUN") and
             Ecto.UUID.cast(article) == {:ok, article},
           do: fail(:fixture_identity)

    unless Target.check_environment(Mix.env(), System.get_env(), Repo.config()) == {:ok, :pass},
      do: fail(:seed_environment)

    mark(:start_repo)
    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = Application.ensure_all_started(:postgrex)
    {:ok, _} = Repo.start_link(pool_size: 1)
    mark(:admit_database)
    {:ok, :pass} = Target.admit()

    mark(:read_evidence)
    community = Repo.get_by!(Community, slug: slug)
    actions = if phase == "vote", do: [:add], else: [:add, :remove]
    wait(article, community, actions, System.monotonic_time(:millisecond) + 25_000)
  end

  defp wait(article, community, actions, deadline) do
    case inspect_article(article, community, actions) do
      :drained ->
        :ok

      :pending ->
        if System.monotonic_time(:millisecond) >= deadline, do: fail(:not_drained)
        Process.sleep(300)
        wait(article, community, actions, deadline)
    end
  end

  defp inspect_article(article, community, actions) do
    events =
      Repo.all(
        from(e in InteractionEvent,
          where: e.article_ref == ^article and e.target_type == :article and e.type == :upvote
        )
      )

    if Enum.sort(Enum.map(events, & &1.action)) != actions, do: fail(:event_cardinality)
    [member] = Enum.uniq(Enum.map(events, & &1.identity_ref))
    [author] = Enum.uniq(Enum.map(events, & &1.author_user_ref))
    true = member != author and Enum.all?(events, &(&1.community_ref == community.id))

    assert_no_subscription(Repo.reload!(community), Repo.get!(Accounts.Model.User, member))

    if Enum.any?(events, & &1.wakeup_pending) do
      :pending
    else
      inspect_consumers(article, community.id, author, events)
    end
  end

  defp inspect_consumers(article, community_id, author, events) do
    ids = Enum.map(events, & &1.id)
    todos = Repo.all(from(t in ConsumerTodo, where: t.event_id in ^ids))

    for event <- events do
      expected = ~w(analysis stats ticket)

      expected =
        if event.action == :add, do: ~w(achievement notification) ++ expected, else: expected

      actual = for todo <- todos, todo.event_id == event.id, do: todo.consumer
      if Enum.sort(actual) != Enum.sort(expected), do: fail(:unexpected_consumer)
    end

    progress =
      Repo.all(
        from(p in ConsumerProgress,
          where: p.target_type == "article" and p.target_ref == ^article and p.type == "upvote"
        )
      )

    expected = [
      {"cache", "preview"},
      {"cache", "stable"},
      {"preview", "stable"},
      {"search", "stable"},
      {"stats", "stable"}
    ]

    if Enum.sort(Enum.map(progress, &{&1.consumer, &1.scope_ref})) != expected,
      do: fail(:unexpected_projection)

    # Search/Cache 意图必须登记。外部索引和 CDN 不参与此 job 的订阅排空。
    local_projections = Enum.filter(progress, &(&1.consumer in ~w(preview stats)))

    if Enum.any?(todos, &(&1.status == :failed)) or
         Enum.any?(local_projections, &(&1.status == :failed)),
       do: fail(:consumer_failed)

    if Enum.all?(todos, &(&1.status in [:done, :terminated])) and
         Enum.all?(local_projections, &(&1.applied == &1.requested and is_nil(&1.lease_until))) do
      added = Enum.find(events, &(&1.action == :add))
      assert_notices(article, community_id, author, added.id)
      :drained
    else
      :pending
    end
  end

  defp assert_notices(article, community_id, author, event_id) do
    publish =
      Repo.one!(
        from(e in CMS.Outbox.Event,
          where:
            e.event == "article.first_published_notification" and e.resource_type == "article" and
              e.resource_id == ^article
        )
      )

    true = publish.data["community_id"] == community_id

    # Seed 首次发布会给管理员发送独立提醒，按正式 Outbox 冻结的去向归因。
    publish_notices =
      for recipient <- publish.data["notify_user_ids"] do
        {:article_published, recipient, "article-first-publication:#{publish.id}:#{recipient}"}
      end

    notices =
      Repo.all(
        from(n in Messaging.Model.Notice,
          left_join: d in Dedup,
          on: d.notice_id == n.id,
          where: n.article_id == ^article,
          select: {n.type, n.user_id, d.delivery_key}
        )
      )

    case notices -- publish_notices do
      [{:upvote, ^author, key}] ->
        if key != "interaction:#{event_id}:notification", do: fail(:unexpected_delivery_key)

      [] ->
        fail(:author_notification_missing)

      _ ->
        fail(:unexpected_recipients)
    end
  end

  defp assert_no_subscription(community, member) do
    if Repo.exists?(from(s in CommunitySubscriber, where: s.community_id == ^community.id)) or
         Repo.exists?(
           from(s in Subs.Model.Subscription, where: s.community_ref == ^community.ref)
         ) or
         community.subscribers_count != 0 or
         (community.meta && community.meta.subscribed_user_ids not in [nil, []]) or
         member.subscribed_communities_count != 0 or
         (member.meta && member.meta.subscribed_communities_ids not in [nil, []]) do
      fail(:implicit_subscription)
    end
  end

  defp fail(reason) do
    mark(reason)
    System.halt(1)
  end

  defp mark(stage), do: IO.puts("BS3_AUDIT:#{stage}")
end

PostUpvoteAudit.run(System.argv())
