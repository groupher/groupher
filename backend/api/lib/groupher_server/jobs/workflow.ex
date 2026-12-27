defmodule GroupherServer.Jobs.Workflow do
  @moduledoc """
  Application-facing facade for background jobs.

  Business modules should call this facade instead of `Oban.insert/2` directly.

  Business position:

      mutation transaction
        -> required named Jobs API
        -> Oban insert result participates in commit / rollback

      committed mutation or successful read
        -> enqueue_best_effort
        -> optional named Jobs API
        -> log safely on enqueue failure, preserve caller result
  """

  require Logger

  import Ecto.Query, only: [from: 2, lock: 2]

  alias GroupherServer.{Jobs, Repo}
  alias Helper.ORM.AdvisoryLock
  alias Jobs.Config

  @pending_search_states [:scheduled, :available]

  @type safe_resource_ref :: integer() | String.t() | atom() | nil

  @doc """
  登记有界普通工作补扫，返回入队结果供事务所有者检查。

  ## Examples

      Jobs.Workflow.event_hub_wake(operation_ref)
  """
  def event_hub_wake(operation_ref) do
    case Oban.whereis(Oban) do
      nil ->
        {:error, :wakeup_unavailable}

      _ ->
        Repo.transact_result(fn ->
          # Basic 的 try-lock 冲突可能没有持久任务。串行登记后仍须校验真实 ID。
          with {:ok, :acquired} <- AdvisoryLock.acquire!("event-hub:wake") do
            case Oban.insert(Jobs.EventHubWake.new(%{operation_ref: operation_ref})) do
              {:ok, %Oban.Job{id: nil}} -> {:error, :wakeup_in_progress}
              result -> result
            end
          end
        end)
    end
  end

  @doc """
  按固定队列唤醒互动消费者。

  ## Examples

      Jobs.Workflow.interaction_consume(:preview)
  """
  def interaction_consume(:stats) do
    Oban.insert(Jobs.InteractionConsume.new(%{role: "stats"}, queue: :interaction_stats))
  end

  def interaction_consume(:preview) do
    Oban.insert(Jobs.InteractionConsume.new(%{role: "preview"}, queue: :interaction_preview))
  end

  def interaction_consume(role)
      when role in [
             :analysis,
             :ticket,
             :achievement,
             :notification,
             :search,
             :cache,
             :ticket_repair,
             :retention
           ] do
    Oban.insert(
      Jobs.InteractionConsume.new(%{role: Atom.to_string(role)}, queue: :interaction_effects)
    )
  end

  @doc """
  登记互动源事件派发任务。

  ## Examples

      Jobs.Workflow.interaction_dispatch()
  """
  def interaction_dispatch, do: Oban.insert(Jobs.InteractionDispatch.new(%{}))

  @doc """
  按用户 ID 登记可独立重试的资料投影任务。

  ## Examples

      Jobs.Workflow.refresh_profile_projection(user.id, :ticket_feedback)
  """
  def refresh_profile_projection(user_id, projection)
      when is_integer(user_id) and projection == :ticket_feedback do
    args = %{user_id: user_id, projection: Atom.to_string(projection)}
    prefix = Application.fetch_env!(:groupher_server, Oban) |> Keyword.get(:prefix, "public")

    # Keep a pending job unclaimable until the caller commits the profile write.
    pending =
      Oban.Job.query(
        args: args,
        worker: Jobs.ProfileProjection,
        state: [:available, :scheduled, :retryable]
      )
      |> Ecto.Query.first()
      |> lock("FOR UPDATE")
      |> Repo.one(prefix: prefix)

    case pending do
      %Oban.Job{} = job -> {:ok, job}
      nil -> insert_profile_projection(args, prefix)
    end
  end

  defp insert_profile_projection(args, prefix) do
    job = Jobs.ProfileProjection.new(args)

    if Config.skip_enqueue?() do
      Repo.insert(job, prefix: prefix)
    else
      Oban.insert(job)
    end
  end

  @doc """
  在提交举报的事务中登记审核任务。

  ## Examples

      Jobs.report_threshold(42)
  """
  def report_threshold(report_id) when is_integer(report_id) do
    job = Jobs.ReportThreshold.new(%{report_id: report_id})

    if Config.skip_enqueue?() do
      prefix = Application.fetch_env!(:groupher_server, Oban) |> Keyword.get(:prefix, "public")
      GroupherServer.Repo.insert(job, prefix: prefix)
    else
      Oban.insert(job)
    end
  end

  @doc """
  Enqueues one typed Accounts event using only stable user ids.

  ## Examples

      Workflow.account_event(:follow, target_user_id, follower_id)
  """
  def account_event(type, target_user_id, actor_user_id) when type in [:follow, :undo_follow] do
    if Config.skip_enqueue?() do
      {:ok, :pass}
    else
      %{
        type: Atom.to_string(type),
        version: 1,
        user_id: target_user_id,
        from_user_id: actor_user_id
      }
      |> Jobs.AccountEvent.new()
      |> Oban.insert()
    end
  end

  @doc """
  Enqueues a typed Community contribution-cache rebuild.

  ## Examples

      Workflow.contribution_cache(community_id)
  """
  def contribution_cache(community_id) when is_integer(community_id) do
    if Config.skip_enqueue?() do
      {:ok, :pass}
    else
      %{type: "community_contribution_cache", version: 1, community_id: community_id}
      |> Jobs.ContributionCache.new()
      |> Oban.insert()
    end
  end

  @doc """
  Builds the Oban changeset for one PublicCache invalidation delivery.

  ## Examples

      Workflow.public_cache_purge_job(Ecto.UUID.generate())
  """
  @spec public_cache_purge_job(Ecto.UUID.t()) :: Ecto.Changeset.t()
  def public_cache_purge_job(invalidation_id) do
    Jobs.PublicCachePurge.new(%{invalidation_id: invalidation_id})
  end

  @doc """
  使用原领域 Worker 登记必须可发现的唤醒。

  ## Examples

      Jobs.Workflow.require_directed_delivery(Jobs.CMSOutboxAsset, event_id)
  """
  def require_directed_delivery(worker, event_id)
      when worker in [Jobs.CMSOutboxAsset, Jobs.CMSArtimentReview] do
    case Oban.whereis(Oban) do
      nil ->
        {:error, :wakeup_unavailable}

      _ ->
        with {:ok, changeset} <- outbox_new(worker, %{event_id: event_id}) do
          Oban.insert(changeset)
        end
    end
  end

  @doc """
  核对原队列中尚可执行的任务。

  ## Examples

      Jobs.Workflow.directed_registered?(Jobs.CMSArtimentReview, event_id)
  """
  def directed_registered?(worker, event_id)
      when worker in [Jobs.CMSOutboxAsset, Jobs.CMSArtimentReview] do
    queue = if worker == Jobs.CMSOutboxAsset, do: :cms_outbox, else: :cms_review

    Repo.exists?(
      Oban.Job.query(
        args: %{event_id: event_id},
        worker: worker,
        queue: queue,
        state: [:available, :scheduled, :retryable, :executing]
      )
    )
  end

  @doc """
  登记同一 Press 失效意图的不可跳过唤醒。

  ## Examples

      Jobs.Workflow.require_press_invalidation(event_id)
  """
  def require_press_invalidation(event_id) do
    case Oban.whereis(Oban) do
      nil -> {:error, :wakeup_unavailable}
      _ -> Oban.insert(Jobs.CMSOutboxPress.new(%{event_id: event_id}))
    end
  end

  @doc """
  检查当前 Press 意图的在途任务。

  ## Examples

      Jobs.Workflow.press_invalidation_registered?(event_id)
  """
  def press_invalidation_registered?(event_id) do
    Repo.exists?(
      Oban.Job.query(
        args: %{event_id: event_id},
        worker: Jobs.CMSOutboxPress,
        queue: :press,
        state: [:available, :scheduled, :retryable, :executing]
      )
    )
  end

  @doc """
  可靠交接必须登记真实任务，不能使用可跳过入队的路径。

  ## Examples

      Jobs.Workflow.require_public_cache_purge(id)
  """
  def require_public_cache_purge(id) do
    case Oban.whereis(Oban) do
      nil -> {:error, :wakeup_unavailable}
      _ -> Oban.insert(public_cache_purge_job(id))
    end
  end

  @doc """
  仅承认原 Worker、队列和失效身份的在途任务。

  ## Examples

      Jobs.Workflow.public_cache_purge_registered?(id)
  """
  def public_cache_purge_registered?(id) do
    query =
      Oban.Job.query(
        args: %{invalidation_id: id},
        worker: Jobs.PublicCachePurge,
        queue: :cloudflare_purge,
        state: [:available, :scheduled, :retryable, :executing]
      )

    Repo.exists?(query)
  end

  @doc """
  Enqueues an optional job without allowing enqueue failure to fail the
  completed business operation.

  The log contains only the finite job name, a caller-supplied safe resource
  reference, and a stable failure type. The callback result or exception is
  never inspected into logs.

  ## Examples

      Jobs.enqueue_best_effort(:optional_effect, comment.id, fn ->
        {:ok, :queued}
      end)

      #=> {:ok, :pass}
  """
  @spec enqueue_best_effort(atom(), safe_resource_ref(), (-> term())) :: {:ok, :pass}
  def enqueue_best_effort(job_name, resource_ref, enqueue)
      when is_atom(job_name) and
             (is_integer(resource_ref) or is_binary(resource_ref) or is_atom(resource_ref) or
                is_nil(resource_ref)) and is_function(enqueue, 0) do
    case enqueue.() do
      {:ok, _job} ->
        {:ok, :pass}

      {:error, _reason} ->
        log_best_effort_failure(job_name, resource_ref, :error_result)

      _other ->
        log_best_effort_failure(job_name, resource_ref, :unexpected_result)
    end
  rescue
    _exception ->
      log_best_effort_failure(job_name, resource_ref, :exception)
  catch
    :throw, _reason ->
      log_best_effort_failure(job_name, resource_ref, :throw)

    :exit, _reason ->
      log_best_effort_failure(job_name, resource_ref, :exit)
  end

  @doc """
  Enqueues an artiment search-index update unless job insertion is disabled.

  ## Examples

      Jobs.search_index(:updated, :post, article_ref)
  """
  @spec search_index(atom(), atom(), term()) :: {:ok, Oban.Job.t() | :pass} | {:error, term()}
  def search_index(action, thread, ref) when is_atom(action) and is_atom(thread) do
    case GroupherServer.Search.legacy_intent(fn -> enqueue_search(action, thread, ref) end) do
      {:ok, :suppressed} -> {:ok, :pass}
      result -> result
    end
  end

  defp enqueue_search(action, thread, ref) do
    if Config.skip_enqueue?() do
      {:ok, :pass}
    else
      args = %{action: Atom.to_string(action), thread: Atom.to_string(thread), ref: ref}

      case args |> Jobs.SearchIndex.new(search_index_options(action, thread)) |> Oban.insert() do
        {:ok, %Oban.Job{id: nil, conflict?: true}}
        when action == :sync_article_metrics and thread == :post ->
          confirm_pending_search_job(args)

        result ->
          result
      end
    end
  end

  defp search_index_options(:sync_article_metrics, :post) do
    [schedule_in: 60, unique: [period: :infinity, states: @pending_search_states]]
  end

  defp search_index_options(_action, _thread), do: []

  defp confirm_pending_search_job(args) do
    # The Basic engine may report a lock conflict before the winning insert commits.
    query =
      Oban.Job.query(
        args: args,
        queue: Config.queue(:search_index),
        state: @pending_search_states,
        worker: Jobs.SearchIndex
      )

    case Repo.one(Ecto.Query.first(query), prefix: Oban.config().prefix) do
      %Oban.Job{} = job -> {:ok, %{job | conflict?: true}}
      nil -> {:error, :search_metrics_enqueue_in_progress}
    end
  end

  @doc """
  Checks whether an earlier unfinished Post metrics job can still publish.

  ## Examples

      Workflow.older_post_search_metrics_job(job_id, worker, article_id, prefix)
  """
  @spec older_post_search_metrics_job(integer(), String.t(), String.t(), String.t() | false) ::
          {:ok, boolean()}
  def older_post_search_metrics_job(id, worker, article_id, prefix) do
    older_jobs =
      from(job in Oban.Job,
        where:
          job.id < ^id and job.worker == ^worker and
            job.state in ["scheduled", "available", "executing", "retryable"] and
            job.args["action"] == "sync_article_metrics" and job.args["thread"] == "post" and
            job.args["ref"] == ^article_id
      )

    {:ok, Repo.exists?(older_jobs, prefix: prefix)}
  end

  @doc """
  Enqueues a snapshot refresh for the supplied resource type and references.

  ## Examples

      Jobs.snapshot_refresh(:article, %{thread: :post, ids: [article_ref]}, [])
  """
  @spec snapshot_refresh(atom(), term(), keyword()) ::
          {:ok, Oban.Job.t() | :pass} | {:error, term()}
  def snapshot_refresh(type, refs, opts) when is_atom(type) and is_list(opts) do
    if Config.skip_enqueue?() do
      {:ok, :pass}
    else
      %{
        type: Atom.to_string(type),
        version: 1,
        refs: snapshot_refs(type, refs),
        opts: Map.new(opts)
      }
      |> Jobs.SnapshotRefresh.new()
      |> Oban.insert()
    end
  end

  @doc """
  Schedules one committed feedback intent for coalesced source reconciliation.

  ## Examples

      Jobs.Workflow.ticket_feedback(42, 301)
  """
  def ticket_feedback(community_id, change_id) do
    if Config.skip_enqueue?() do
      {:ok, :pass}
    else
      %{community_id: community_id, change_id: change_id}
      |> Jobs.TicketFeedback.new(
        scheduled_at: DateTime.add(DateTime.utc_now(), 250, :millisecond)
      )
      |> Oban.insert()
    end
  end

  defp snapshot_refs(:user, ids) when is_list(ids), do: ids

  defp snapshot_refs(type, %{thread: thread, ids: ids}) when type in [:article, :comment] do
    %{thread: Atom.to_string(thread), ids: ids}
  end

  defp log_best_effort_failure(job_name, resource_ref, failure_type) do
    Logger.warning(
      "optional job enqueue failed job=#{job_name} resource_ref=#{resource_ref || "none"} failure=#{failure_type}"
    )

    {:ok, :pass}
  end

  @doc """
  Delegates GroupherServer.Jobs.Config.skip_enqueue?/0 through the Jobs Context boundary.

  ## Examples

      Workflow.config_skip_enqueue?()
  """
  defdelegate config_skip_enqueue?(), to: GroupherServer.Jobs.Config, as: :skip_enqueue?

  @doc """
  Delegates GroupherServer.Jobs.PublicCachePurge.new/1 through the Jobs Context boundary.

  ## Examples

      Workflow.public_cache_purge_new(%{invalidation_id: Ecto.UUID.generate()})
  """
  defdelegate public_cache_purge_new(arg1), to: GroupherServer.Jobs.PublicCachePurge, as: :new

  @doc """
  Delegates GroupherServer.Jobs.PublicCachePurge.new/2 through the Jobs Context boundary.

  ## Examples

      Workflow.public_cache_purge_new(%{invalidation_id: Ecto.UUID.generate()},
        queue: :cloudflare_purge
      )
  """
  defdelegate public_cache_purge_new(arg1, arg2),
    to: GroupherServer.Jobs.PublicCachePurge,
    as: :new

  @doc """
  Delegates GroupherServer.Jobs.SearchIndex.new/1 through the Jobs Context boundary.

  ## Examples

      Workflow.search_index_new(%{action: "upsert_article", thread: "post", ref: Ecto.UUID.generate()})
  """
  defdelegate search_index_new(arg1), to: GroupherServer.Jobs.SearchIndex, as: :new

  @doc """
  Delegates GroupherServer.Jobs.SearchIndex.new/2 through the Jobs Context boundary.

  ## Examples

      Workflow.search_index_new(%{action: "upsert_article"}, [queue: :search])
  """
  defdelegate search_index_new(arg1, arg2), to: GroupherServer.Jobs.SearchIndex, as: :new

  @doc """
  Delegates GroupherServer.Jobs.SnapshotRefresh.new/1 through the Jobs Context boundary.

  ## Examples

      Workflow.snapshot_refresh_new(%{type: "article", version: 1, refs: %{}})
  """
  defdelegate snapshot_refresh_new(arg1), to: GroupherServer.Jobs.SnapshotRefresh, as: :new

  @doc """
  Delegates GroupherServer.Jobs.SnapshotRefresh.new/2 through the Jobs Context boundary.

  ## Examples

      Workflow.snapshot_refresh_new(%{type: "article"}, [queue: :snapshot])
  """
  defdelegate snapshot_refresh_new(arg1, arg2), to: GroupherServer.Jobs.SnapshotRefresh, as: :new

  @doc """
  Builds a wakeup only for a supported Outbox recovery worker.

  ## Examples

      Jobs.outbox_new(GroupherServer.Jobs.CMSOutboxArticle, %{event_id: Ecto.UUID.generate()})
      #=> {:ok, %Ecto.Changeset{}}
  """
  def outbox_new(worker, args) do
    case worker do
      GroupherServer.Jobs.CMSArtimentReview ->
        {:ok, GroupherServer.Jobs.CMSArtimentReview.new(args)}

      GroupherServer.Jobs.CMSMentionNotifier ->
        {:ok, GroupherServer.Jobs.CMSMentionNotifier.new(args)}

      GroupherServer.Jobs.CMSOutboxAdminRequest ->
        {:ok, GroupherServer.Jobs.CMSOutboxAdminRequest.new(args)}

      GroupherServer.Jobs.CMSOutboxArticle ->
        {:ok, GroupherServer.Jobs.CMSOutboxArticle.new(args)}

      GroupherServer.Jobs.CMSOutboxArticleCoAuthor ->
        {:ok, GroupherServer.Jobs.CMSOutboxArticleCoAuthor.new(args)}

      GroupherServer.Jobs.CMSOutboxAsset ->
        {:ok, GroupherServer.Jobs.CMSOutboxAsset.new(args)}

      GroupherServer.Jobs.CMSOutboxCDN ->
        {:ok, GroupherServer.Jobs.CMSOutboxCDN.new(args)}

      GroupherServer.Jobs.CMSOutboxComment ->
        {:ok, GroupherServer.Jobs.CMSOutboxComment.new(args)}

      GroupherServer.Jobs.CMSOutboxCommunity ->
        {:ok, GroupherServer.Jobs.CMSOutboxCommunity.new(args)}

      GroupherServer.Jobs.CMSOutboxDocs ->
        {:ok, GroupherServer.Jobs.CMSOutboxDocs.new(args)}

      GroupherServer.Jobs.CMSOutboxPress ->
        {:ok, GroupherServer.Jobs.CMSOutboxPress.new(args)}

      GroupherServer.Jobs.CMSOutboxSearch ->
        {:ok, GroupherServer.Jobs.CMSOutboxSearch.new(args)}

      GroupherServer.Jobs.CMSOutboxTicket ->
        {:ok, GroupherServer.Jobs.CMSOutboxTicket.new(args)}

      _ ->
        {:error, :outbox_worker_invalid}
    end
  end
end
