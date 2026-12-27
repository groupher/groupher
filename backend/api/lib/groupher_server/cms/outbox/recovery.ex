defmodule GroupherServer.CMS.Outbox.Recovery do
  @moduledoc """
  Requeues one dead Outbox event under a failure-generation fence.

  Event reset, the one-per-generation retry record, and the Oban wakeup share a
  database transaction. Domain owners perform authorization and freshness
  checks before calling this primitive.

      authorized recovery request -> lock dead event generation
        -> reset + retry fact + Oban wakeup -> commit once
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Outbox.{Event, Retry, WorkerRegistry}

  @active_job_states ["available", "scheduled", "retryable", "executing"]

  @doc "锁内核对定向失败的原对象及调度状态。只返回稳定身份、代次和处置状态。"
  def directed_state(owner, event_id, principal) when owner in [:asset, :review, :press] do
    with {:ok, _} <- CMS.Outbox.DirectedAuthority.authorize(owner, :inspect, principal),
         {:ok, ^event_id} <- Ecto.UUID.cast(event_id),
         {:ok, event} <- lock_event(event_id),
         {:ok, _} <- CMS.Outbox.DirectedAuthority.authorize(owner, :inspect, principal),
         true <- directed_owner?(event, owner),
         {:ok, :pass} <- CMS.Outbox.validate_event_contract(event) do
      {:ok, %{id: event.id, generation: event.failure_generation, status: disposition(event)}}
    else
      {:error, :unauthorized} = error -> error
      _ -> {:error, :invalid_intent}
    end
  end

  def directed_state(_, _, _), do: {:error, :invalid_intent}

  defp directed_owner?(
         %Event{event: "asset.provider_delete", data: %{"directed" => "v1"}},
         :asset
       ) do
    true
  end

  defp directed_owner?(
         %Event{event: "cms.artiment_review", data: %{"directed" => "v1"}},
         :review
       ) do
    true
  end

  defp directed_owner?(%Event{event: "press.config_invalidation"}, :press), do: true
  defp directed_owner?(_, _), do: false

  defp disposition(%Event{status: :failed, last_error_code: code})
       when code in ["external_unknown", "press_outcome_unknown", "press_target_changed"] do
    :frozen
  end

  defp disposition(
         %Event{status: :failed, locked_by: nil, failure_generation: generation} = event
       )
       when generation > 0 do
    with true <- known_failure?(event),
         {:ok, :pass} <- validate_effect(event, event.operation_ref, %{initiator_type: "user"}),
         {:ok, :pass} <- ensure_no_active_job(event),
         {:ok, :new} <- existing_receipt(event) do
      :recoverable
    else
      _ -> :blocked
    end
  end

  defp disposition(%Event{status: :failed}), do: :blocked
  defp disposition(%Event{status: status}), do: status

  defp known_failure?(%Event{event: "asset.provider_delete", last_error_code: code}) do
    code in ["5605", "5610", "4023"]
  end

  defp known_failure?(%Event{event: "cms.artiment_review", last_error_code: "7503"}), do: true

  defp known_failure?(%Event{
         event: "press.config_invalidation",
         last_error_code: "press_invalidation_auth_failed"
       }) do
    true
  end

  defp known_failure?(_), do: false

  @doc "仅对可证明未送达的原代次执行受控重投。支持同一管理请求的幂等重放。"
  def retry_directed(
        %{owner: owner, event_id: id, generation: generation, operation_ref: ref, reason: reason},
        principal
      )
      when owner in [:asset, :review, :press] and is_integer(generation) and generation > 0 and
             reason in [:configuration_restored, :credentials_restored, :media_restored] do
    Repo.transact_result(fn ->
      with {:ok, actor_id} <- CMS.Outbox.DirectedAuthority.authorize(owner, :retry, principal),
           {:ok, ^id} <- Ecto.UUID.cast(id),
           {:ok, ^ref} <- Ecto.UUID.cast(ref),
           {:ok, event} <- lock_event(id),
           {:ok, ^actor_id} <- CMS.Outbox.DirectedAuthority.authorize(owner, :retry, principal),
           true <- directed_owner?(event, owner),
           {:ok, :pass} <- CMS.Outbox.validate_event_contract(event),
           {:ok, ^event} <- validate_generation(event, generation) do
        retry = %{initiator_type: "user", actor_id: actor_id, reason: Atom.to_string(reason)}
        retry_directed_locked(event, ref, retry)
      else
        false -> {:error, :invalid_intent}
        :error -> {:error, :invalid_outbox_recovery_request}
        error -> error
      end
    end)
  end

  def retry_directed(_, _), do: {:error, :invalid_outbox_recovery_request}

  defp retry_directed_locked(event, ref, initiator) do
    case Repo.get_by(Retry, event_id: event.id, failure_generation: event.failure_generation) do
      %Retry{retry_operation_ref: ^ref, actor_id: actor, reason: reason}
      when actor == initiator.actor_id and reason == initiator.reason ->
        {:ok, %{outcome: :already_retried, id: event.id, generation: event.failure_generation}}

      %Retry{} ->
        {:error, :recovery_conflict}

      nil ->
        with :recoverable <- disposition(event),
             {:ok, worker} <- WorkerRegistry.worker_for(event.worker),
             {:ok, %{outcome: :requeued}} <-
               requeue(event.id, event.failure_generation, ref, worker, initiator) do
          {:ok, %{outcome: :requeued, id: event.id, generation: event.failure_generation}}
        else
          {:error, _} = error -> error
          _ -> {:error, :directed_recovery_blocked}
        end
    end
  end

  @doc "Atomically resets and wakes a dead event once for its expected generation."
  def requeue(event_id, expected_generation, operation_ref, worker, initiator)
      when is_binary(event_id) and is_integer(expected_generation) and expected_generation > 0 and
             is_binary(operation_ref) and is_atom(worker) and is_map(initiator) do
    if Jobs.config_skip_enqueue?() do
      {:ok, %{outcome: :skipped, reason: :enqueue_disabled}}
    else
      Repo.transact_result(fn ->
        with {:ok, event} <- lock_event(event_id),
             {:ok, event} <- validate_generation(event, expected_generation),
             {:ok, :pass} <- CMS.Outbox.validate_event_contract(event),
             {:ok, :pass} <- validate_worker(event, worker),
             {:ok, :pass} <- validate_effect(event, operation_ref, initiator) do
          case {event.status, existing_receipt(event)} do
            {_status, {:ok, :existing}} ->
              {:ok, %{outcome: :already_retried, event: event}}

            {:failed, {:ok, :new}} ->
              with {:ok, :pass} <- require_dead(event),
                   {:ok, :pass} <- validate_reset_eligibility(event, initiator),
                   {:ok, :pass} <- ensure_no_active_job(event) do
                recover_current(event, operation_ref, worker, initiator)
              end

            {:running, _} ->
              {:error, :outbox_recovery_job_busy}

            {_status, _receipt} ->
              {:error, :outbox_effect_not_dead}
          end
        end
      end)
    end
  end

  def requeue(_event_id, _expected_generation, _operation_ref, _worker, _initiator) do
    {:error, :invalid_outbox_recovery_request}
  end

  defp recover_current(event, operation_ref, worker, initiator) do
    case CMS.Articles.Effects.recovery_status(event) do
      {:ok, %{outcome: :superseded} = diagnosis} ->
        {:ok, diagnosis}

      {:ok, %{outcome: :pending}} ->
        with {:ok, :pass} <- validate_current_target(event),
             {:ok, updated} <- reset_event(event),
             {:ok, _retry} <- record_retry(event, operation_ref, initiator),
             {:ok, _job} <- insert_job(worker, event.id) do
          {:ok, %{outcome: :requeued, event: updated}}
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp validate_current_target(%Event{event: "article.projections"} = event) do
    with {:ok, _} <- CMS.Articles.Effects.projection_context(event), do: {:ok, :pass}
  end

  defp validate_current_target(%Event{event: "article.search_sync"} = event) do
    with {:ok, _} <- CMS.Articles.Effects.search_context(event), do: {:ok, :pass}
  end

  defp validate_current_target(%Event{event: "comment.post_created"} = event) do
    CMS.Comments.PostCreated.validate_event(event)
  end

  defp validate_current_target(%Event{event: "comment.deleted"} = event) do
    with {:ok, _} <- CMS.Comments.Effects.delivery_context(event), do: {:ok, :pass}
  end

  defp validate_current_target(%Event{event: "community.analysis_provision"} = event) do
    with {:ok, _} <- CMS.Communities.Effects.analysis_target(event), do: {:ok, :pass}
  end

  defp validate_current_target(_event), do: {:ok, :pass}

  defp lock_event(event_id) do
    case Repo.one(from(event in Event, where: event.id == ^event_id, lock: "FOR UPDATE")) do
      %Event{} = event -> {:ok, event}
      nil -> {:error, :outbox_event_not_found}
    end
  end

  defp validate_generation(%Event{failure_generation: generation}, expected)
       when generation != expected do
    {:error, :outbox_recovery_stale_generation}
  end

  defp validate_generation(%Event{} = event, _expected), do: {:ok, event}

  defp require_dead(%Event{status: :failed}), do: {:ok, :pass}

  defp validate_worker(event, worker) do
    case WorkerRegistry.name_for(worker) do
      {:ok, name} when name == event.worker -> {:ok, :pass}
      _ -> {:error, :outbox_worker_invalid}
    end
  end

  defp validate_effect(
         %Event{last_error_code: "external_unknown", data: %{"directed" => "v1"}},
         _,
         _
       ) do
    {:error, :external_outcome_frozen}
  end

  defp validate_effect(%Event{event: type} = event, operation_ref, initiator)
       when type in ["asset.provider_delete", "asset.application_upload_provider_delete"] do
    case CMS.Assets.Deletion.provider_delete_target(event) do
      {:ok, target} -> validate_recovery_owner(target, event, operation_ref, initiator)
      {:error, _reason} = error -> error
    end
  end

  defp validate_effect(%Event{event: "cms.artiment_review"} = event, _operation_ref, _initiator) do
    CMS.Review.Requests.validate_recovery_event(event)
  end

  defp validate_effect(%Event{event: "press.config_invalidation", last_error_code: code}, _, _)
       when code in ["press_outcome_unknown", "press_target_changed"] do
    {:error, :press_recovery_frozen}
  end

  defp validate_effect(%Event{event: "press.config_invalidation"} = event, _, _) do
    CMS.Press.Effects.validate_recovery_event(event)
  end

  defp validate_effect(_event, _operation_ref, _initiator), do: {:ok, :pass}

  defp validate_recovery_owner(target, _event, operation_ref, %{
         initiator_type: "owner",
         owner_ref: "provider-reconciliation:" <> workflow_ref,
         reason_code: "provider_delete_retry",
         lease_owner: lease_owner
       }) do
    CMS.Assets.ProviderReconciliation.validate_recovery_lease(
      target,
      operation_ref,
      workflow_ref,
      lease_owner
    )
  end

  defp validate_recovery_owner(_target, _event, _operation_ref, %{initiator_type: "owner"}) do
    {:error, :provider_delete_recovery_lease_invalid}
  end

  defp validate_recovery_owner(_target, _event, _operation_ref, _initiator), do: {:ok, :pass}

  # A competing recovery may already have cleared last_error_code. Only a new
  # reset needs failure classification; the one-per-generation fact proves a replay.
  defp validate_reset_eligibility(%Event{event: type, last_error_code: code}, %{
         initiator_type: "owner"
       })
       when type in ["asset.provider_delete", "asset.application_upload_provider_delete"] and
              code != "5603" do
    {:error, :provider_delete_event_not_recoverable}
  end

  defp validate_reset_eligibility(_event, _initiator), do: {:ok, :pass}

  defp existing_receipt(event) do
    case Repo.get_by(Retry,
           event_id: event.id,
           failure_generation: event.failure_generation
         ) do
      %Retry{} -> {:ok, :existing}
      nil -> {:ok, :new}
    end
  end

  defp ensure_no_active_job(event) do
    worker_name = event.worker

    if Repo.exists?(
         from(job in Oban.Job,
           where:
             job.worker == ^worker_name and job.args["event_id"] == ^event.id and
               job.state in ^@active_job_states
         )
       ) do
      {:error, :outbox_recovery_job_busy}
    else
      {:ok, :pass}
    end
  end

  defp reset_event(event) do
    event
    |> Event.changeset(%{
      status: :waiting,
      attempts: 0,
      available_at: DateTime.utc_now(:second),
      locked_at: nil,
      locked_by: nil,
      completed_at: nil,
      last_error_code: nil,
      last_error_at: nil
    })
    |> Repo.update()
  end

  defp record_retry(event, retry_operation_ref, initiator) do
    attrs =
      Map.merge(initiator, %{
        event_id: event.id,
        failure_generation: event.failure_generation,
        failed_error_code: event.last_error_code || "outbox_failed",
        failed_error_at: event.last_error_at || DateTime.utc_now(:second),
        original_operation_ref: event.operation_ref,
        retry_operation_ref: retry_operation_ref,
        occurred_at: DateTime.utc_now(:second)
      })

    %Retry{}
    |> Retry.changeset(attrs)
    |> Repo.insert()
  end

  defp insert_job(worker, event_id) do
    with {:ok, changeset} <- Jobs.outbox_new(worker, %{event_id: event_id}) do
      Oban.insert(changeset)
    end
  end
end
