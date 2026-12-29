defmodule GroupherServer.Jobs do
  @moduledoc """
  Public boundary for constructing and scheduling background work.

  Business Contexts enqueue stable job intents here. Jobs workers decode their
  payload and re-enter the owning Context through its root Facade.

      Context caller -> Jobs -> Oban job -> owning Context Facade
  """

  @doc """
  仅在普通事件有实际装配时注册补扫和隔离队列。

  ## Examples

      Jobs.event_hub_options(EventHub.registry!(), Application.fetch_env!(:groupher_server, Oban))
  """
  defdelegate event_hub_options(registry, options),
    to: GroupherServer.Jobs.EventHubWake,
    as: :options

  @doc """
  登记公共 EventHub 唤醒。恢复事务要求成功，普通来源提交后可尽力提示。

  ## Examples

      Jobs.event_hub_wake(operation_ref)
  """
  defdelegate event_hub_wake(operation_ref), to: GroupherServer.Jobs.Workflow

  @doc """
  唤醒独立互动消费角色。

  ## Examples

      Jobs.interaction_consume(:stats)
  """
  defdelegate interaction_consume(role), to: GroupherServer.Jobs.Workflow

  @doc """
  登记唯一的互动源事件批量唤醒。

  ## Examples

      Jobs.interaction_dispatch()
  """
  defdelegate interaction_dispatch(), to: GroupherServer.Jobs.Workflow

  @doc """
  在资料写入事务中登记一个公开用户摘要投影任务。

  ## Examples

      Jobs.refresh_profile_projection(user.id, :ticket_feedback)
  """
  defdelegate refresh_profile_projection(user_id, projection), to: GroupherServer.Jobs.Workflow

  @doc """
  在提交举报的事务中登记审核任务。

  ## Examples

      Jobs.report_threshold(42)
  """
  defdelegate report_threshold(report_id), to: GroupherServer.Jobs.Workflow

  @doc """
  Schedules reconciliation for a committed Ticket feedback change.

  ## Examples

      Jobs.ticket_feedback(42, 301)
  """
  defdelegate ticket_feedback(community_id, change_id), to: GroupherServer.Jobs.Workflow

  @doc """
  Enqueues one typed Accounts event.

  ## Examples

      Jobs.account_event(:follow, user_id, follower_id)
  """
  defdelegate account_event(type, user_id, from_user_id), to: GroupherServer.Jobs.Workflow

  @doc """
  Enqueues one typed contribution-cache rebuild.

  ## Examples

      Jobs.contribution_cache(community_id)
  """
  defdelegate contribution_cache(community_id), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates config_skip_enqueue?/0 to the Jobs workflow owner.

  ## Examples

      Jobs.config_skip_enqueue?()
  """
  defdelegate config_skip_enqueue?(), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates enqueue_best_effort/3 to the Jobs workflow owner.

  ## Examples

      Jobs.enqueue_best_effort(:optional_effect, 1, fn -> {:ok, :queued} end)
  """
  defdelegate enqueue_best_effort(arg1, arg2, arg3), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates public_cache_purge_job/1 to the Jobs workflow owner.

  ## Examples

      Jobs.public_cache_purge_job(Ecto.UUID.generate())
  """
  defdelegate public_cache_purge_job(arg1), to: GroupherServer.Jobs.Workflow

  @doc """
  使用原领域 Worker 登记必须可发现的唤醒。

  ## Examples

      Jobs.require_directed_delivery(Jobs.CMSOutboxAsset, event_id)
  """
  defdelegate require_directed_delivery(worker, event_id), to: GroupherServer.Jobs.Workflow

  @doc """
  核对原队列中尚可执行的任务。

  ## Examples

      Jobs.directed_registered?(Jobs.CMSArtimentReview, event_id)
  """
  defdelegate directed_registered?(worker, event_id), to: GroupherServer.Jobs.Workflow

  @doc """
  登记同一 Press 失效意图的不可跳过唤醒。

  ## Examples

      Jobs.require_press_invalidation(event_id)
  """
  defdelegate require_press_invalidation(event_id), to: GroupherServer.Jobs.Workflow

  @doc """
  检查当前 Press 意图的在途任务。

  ## Examples

      Jobs.press_invalidation_registered?(event_id)
  """
  defdelegate press_invalidation_registered?(event_id), to: GroupherServer.Jobs.Workflow

  @doc """
  在调用方事务中登记必须可发现的缓存失效任务。

  ## Examples

      Jobs.require_public_cache_purge(id)
  """
  defdelegate require_public_cache_purge(id), to: GroupherServer.Jobs.Workflow

  @doc """
  核对原失效身份的在途任务。

  ## Examples

      Jobs.public_cache_purge_registered?(id)
  """
  defdelegate public_cache_purge_registered?(id), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates public_cache_purge_new/1 to the Jobs workflow owner.

  ## Examples

      Jobs.public_cache_purge_new(%{invalidation_id: Ecto.UUID.generate()})
  """
  defdelegate public_cache_purge_new(arg1), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates public_cache_purge_new/2 to the Jobs workflow owner.

  ## Examples

      Jobs.public_cache_purge_new(%{invalidation_id: Ecto.UUID.generate()},
        queue: :cloudflare_purge
      )
  """
  defdelegate public_cache_purge_new(arg1, arg2), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates search_index/3 to the Jobs workflow owner.

  ## Examples

      Jobs.search_index(:upsert_article, :post, Ecto.UUID.generate())
  """
  defdelegate search_index(arg1, arg2, arg3), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates search_index_new/1 to the Jobs workflow owner.

  ## Examples

      Jobs.search_index_new(%{action: "upsert_article", thread: "post", ref: Ecto.UUID.generate()})
  """
  defdelegate search_index_new(arg1), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates search_index_new/2 to the Jobs workflow owner.

  ## Examples

      Jobs.search_index_new(%{action: "upsert_article"}, [queue: :search])
  """
  defdelegate search_index_new(arg1, arg2), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates snapshot_refresh/3 to the Jobs workflow owner.

  ## Examples

      Jobs.snapshot_refresh(:article, %{thread: :post, ids: [Ecto.UUID.generate()]}, [])
  """
  defdelegate snapshot_refresh(arg1, arg2, arg3), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates snapshot_refresh_new/1 to the Jobs workflow owner.

  ## Examples

      Jobs.snapshot_refresh_new(%{type: "article", version: 1, refs: %{}})
  """
  defdelegate snapshot_refresh_new(arg1), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates snapshot_refresh_new/2 to the Jobs workflow owner.

  ## Examples

      Jobs.snapshot_refresh_new(%{type: "article"}, [queue: :snapshot])
  """
  defdelegate snapshot_refresh_new(arg1, arg2), to: GroupherServer.Jobs.Workflow

  @doc """
  Delegates Jobs.CommunitySetup.new/1 through the Jobs Context boundary.

  ## Examples

      Jobs.community_setup_new(%{community_ref: "community_ref", application_ref: "application_ref", operation_ref: "operation_ref"})
  """
  defdelegate community_setup_new(arg1), to: GroupherServer.Jobs.CommunitySetup, as: :new

  @doc """
  Delegates Jobs.CommunitySetup.new/2 through the Jobs Context boundary.

  ## Examples

      Jobs.community_setup_new(%{community_ref: "community_ref"}, [queue: :community_setup])
  """
  defdelegate community_setup_new(arg1, arg2), to: GroupherServer.Jobs.CommunitySetup, as: :new

  @doc """
  Delegates Jobs.CreateCommunity.new/1 through the Jobs Context boundary.

  ## Examples

      Jobs.create_community_new(%{application_ref: "application_ref", operation_ref: "operation_ref"})
  """
  defdelegate create_community_new(arg1), to: GroupherServer.Jobs.CreateCommunity, as: :new

  @doc """
  Delegates Jobs.CreateCommunity.new/2 through the Jobs Context boundary.

  ## Examples

      Jobs.create_community_new(%{application_ref: "application_ref"}, [queue: :community_application])
  """
  defdelegate create_community_new(arg1, arg2), to: GroupherServer.Jobs.CreateCommunity, as: :new

  @doc """
  Builds a wakeup only for a supported Outbox recovery worker.

  ## Examples

      Jobs.outbox_new(GroupherServer.Jobs.CMSOutboxArticle, %{event_id: Ecto.UUID.generate()})
      #=> {:ok, %Ecto.Changeset{}}
  """
  defdelegate outbox_new(worker, args), to: GroupherServer.Jobs.Workflow
end
