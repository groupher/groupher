# Run with MIX_ENV=test mix run --no-start scripts/ticket_feedback_perf.exs.
# The caller explicitly selects the local test DB and output directory. An
# interrupted run can reuse its own fixture.json on the same database.
alias GroupherServer.{CMS, Repo}
alias CMS.Tickets.{InteractionIntents, Model.InteractionIntent}
import Ecto.Query

Code.require_file("ticket_feedback_perf/outbox.exs", __DIR__)
alias TicketFeedbackCapacity.Outbox, as: OutboxAcceptance

name = System.fetch_env!("TEST_DB_NAME")
config = Repo.config()

unless Mix.env() == :test and String.ends_with?(name, "_test") and config[:database] == name and
         config[:hostname] in ["localhost", "127.0.0.1"] do
  raise("Select the checkout-owned local test database")
end

output = System.fetch_env!("TICKET_FEEDBACK_PERF_OUTPUT")

harness_sha256 =
  File.read!(__ENV__.file) |> then(&:crypto.hash(:sha256, &1)) |> Base.encode16(case: :lower)

File.mkdir_p!(output)

Application.put_env(
  :groupher_server,
  Repo,
  config
  |> Keyword.put(:log, false)
  |> Keyword.put(:migration_source, "ticket_feedback_capacity_migrations")
  |> Keyword.put(:pool_size, 27)
  |> Keyword.put(:pool, DBConnection.ConnectionPool)
)

OutboxAcceptance.configure_cache_adapter()
{:ok, _} = Application.ensure_all_started(:groupher_server)
Logger.configure(level: :warning)
:ok = :code.ensure_modules_loaded(Application.spec(:groupher_server, :modules))

defmodule TicketFeedbackCapacity.JobSchema do
  use Ecto.Migration
  @version System.system_time(:microsecond)
  def version, do: @version
  def schema_name, do: "ticket_feedback_capacity_#{@version}"
  def up, do: Oban.Migration.up(prefix: schema_name(), create_schema: true)
end

