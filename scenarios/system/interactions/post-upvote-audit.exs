Code.require_file("post-upvote-notices.exs", __DIR__)

defmodule PostUpvoteAudit do
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo, Subs}
  alias GroupherServer.Seed.Target
  alias GroupherServer.Search.{IndexOwnership, Model.WriterState}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Model.{Community, CommunitySubscriber}
  alias PostUpvoteAudit.Notices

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
      expected = ~w(analysis notification stats ticket)

      expected =
        if event.action == :add, do: ["achievement" | expected], else: expected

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
      {"stats", "stable"}
    ]

    if Enum.sort(Enum.map(progress, &{&1.consumer, &1.scope_ref})) != search_projection(expected),
      do: fail(:unexpected_projection)

    # 只等待本地投影。旧搜索写端和 CDN 不参与订阅排空。
    local_projections = Enum.filter(progress, &(&1.consumer in ~w(preview stats)))

    if Enum.any?(todos, &(&1.status == :failed)) or
         Enum.any?(local_projections, &(&1.status == :failed)),
       do: fail(:consumer_failed)

    if Enum.all?(todos, &(&1.status in [:done, :terminated])) and
         Enum.all?(local_projections, &(&1.applied == &1.requested and is_nil(&1.lease_until))) do
      added = Enum.find(events, &(&1.action == :add))
      removed = Enum.find(events, &(&1.action == :remove))

      case Notices.verify(article, community_id, author, added, removed) do
        :ok -> :drained
        :pending -> :pending
        {:error, reason} -> fail(reason)
      end
    else
      :pending
    end
  end

  # AsyncStats 在接管后禁止向旧索引登记工作，审计按实际写权拒绝漏写和双写。
  defp search_projection(expected) do
    case Repo.get_by!(WriterState, logical_index: "artiments") do
      %WriterState{mode: :legacy, generation: 1} ->
        if System.get_env("SCENARIO_INBOX") == "1", do: fail(:search_not_owned)
        Enum.sort([{"search", "stable"} | expected])

      %WriterState{mode: :owned, generation: 2} = writer ->
        {:ok, target} =
          IndexOwnership.target(%{
            provider: "algolia",
            account: "isolated",
            environment: "isolated",
            index: "artiments"
          })

        if System.get_env("SCENARIO_INBOX") != "1" or writer.index_name != target.index_name or
             writer.task_namespace != target.task_namespace,
           do: fail(:search_writer_mismatch)

        expected

      _ ->
        fail(:search_writer_mismatch)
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