defmodule TicketFeedbackCapacity do
  @moduledoc false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Gate.RateLimit.Publish.Model.PublishThrottle
  alias CMS.Interactions.Model.MemberPreviewBatch
  alias CMS.Model.{ArticleUpvote, PostReactionInfo}
  alias CMS.Model.Interaction.RoaringBitmap
  require RoaringBitmap

  def fixture(output, name) do
    file = Path.join(output, "fixture.json")

    if File.exists?(file) do
      %{
        "database" => ^name,
        "community" => id,
        "post" => post_id,
        "tickets" => tickets,
        "prefix" => prefix
      } = Jason.decode!(File.read!(file))

      c = Repo.get!(CMS.Model.Community, id)
      {:ok, p, _, _, binding} = CMS.Tickets.Query.source_post(c, post_id)
      {c, %{p | community: c, inner_id: binding.inner_id}, tickets, prefix}
    else
      {c, p, _, admin} = mock_article(:post)
      prefix = "tfbench#{c.id}u"

      {:ok, _} =
        GroupherServer.Test.PassportFixture.grant_community(
          admin,
          c.slug,
          Map.new(
            ~w(ticket.create ticket.read_internal ticket.manage_visibility ticket.link_source),
            &{&1, true}
          )
        )

      time = DateTime.utc_now(:second)

      ids =
        Enum.chunk_every(1..9999, 500)
        |> Enum.flat_map(fn chunk ->
          rows =
            Enum.map(chunk, fn n ->
              %{
                login: prefix <> to_string(n),
                nickname: prefix <> to_string(n),
                avatar: "/bench.png",
                inserted_at: time,
                updated_at: time
              }
            end)

          {_, users} = Repo.insert_all(Accounts.Model.User, rows, returning: [:id])
          Enum.map(users, & &1.id)
        end)

      seed_votes(p, admin, ids)

      tickets =
        for n <- 1..20 do
          if Repo.exists?(from(t in PublishThrottle, where: t.user_id == ^admin.id)) do
            {:ok, _} =
              CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(:last_publish_time, admin,
                minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
              )
          end

          {:ok, draft} =
            CMS.Tickets.create_from_post(
              c,
              p.id,
              %{title: "Capacity #{n}", digest: "Feedback capacity"},
              admin,
              Ecto.UUID.generate()
            )

          {:ok, t} = CMS.Tickets.internal_ticket(c, draft.id, admin)

          {:ok, _} =
            CMS.Tickets.publish(
              c,
              t.id,
              "Capacity review",
              t.working_copy_revision,
              t.lifecycle_version,
              t.workflow_version,
              admin,
              Ecto.UUID.generate(),
              CMS.Tickets.Publication.preview_anchor(c, t.id)
            )

          t.id
        end

      File.write!(
        file,
        Jason.encode!(%{
          database: name,
          community: c.id,
          post: p.id,
          tickets: tickets,
          prefix: prefix
        })
      )

      {c, p, tickets, prefix}
    end
  end

  def verify(community, hot_post, dir) do
    path = Path.join(dir, "link.json")

    link =
      if File.exists?(path) do
        Jason.decode!(File.read!(path))
      else
        author =
          Repo.one!(
            from(a in CMS.Model.Author,
              join: u in Accounts.Model.User,
              on: u.id == a.user_id,
              where: a.id == ^hot_post.author_id,
              select: u
            )
          )

        {_, cold, _, _} = mock_article(:post, community, author)

        {:ok, draft} =
          CMS.Tickets.create_from_post(
            community,
            cold.id,
            %{title: "Capacity link probe", digest: "Owns no published path"},
            author,
            Ecto.UUID.generate()
          )

        {:ok, internal} = CMS.Tickets.internal_ticket(community, draft.id, author)
        id = "ticket-feedback-link-#{System.unique_integer()}"
        Process.put(:member_scans, 0)

        :telemetry.attach(
          id,
          [:groupher_server, :repo, :query],
          fn _, _, metadata, _ ->
            sql = metadata.query

            if Process.get(:member_scans) && is_binary(sql) &&
                 String.contains?(sql, "ticket_feedback_members") do
              Process.put(:member_scans, Process.get(:member_scans) + 1)
            end
          end,
          nil
        )

        {us, {:ok, _}} =
          :timer.tc(fn ->
            CMS.Tickets.link_source(
              community,
              draft.id,
              :post,
              hot_post.id,
              internal.workflow_version,
              author,
              Ecto.UUID.generate()
            )
          end)

        :telemetry.detach(id)

        report = %{
          "ticket" => draft.id,
          "duration_ms" => us / 1000,
          "participant_queries" => Process.delete(:member_scans)
        }

        File.write!(path, Jason.encode!(report))
        report
      end

    drain(community)
    {:ok, audit} = CMS.Tickets.FeedbackRebuild.run(community, [dry_run: true], fn _ -> :pass end)
    %{audit: audit, link: link}
  end

  defp drain(c) do
    case Repo.one(
           from(ch in CMS.Tickets.Model.InteractionIntent,
             where: ch.community_id == ^c.id,
             order_by: ch.id,
             limit: 1,
             select: ch.id
           )
         ) do
      nil ->
        :ok

      id ->
        {:ok, _} = CMS.Tickets.InteractionIntents.consume(c.id, id)
        drain(c)
    end
  end

  # One executor per actor preserves command ordering. A schedule is generated
  # before sending commands, so slow replies cannot lower the offered rate.
  def measure(c, posts, clients, duration, period, mode) do
    outbox = OutboxAcceptance.before_run(posts, c, clients, mode, duration)
    start_at = System.monotonic_time(:millisecond) + 1_500
    worker = GroupherServer.Jobs.ArticleInsightsAggregation
    since = DateTime.utc_now()
    mid_window = DateTime.add(since, div(duration, 2) + 1_500, :millisecond)

    job =
      if mode == :full and System.get_env("TICKET_FEEDBACK_LIVE_ANALYSIS") == "1" do
        {:ok, job} =
          Oban.insert(worker.new(%{}, queue: :analysis_bench, scheduled_at: mid_window))

        job
      end

    rounds = div(duration, period)
    consumer = if mode == :full, do: Task.async(fn -> consume(c, start_at + duration, 0) end)

    preview_observer =
      Task.async(fn ->
        observe_previews(Enum.map(posts, & &1.id), start_at + duration + 60_000, 0, false)
      end)

    results =
      Task.async_stream(
        Enum.with_index(clients),
        fn {actor, index} ->
          post = Enum.at(posts, rem(index, length(posts)))
          offset = div(index * period, length(clients))

          for seq <- 0..(rounds - 1) do
            scheduled = start_at + seq * period + offset
            Process.sleep(max(0, scheduled - System.monotonic_time(:millisecond)))
            run_command(post, actor, index, seq, scheduled)
          end
        end,
        max_concurrency: length(clients),
        timeout: duration + 60_000
      )
      |> Enum.flat_map(fn {:ok, list} -> list end)

    try do
      OutboxAcceptance.after_run(
        outbox,
        results,
        DateTime.add(since, 1_500, :millisecond),
        duration
      )
    rescue
      error ->
        path =
          Path.join(System.fetch_env!("TICKET_FEEDBACK_PERF_OUTPUT"), "failed-commands.json.gz")

        samples = Enum.map(results, &Map.update!(&1, :status, fn status -> inspect(status) end))
        File.write!(path, :zlib.gzip(Jason.encode!(samples)))
        reraise error, __STACKTRACE__
    end

    send(preview_observer.pid, :writers_done)

    pending =
      Repo.aggregate(
        from(ch in CMS.Tickets.Model.InteractionIntent, where: ch.community_id == ^c.id),
        :count
      )

    backlog_ms =
      if consumer do
        send(consumer.pid, :writers_done)
        Task.await(consumer, 65_000)
      end

    if job do
      job = Repo.get!(Oban.Job, job.id, prefix: Oban.config().prefix)
      post_ids = Enum.map(posts, & &1.id)

      events =
        from(e in GroupherServer.Analysis.Model.MetricEvent, where: e.article_id in ^post_ids)

      consumed = Repo.aggregate(from(e in events, where: not is_nil(e.aggregated_at)), :count)
      pending_metrics = Repo.aggregate(from(e in events, where: is_nil(e.aggregated_at)), :count)

      unless job.state == "completed" and consumed > 0 and pending_metrics > 0 and
               DateTime.diff(job.completed_at, mid_window, :millisecond) < div(duration, 2) do
        raise "Mid-window consumer did not finish while writers were active"
      end

      File.write!(
        Path.join(System.fetch_env!("TICKET_FEEDBACK_PERF_OUTPUT"), "analysis-mid-window.json"),
        Jason.encode!(
          %{
            worker: job.worker,
            job_id: job.id,
            state: job.state,
            attempts: job.attempt,
            scheduled_at: job.scheduled_at,
            attempted_at: job.attempted_at,
            completed_at: job.completed_at,
            execution_ms: DateTime.diff(job.completed_at, job.attempted_at, :millisecond),
            consumed_by_job: consumed,
            pending_at_end: pending_metrics,
            workload_launched_at: since
          },
          pretty: true
        )
      )
    end

    completed_in_window =
      Enum.count(results, &(&1.finished_at < start_at + duration and &1.status == :ok))

    %{
      samples: results,
      preview_oldest_ms: Task.await(preview_observer, 65_000),
      oldest_ms: backlog_ms,
      pending: pending,
      completed_in_window: completed_in_window
    }
  end

  def await_previews(posts) do
    observe_previews(
      Enum.map(posts, & &1.id),
      System.monotonic_time(:millisecond) + 60_000,
      0,
      true
    )
  end

  # Include batches still pending after the last writer returns. A worker
  # crash or discarded job must fail the run instead of reporting convergence.
  defp observe_previews(post_ids, deadline, peak, writers_done?) do
    oldest =
      Repo.one(
        from(b in MemberPreviewBatch,
          where: b.article_id in ^post_ids,
          select: min(b.available_at)
        )
      )

    cond do
      is_nil(oldest) and writers_done? ->
        peak

      System.monotonic_time(:millisecond) > deadline ->
        raise "Preview backlog remained after the writers finished"

      true ->
        age =
          if oldest,
            do: max(0, DateTime.diff(DateTime.utc_now(), oldest, :millisecond) + 250),
            else: 0

        receive do
          :writers_done -> observe_previews(post_ids, deadline, max(age, peak), true)
        after
          100 -> observe_previews(post_ids, deadline, max(age, peak), writers_done?)
        end
    end
  end

  def verify_reactions(posts) do
    for post <- posts do
      facts = from(v in ArticleUpvote, where: v.article_id == ^post.id)
      count = Repo.aggregate(facts, :count)

      expected =
        Repo.all(
          from(v in facts,
            order_by: [desc: v.inserted_at, desc: v.id],
            limit: 5,
            select: v.user_id
          )
        )

      {projected_count, bitmap_count, members} =
        Repo.one!(
          from(i in PostReactionInfo,
            where: i.article_id == ^post.id,
            select:
              {i.upvotes_count, RoaringBitmap.cardinality(i.upvoted_user_ids),
               i.latest_upvoted_users}
          )
        )

      missing_in_bitmap =
        Repo.aggregate(
          from(v in facts,
            join: i in PostReactionInfo,
            on: i.article_id == v.article_id,
            where: not RoaringBitmap.contains(i.upvoted_user_ids, v.user_id)
          ),
          :count
        )

      actual = Enum.map(members, &Map.fetch!(&1, "id"))

      unless count == projected_count and count == bitmap_count and missing_in_bitmap == 0 and
               expected == actual do
        raise "Post #{post.id} inconsistent: #{inspect({count, projected_count, bitmap_count, missing_in_bitmap, expected, actual})}"
      end

      %{post_id: post.id, votes: count, preview_ids: actual}
    end
  end

  def observe_request(_event, _, %{batch_id: batch_id}, _) do
    OutboxAcceptance.observe_preview(batch_id)

    if stats = Process.get(:feedback_perf_sql) do
      Process.put(:feedback_perf_sql, Map.put(stats, :preview_batch_id, batch_id))
    end
  end

  def fixture_for_trial(identities, post_count, ticket_count) do
    {community, first, _, admin} = mock_article(:post)

    {:ok, _} =
      GroupherServer.Test.PassportFixture.grant_community(
        admin,
        community.slug,
        Map.new(~w(ticket.create ticket.read_internal ticket.manage_visibility), &{&1, true})
      )

    posts = [
      first
      | List.duplicate(:post, post_count - 1)
        |> Enum.map(fn thread ->
          {_, post, _, _} = mock_article(thread, community, admin)
          post
        end)
    ]

    for post <- posts do
      seed_votes(post, admin, identities)

      for n <- 1..ticket_count do
        if Repo.exists?(from(t in PublishThrottle, where: t.user_id == ^admin.id)) do
          {:ok, _} =
            CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(:last_publish_time, admin,
              minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
            )
        end

        {:ok, draft} =
          CMS.Tickets.create_from_post(
            community,
            post.id,
            %{title: "Trial #{n}", digest: "Feedback trial"},
            admin,
            Ecto.UUID.generate()
          )

        {:ok, t} = CMS.Tickets.internal_ticket(community, draft.id, admin)

        {:ok, _} =
          CMS.Tickets.publish(
            community,
            t.id,
            "Capacity review",
            t.working_copy_revision,
            t.lifecycle_version,
            t.workflow_version,
            admin,
            Ecto.UUID.generate(),
            CMS.Tickets.Publication.preview_anchor(community, t.id)
          )
      end
    end

    drain(community)
    {community, posts}
  end

  defp seed_votes(post, admin, ids) do
    {:ok, _} =
      Repo.transact(fn ->
        [real_actor | seed_rest] = ids

        insert_seed_votes(post, Repo.get!(Accounts.Model.User, real_actor), [admin.id | seed_rest])

        {:ok, :pass}
      end)
  end

  defp insert_seed_votes(post, admin, ids) do
    {:ok, _} = CMS.Interactions.upvote(post, admin, Ecto.UUID.generate())
    now = DateTime.utc_now(:second)
    users = [admin.id | ids]
    size = length(users)

    # The first undo must delete a real fact. Use identical fact timestamps
    # to exercise the id tie-breaker in the persisted member preview.
    for chunk <- Enum.chunk_every(ids, 1_000) do
      facts =
        Enum.map(chunk, fn id ->
          %{article_id: post.id, user_id: id, thread: :post, inserted_at: now, updated_at: now}
        end)

      Repo.insert_all(ArticleUpvote, facts)
    end

    Repo.update_all(
      from(i in PostReactionInfo,
        where: i.article_id == ^post.id,
        update: [
          set: [
            upvoted_user_ids: RoaringBitmap.merge(i.upvoted_user_ids, ^ids),
            upvotes_count: ^size
          ]
        ]
      ),
      []
    )
  end

  def cleanup_phase(community), do: drain(community)

  def report(phases) do
    data = Enum.flat_map(phases, & &1.samples)
    good = Enum.filter(data, &(&1.status == :ok))

    timings = fn rows ->
      Map.new(
        [
          :latency_ms,
          :arrival_latency_ms,
          :dispatch_delay_ms,
          :first_article_lock_sql_ms,
          :first_target_row_sql_ms,
          :target_row_to_commit_ms,
          :lock_wait_ms,
          :lock_to_commit_ms,
          :lock_to_result_ms,
          :lock_sql_ms,
          :feedback_sql_ms,
          :job_sql_ms,
          :checkout_ms
        ],
        fn key ->
          sorted = rows |> Enum.map(&Map.get(&1, key)) |> Enum.reject(&is_nil/1) |> Enum.sort()
          {key, Enum.at(sorted, max(0, ceil(length(sorted) * 0.95) - 1))}
        end
      )
    end

    aggregate = timings.(good)

    %{
      offered: length(data),
      successful: length(good),
      completed_in_window: Enum.sum(Enum.map(phases, & &1.completed_in_window)),
      pending_at_end: Enum.max(Enum.map(phases, & &1.pending)),
      preview_oldest_ms: Enum.max(Enum.map(phases, & &1.preview_oldest_ms)),
      preview_changes_per_batch: OutboxAcceptance.preview_counts(),
      late_dispatches: Enum.count(data, &(&1.dispatch_delay_ms >= 10)),
      lock_sample_counts:
        Enum.frequencies_by(Enum.filter(good, &Map.has_key?(&1, :lock_to_commit_ms)), & &1.type),
      errors: Enum.reject(data, &(&1.status == :ok)) |> Enum.frequencies_by(&inspect(&1.status)),
      p50_ms: median_latency(good),
      p95_ms: aggregate.latency_ms,
      arrival_p95_ms: aggregate.arrival_latency_ms,
      dispatch_delay_p95_ms: aggregate.dispatch_delay_ms,
      lock_to_commit_p95_ms: aggregate.lock_to_commit_ms,
      by_command_p95:
        good |> Enum.group_by(& &1.type) |> Map.new(fn {k, v} -> {k, timings.(v)} end),
      first_comments: good |> Enum.filter(& &1.first_comment) |> timings.(),
      repeat_comments:
        good |> Enum.filter(&(&1.type == :comment and not &1.first_comment)) |> timings.(),
      oldest_ms:
        phases |> Enum.map(& &1.oldest_ms) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end)
    }
  end

  # 将采到行锁等待的 PostgreSQL 会话对应到发起事务的应用角色。
  def observe_role([:oban, :job, :start], _, %{job: job}, _) do
    Process.put(:ticket_perf_worker, job.worker)
  end

  def observe_role([:oban, :job, _], _, _, _), do: Process.delete(:ticket_perf_worker)

  def observe_role(
        _,
        timings,
        %{result: {:ok, %Postgrex.Result{connection_id: pid}}, query: sql},
        table
      )
      when is_integer(pid) do
    role =
      if Process.get(:feedback_perf_sql), do: "command", else: Process.get(:ticket_perf_worker)

    if role do
      end_us = System.system_time(:microsecond)
      start_us = end_us - System.convert_time_unit(timings.query_time, :native, :microsecond)
      :ets.insert(table, {pid, start_us, end_us, role, String.downcase(sql) == "commit"})
    end
  end

  def observe_role(_, _, _, _), do: :ok

  def observe(_event, measurements, metadata, _) do
    if stats = Process.get(:feedback_perf_sql) do
      ms = System.convert_time_unit(measurements.query_time, :native, :microsecond) / 1000

      wait =
        System.convert_time_unit(measurements[:queue_time] || 0, :native, :microsecond) / 1000

      sql = metadata.query

      field =
        cond do
          String.contains?(sql, ["FOR UPDATE", "FOR SHARE", "pg_advisory_"]) -> :lock_sql_ms
          String.contains?(sql, "oban_jobs") -> :job_sql_ms
          String.contains?(sql, "ticket_feedback_") -> :feedback_sql_ms
          true -> nil
        end

      decode =
        System.convert_time_unit(measurements[:decode_time] || 0, :native, :microsecond) / 1000

      stats =
        stats
        |> Map.update!(:checkout_ms, &(&1 + wait))
        |> Map.update!(:all_sql_ms, &(&1 + ms))
        |> Map.update!(:decode_ms, &(&1 + decode))

      now = System.monotonic_time()

      if events = Process.get(:feedback_perf_trace) do
        # Keep the SQL template without bind values. End times and driver time
        # distinguish lock acquisition, SQL while holding it, and gaps between calls.
        event = %{
          sql: sql,
          end_us: System.convert_time_unit(now, :native, :microsecond),
          query_ms: ms,
          checkout_ms: wait,
          decode_ms: decode
        }

        Process.put(:feedback_perf_trace, [event | events])
      end

      acquired? = match?({:ok, _}, metadata.result)

      stats =
        case metadata.result do
          {:error, %Postgrex.Error{postgres: %{code: code}}} ->
            Map.put(stats, :database_error, %{code: code, source: metadata[:source], query_ms: ms})

          _ ->
            stats
        end

      stats =
        if acquired? and String.contains?(sql, "FOR UPDATE") and
             String.contains?(sql, ~s("cms"."articles")) do
          stats
          |> Map.put_new(:article_lock_at, now)
          |> Map.put_new(:first_article_lock_sql_ms, ms)
        else
          stats
        end

      stats =
        if acquired? and target_row_lock?(sql) do
          stats
          |> Map.put_new(:target_row_lock_at, now)
          |> Map.put_new(:first_target_row_sql_ms, ms)
          |> Map.put_new(:first_target_row_source, metadata[:source])
        else
          stats
        end

      stats =
        if String.upcase(sql) == "COMMIT" do
          stats
          |> committed_interval(:article_lock_at, :lock_to_commit_ms, now)
          |> committed_interval(:target_row_lock_at, :target_row_to_commit_ms, now)
        else
          stats
        end

      Process.put(
        :feedback_perf_sql,
        if(field, do: Map.update!(stats, field, &(&1 + ms)), else: stats)
      )
    end
  end

  # Timings cover statements taking the Article, ArticleStats or reaction row.
  # The SQL duration includes database work as well as any lock wait.
  defp target_row_lock?(sql) do
    target? =
      String.contains?(sql, [
        ~s("cms"."articles"),
        ~s("cms"."article_stats"),
        ~s("cms"."post_reaction_infos")
      ])

    target? and
      (String.contains?(sql, ["FOR UPDATE", "FOR NO KEY UPDATE"]) or
         String.starts_with?(sql, "UPDATE ") or
         (String.starts_with?(sql, ~s(INSERT INTO "cms"."post_reaction_infos")) and
            String.contains?(sql, "ON CONFLICT") and String.contains?(sql, "DO UPDATE")))
  end

  defp median_latency([]), do: nil

  defp median_latency(samples) do
    values = samples |> Enum.map(& &1.latency_ms) |> Enum.sort()
    middle = div(length(values), 2)
    lower = div(length(values) - 1, 2)
    (Enum.at(values, middle) + Enum.at(values, lower)) / 2
  end

  defp committed_interval(stats, key, metric, committed) do
    case Map.pop(stats, key) do
      {nil, stats} ->
        stats

      {acquired, stats} ->
        Map.put_new(
          stats,
          metric,
          System.convert_time_unit(committed - acquired, :native, :microsecond) / 1000
        )
    end
  end

  def observe_lock(event, %{duration: duration}, _, _) do
    if stats = Process.get(:feedback_perf_sql) do
      field = if List.last(event) == :wait, do: :lock_wait_ms, else: :lock_to_result_ms
      elapsed = System.convert_time_unit(duration, :native, :microsecond) / 1000
      Process.put(:feedback_perf_sql, Map.update(stats, field, elapsed, &max(&1, elapsed)))
    end
  end

  defp run_command(post, actor, index, seq, scheduled) do
    # Actors start with an existing vote. Mix the traffic while preserving
    # undo-before-upvote for each actor so every scheduled reaction changes a fact.
    cycle =
      case rem(index, 3) do
        0 -> [:undo, :upvote, :comment]
        1 -> [:undo, :comment, :upvote]
        2 -> [:comment, :undo, :upvote]
      end

    type = Enum.at(cycle, rem(seq, 3))

    if System.get_env("TICKET_FEEDBACK_TRACE") == "1", do: Process.put(:feedback_perf_trace, [])

    Process.put(:feedback_perf_sql, %{
      lock_sql_ms: 0.0,
      feedback_sql_ms: 0.0,
      job_sql_ms: 0.0,
      checkout_ms: 0.0,
      all_sql_ms: 0.0,
      decode_ms: 0.0
    })

    command_id = Ecto.UUID.generate()
    started_us = System.monotonic_time(:microsecond)
    started = div(started_us, 1_000)

    {us, result} =
      :timer.tc(fn ->
        CMS.Articles.MutationLock.observe_transaction(fn ->
          case type do
            :undo ->
              CMS.Interactions.undo_upvote(post, actor, command_id)

            :upvote ->
              CMS.Interactions.upvote(post, actor, command_id)

            :comment ->
              CMS.Comments.create_comment(
                :post,
                post,
                mock_comment("Capacity #{index} #{seq}"),
                actor,
                command_id
              )
          end
        end)
      end)

    finished_us = System.monotonic_time(:microsecond)
    finished = div(finished_us, 1_000)

    status =
      case result do
        {:ok, _} -> :ok
        {:error, reason} -> reason
      end

    stats = Process.delete(:feedback_perf_sql)

    stats =
      case Process.delete(:feedback_perf_trace) do
        nil -> stats
        events -> Map.put(stats, :sql_trace, Enum.reverse(events))
      end

    Map.merge(stats, %{
      type: type,
      command_id: command_id,
      reaction_changed: match?({:ok, %{reaction_outcome: :changed}}, result),
      actor_slot: index,
      sequence: seq,
      scheduled_at: scheduled,
      started_at: started,
      started_us: started_us,
      finished_us: finished_us,
      first_comment: type == :comment and seq < 3,
      latency_ms: us / 1000,
      arrival_latency_ms: finished - scheduled,
      dispatch_delay_ms: max(0, started - scheduled),
      finished_at: finished,
      status: status
    })
  end

  defp consume(c, deadline, peak) do
    row =
      Repo.one(
        from(ch in CMS.Tickets.Model.InteractionIntent,
          where: ch.community_id == ^c.id,
          order_by: ch.id,
          limit: 1,
          select:
            {ch.id, fragment("extract(epoch from clock_timestamp() - ?) * 1000", ch.inserted_at)}
        )
      )

    case row do
      nil ->
        receive do
          :writers_done -> peak
        after
          100 -> consume(c, deadline, peak)
        end

      {_id, age} ->
        if System.monotonic_time(:millisecond) > deadline + 60_000 do
          raise("Feedback queue remained dirty for over 60 seconds after load")
        end

        Process.sleep(100)
        consume(c, deadline, max(peak, round(Decimal.to_float(age))))
    end
  end
end

# Use actual Job insertion and Oban execution in a run-owned Postgres schema.
# Unrelated queues stay idle; operating on real checkout jobs
# would mix unrelated measurements and side effects into the workload.
job_schema = TicketFeedbackCapacity.JobSchema.schema_name()

Ecto.Migrator.up(
  Repo,
  TicketFeedbackCapacity.JobSchema.version(),
  TicketFeedbackCapacity.JobSchema,
  log: false
)

{:ok, _oban} =
  Oban.start_link(
    repo: Repo,
    prefix: job_schema,
    queues: [
      ticket_feedback: [limit: 3, paused: true],
      member_preview: 3,
      analysis_bench: 1,
      cms_outbox: 5,
      search: 5,
      cloudflare_purge: 2
    ],
    plugins: [],
    notifier: Oban.Notifiers.Isolated,
    stage_interval: 250
  )

OutboxAcceptance.start_worker()

{community, post, tickets, prefix} = TicketFeedbackCapacity.fixture(output, name)

queue =
  from(c in InteractionIntent,
    where: c.community_id == ^community.id,
    order_by: c.id,
    select: c.id
  )

{init_us, _} =
  :timer.tc(fn ->
    Enum.each(Repo.all(queue), fn id ->
      {:ok, _} = InteractionIntents.consume(community.id, id)
    end)
  end)

IO.puts("Initialization ms #{init_us / 1000}")
{:ok, board} = CMS.Tickets.board_feedback(community)
IO.inspect(Map.take(board.participation, [:state, :participants_count]), label: "Initial board")

unless board.tickets_count == 20 and board.participation.state == :ready do
  raise("Incorrect capacity fixture")
end

clients =
  Repo.all(
    from(u in GroupherServer.Accounts.Model.User,
      where: like(u.login, ^"#{prefix}%"),
      order_by: u.id,
      limit: 20
    )
  )

counter = fn ids ->
  key = {:capacity_query, make_ref()}
  Process.put(key, 0)
  obs = "ticket-feedback-capacity-#{System.unique_integer()}"

  :telemetry.attach(
    obs,
    [:groupher_server, :repo, :query],
    fn _, _, _, _ -> if Process.get(key), do: Process.put(key, Process.get(key) + 1) end,
    nil
  )

  {:ok, _} = CMS.Tickets.feedback_summaries(community, ids)
  :telemetry.detach(obs)
  Process.delete(key)
end

sql_counts = %{one: counter.(Enum.take(tickets, 1)), twenty: counter.(tickets)}
IO.inspect(sql_counts, label: "Card SQL count")

require GroupherServer.CMS.Model.Interaction.RoaringBitmap
alias CMS.Model.Interaction.RoaringBitmap
alias CMS.Tickets.Model.{FeedbackMember, Source}

actor_id = hd(clients).id

plans = [
  post_ticket_reverse: from(s in Source, where: s.post_id == ^post.id, select: s.ticket_id),
  actor_reason:
    from(r in CMS.Model.PostReactionInfo,
      where: r.article_id == ^post.id,
      select: RoaringBitmap.contains(r.upvoted_user_ids, ^actor_id)
    ),
  member_next_page:
    from(m in FeedbackMember,
      where: m.community_id == ^community.id and m.scope == "board" and m.user_ref > "a",
      order_by: m.user_ref,
      limit: 21,
      select: {m.user_ref, m.reasons}
    ),
  changed_actor:
    from(m in FeedbackMember,
      where:
        m.community_id == ^community.id and
          m.user_id == ^actor_id and like(m.scope, "post:%"),
      select: {m.scope, m.reasons}
    )
]

Enum.each(plans, fn {label, query} ->
  plan = Repo.explain(:all, query, analyze: true, buffers: true)
  File.write!(Path.join(output, "#{label}.txt"), plan)
end)

if System.get_env("TICKET_FEEDBACK_VERIFY_ONLY") != "1" do
  Application.put_env(:groupher_server, :env, :dev)

  # Load the pre-feature writers in this runner VM only, with the same prepared
  # data and command paths. Restore the tested BEAMs before measuring capture.
  historical_modules = [
    {CMS.Comments.Summary, "backend/api/lib/groupher_server/cms/comments/summary.ex"},
    {CMS.Interactions.Effects, "backend/api/lib/groupher_server/cms/interactions/effects.ex"}
  ]

  capture_only? = System.get_env("TICKET_FEEDBACK_CAPTURE_ONLY") == "1"
  full_only? = System.get_env("TICKET_FEEDBACK_FULL_ONLY") == "1" or capture_only?
  modules = if full_only?, do: [], else: historical_modules

  baseline_sha =
    if full_only? do
      nil
    else
      baseline_ref = System.get_env("TICKET_FEEDBACK_BASELINE", "a7de1b32c")
      {sha, 0} = System.cmd("git", ["rev-parse", "--verify", baseline_ref <> "^{commit}"])
      String.trim(sha)
    end

  originals = Enum.map(modules, fn {mod, _} -> :code.get_object_code(mod) end)
  Code.compiler_options(ignore_module_conflict: true)

  baseline_modules =
    Enum.map(modules, fn {mod, file} ->
      {source, 0} = System.cmd("git", ["show", "#{baseline_sha}:#{file}"])

      if String.contains?(source, ["FeedbackChanges", "InteractionIntents"]) do
        raise("Baseline already captures feedback")
      end

      [{^mod, bin}] = Code.compile_string(source, file)
      {mod, bin, String.to_charlist(file)}
    end)

  role_table =
    if System.get_env("TICKET_FEEDBACK_TRACE") == "1" do
      table = :ets.new(:ticket_perf_roles, [:bag, :public, write_concurrency: true])

      :telemetry.attach_many(
        "feedback-capacity-roles",
        [
          [:groupher_server, :repo, :query],
          [:oban, :job, :start],
          [:oban, :job, :stop],
          [:oban, :job, :exception]
        ],
        &TicketFeedbackCapacity.observe_role/4,
        table
      )

      table
    end

  :telemetry.attach(
    "feedback-capacity-sql",
    [:groupher_server, :repo, :query],
    &TicketFeedbackCapacity.observe/4,
    nil
  )

  :telemetry.attach(
    "feedback-capacity-preview",
    [:groupher, :cms, :member_preview, :requested],
    &TicketFeedbackCapacity.observe_request/4,
    nil
  )

  :telemetry.attach_many(
    "feedback-capacity-lock",
    Enum.map([:wait, :hold], &[:groupher, :cms, :articles, :mutation_lock, &1]),
    &TicketFeedbackCapacity.observe_lock/4,
    nil
  )

  identities =
    Repo.all(
      from(u in GroupherServer.Accounts.Model.User,
        where: like(u.login, ^"#{prefix}%"),
        order_by: u.id,
        select: u.id
      )
    )

  seconds = String.to_integer(System.get_env("TICKET_FEEDBACK_WINDOW_SECONDS", "60"))
  if seconds < 1, do: raise("The measurement window must be at least one second")
  hot_period = String.to_integer(System.get_env("TICKET_FEEDBACK_HOT_PERIOD_MS", "1000"))

  if hot_period < 1 or hot_period > seconds * 1_000 do
    raise("The hot workload needs at least one round")
  end

  low_seconds = String.to_integer(System.get_env("TICKET_FEEDBACK_LOW_SECONDS", "20"))
  if low_seconds < 1, do: raise("The low-contention window must be at least one second")

  scenarios = [
    %{name: :single, concurrency: 1, posts: 1, links: 1, period_ms: 200, seconds: low_seconds},
    %{
      name: :distributed,
      concurrency: 4,
      posts: 4,
      links: 1,
      period_ms: 400,
      seconds: low_seconds
    },
    %{name: :hot, concurrency: 20, posts: 1, links: 20, period_ms: hot_period, seconds: seconds}
  ]

  requested = System.get_env("TICKET_FEEDBACK_SCENARIOS", "single,distributed,hot")
  names = String.split(requested, ",", trim: true)
  selected = Enum.filter(scenarios, &(to_string(&1.name) in names))

  if selected == [] or length(selected) != length(names) do
    raise("Select known, distinct scenarios")
  end

  modes =
    cond do
      capture_only? -> [:capture_only]
      full_only? -> [:full]
      System.get_env("TICKET_FEEDBACK_REVERSE") == "1" -> [:full, :capture_only, :baseline]
      true -> [:baseline, :capture_only, :full]
    end

  trials =
    for scenario <- selected, mode <- modes do
      Oban.pause_queue(queue: :ticket_feedback)
      # Build with capture enabled and all worker writes stopped. Each phase has
      # the same seeded votes, zero comments and distinct, run-owned Posts.
      for {mod, bytes, file} <- originals do
        :code.purge(mod)
        {:module, ^mod} = :code.load_binary(mod, file, bytes)
      end

      voters = if scenario.name == :hot, do: identities, else: Enum.take(identities, 20)

      {fixture_community, posts} =
        TicketFeedbackCapacity.fixture_for_trial(voters, scenario.posts, scenario.links)

      # Setup drains source intents directly. Retire their now-empty wakeup
      # jobs before enabling consumption for the timed phase.
      Oban.drain_queue(queue: :ticket_feedback, with_scheduled: true)

      if mode == :baseline do
        for {mod, bytes, file} <- baseline_modules do
          :code.purge(mod)
          {:module, ^mod} = :code.load_binary(mod, file, bytes)
        end
      end

      TicketFeedbackCapacity.await_previews(posts)
      if mode == :full, do: Oban.resume_queue(queue: :ticket_feedback)

      trial =
        TicketFeedbackCapacity.measure(
          fixture_community,
          posts,
          Enum.take(clients, scenario.concurrency),
          scenario.seconds * 1_000,
          scenario.period_ms,
          mode
        )

      if mode == :capture_only and trial.pending == 0 do
        raise("Capture-only queue was consumed during measurement")
      end

      result = TicketFeedbackCapacity.report([trial])

      expected_changes =
        Enum.count(trial.samples, & &1.reaction_changed)

      measured_changes = result.preview_changes_per_batch |> Map.values() |> Enum.sum()

      unless measured_changes == expected_changes do
        raise "Only #{measured_changes}/#{expected_changes} committed reactions requested preview work"
      end

      samples =
        Enum.map(
          trial.samples,
          &Map.update!(&1, :status, fn
            :ok -> "ok"
            error -> inspect(error)
          end)
        )

      File.write!(
        Path.join(output, "#{scenario.name}-#{mode}-samples.json"),
        Jason.encode!(samples)
      )

      IO.inspect(result, label: "#{scenario.name}/#{mode}")
      TicketFeedbackCapacity.cleanup_phase(fixture_community)
      Oban.pause_queue(queue: :ticket_feedback)
      Oban.drain_queue(queue: :ticket_feedback, with_scheduled: true)

      {:ok, audit} =
        CMS.Tickets.FeedbackRebuild.run(fixture_community, [dry_run: true], fn _ -> :pass end)

      %{
        scenario: scenario,
        mode: mode,
        community: fixture_community.id,
        result: result,
        audit: audit,
        reactions: TicketFeedbackCapacity.verify_reactions(posts)
      }
    end

  if role_table do
    :telemetry.detach("feedback-capacity-roles")
    rows = role_table |> :ets.tab2list() |> Enum.map(&Tuple.to_list/1)
    File.write!(Path.join(output, "db-session-roles.json.gz"), :zlib.gzip(Jason.encode!(rows)))
    :ets.delete(role_table)
  end

  :telemetry.detach("feedback-capacity-sql")
  :telemetry.detach("feedback-capacity-lock")
  :telemetry.detach("feedback-capacity-preview")

  File.write!(
    Path.join(output, "capacity-controlled.json"),
    Jason.encode!(
      %{
        initialization_ms: init_us / 1000,
        baseline_sha: baseline_sha,
        harness_sha256: harness_sha256,
        runtime: %{
          architecture: List.to_string(:erlang.system_info(:system_architecture)),
          schedulers: System.schedulers_online(),
          elixir: System.version(),
          postgres:
            Repo.one!(
              from(s in "pg_settings",
                prefix: "pg_catalog",
                where: s.name == "server_version",
                select: s.setting
              )
            )
        },
        sql_queries: sql_counts,
        duration_per_window_s: seconds,
        windows: trials,
        worker: "Oban",
        job_schema: job_schema,
        clock: "monotonic milliseconds within each trial",
        article_lock_timing:
          "successful Article row-lock SQL return through first transaction commit",
        target_row_timing:
          "first successful target UPDATE or row lock through its transaction commit",
        accounts: 10000,
        tickets: 20
      },
      pretty: true
    )
  )

  for %{mode: :full, result: result, audit: audit} <- trials do
    unless result.successful == result.offered and audit.source_differences == 0 and
             audit.ticket_differences == 0 and audit.board_differences == 0 do
      raise "Full command or reconciliation failed; inspect capacity-controlled.json"
    end
  end
end

verification = TicketFeedbackCapacity.verify(community, post, output)
File.write!(Path.join(output, "verification.json"), Jason.encode!(verification, pretty: true))
IO.inspect(verification, label: "Link and final audit")
