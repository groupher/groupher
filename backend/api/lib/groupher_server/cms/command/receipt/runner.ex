defmodule GroupherServer.CMS.Command.Receipt.Runner do
  @moduledoc """
  Executes one CMS command inside the shared claim, execute, finalize transaction.

      user command
        -> claim or recover
        -> domain callback
        -> finalize
        -> commit or rollback

  Gate, Lifecycle and domain writes remain inside the callback supplied by the
  owning CMS context.
  """

  require Logger
  require GroupherServer.CMS.ErrorCat

  alias GroupherServer.CMS
  alias GroupherServer.{Accounts, CMS, EventHub, Jobs, Repo}
  alias Helper.T
  alias Helper.ORM.TransactionSettings
  alias CMS.{ErrorCat, Command, Command.IntentCodec}
  alias CMS.Command.Confirmation, as: ConfirmationCodec

  alias Accounts.Model.User
  alias CMS.Command.Receipt.{Key, Store}
  # Claim conflict resolution must not wait forever on a transaction that is
  # still holding the unique-key row or an article mutation lock. The lock
  # budget is deliberately shorter than the enclosing transaction budget so a
  # caller can retry or reconcile from the receipt instead of hanging.
  @database_lock_timeout_ms 4_000
  @database_transaction_timeout_ms 30_000
  @confirmation_max_bytes Application.compile_env(
                            :groupher_server,
                            :command_confirmation_max_bytes,
                            64 * 1024
                          )

  @doc false
  @spec execute(
          User.t(),
          Ecto.UUID.t() | nil,
          String.t(),
          String.t(),
          String.t() | pos_integer(),
          term(),
          (Ecto.UUID.t() -> Command.action_result(term())),
          module()
        ) :: T.result(term(), term())
  def execute(
        %User{},
        nil,
        _command,
        _resource_type,
        _resource_id,
        _data,
        _execute,
        _result
      ) do
    {:error, ErrorCat.command_id_required()}
  end

  def execute(
        %User{id: user_id},
        command_id,
        command,
        resource_type,
        resource_id,
        data,
        execute,
        confirmation
      )
      when is_binary(command_id) do
    with {:ok, command_id} <- Key.validate(command_id),
         {:ok, intent_params} <- IntentCodec.encode_tag(command, data) do
      validate_callbacks!(execute, confirmation)

      execute_command(
        Integer.to_string(user_id),
        command_id,
        command,
        resource_type,
        resource_id,
        intent_params,
        execute,
        confirmation
      )
    end
  end

  def execute(
        %User{},
        _command_id,
        _command,
        _resource_type,
        _resource_id,
        _data,
        _execute,
        _result
      ) do
    {:error, ErrorCat.command_id_invalid()}
  end

  defp execute_command(
         initiator_key,
         command_id,
         command,
         resource_type,
         resource_id,
         data,
         execute,
         confirmation
       )
       when is_binary(initiator_key) and is_binary(command_id) and
              is_function(execute, 1) and is_atom(confirmation) do
    started = System.monotonic_time(:millisecond)

    try do
      case execute_receipt_transaction(
             fn ->
               TransactionSettings.configure!(
                 @database_lock_timeout_ms,
                 @database_lock_timeout_ms
               )

               case Store.claim(
                      initiator_key,
                      command_id,
                      command,
                      resource_type,
                      resource_id,
                      data
                    ) do
                 {:ok, :recovery, receipt} ->
                   {state, result} = resolve_confirmation(receipt, confirmation)

                   CMS.Logs.CommandEvents.record(
                     initiator_key,
                     command_id,
                     receipt.operation_ref,
                     "recovered",
                     nil,
                     System.monotonic_time(:millisecond) - started
                   )

                   {state, result}

                 {:ok, :new, receipt} ->
                   TransactionSettings.statement_timeout!(@database_transaction_timeout_ms)

                   case Ecto.UUID.cast(receipt.operation_ref) do
                     {:ok, operation_ref} ->
                       {state, result} =
                         execute_and_finalize(receipt, execute, confirmation, operation_ref)

                       CMS.Logs.CommandEvents.record(
                         initiator_key,
                         command_id,
                         operation_ref,
                         "committed",
                         nil,
                         System.monotonic_time(:millisecond) - started
                       )

                       {state, result, operation_ref}

                     :error ->
                       Repo.rollback(ErrorCat.command_result_unavailable())
                   end

                 {:error, reason} ->
                   Repo.rollback(reason)
               end
             end,
             wake: wake_ticket?(command)
           ) do
        {:ok, {:executed, result, operation_ref}} ->
          GroupherServer.CommandPipeline.Outcome.record(:committed)
          wake_notices(command, operation_ref)
          {:ok, result}

        {:ok, {:recovered, result}} ->
          GroupherServer.CommandPipeline.Outcome.record(:committed)
          {:ok, result}

        {:error, reason} ->
          outcome = if failure_outcome(reason) == "unknown", do: :unknown, else: :failed
          GroupherServer.CommandPipeline.Outcome.record(outcome)

          CMS.Logs.CommandEvents.record(
            initiator_key,
            command_id,
            nil,
            failure_outcome(reason),
            reason,
            System.monotonic_time(:millisecond) - started
          )

          {:error, reason}
      end
    rescue
      exception ->
        CMS.Logs.CommandEvents.record(
          initiator_key,
          command_id,
          nil,
          "rolled_back",
          nil,
          System.monotonic_time(:millisecond) - started
        )

        reraise exception, __STACKTRACE__
    end
  end

  # 只在首次成功提交后提示公共补扫。外层事务、重放及关闭装配均不发提示。
  defp wake_notices(command, operation_ref)
       when command in [
              "comment.create",
              "comment.reply",
              "article.create_and_publish_article",
              "article.publish_article"
            ] do
    if not Repo.in_transaction?() and not Jobs.config_skip_enqueue?() and
         match?({:ok, _}, EventHub.live_registry(:direct_mentions)) do
      Jobs.enqueue_best_effort(:event_hub_wake, nil, fn -> Jobs.event_hub_wake(operation_ref) end)
    end
  end

  defp wake_notices(_, _), do: {:ok, :skipped}

  defp wake_ticket?(command) do
    command in ["ticket.add_update", "ticket.publish", "ticket.transition"] and
      match?({:ok, _}, EventHub.live_registry(:post_subscriptions))
  end

  # A retryable receipt-resolution error does not establish whether commit happened.
  defp failure_outcome(ErrorCat.error_pattern(reason: :command_resolution_pending)) do
    "unknown"
  end

  defp failure_outcome(_reason), do: "rolled_back"

  defp validate_callbacks!(execute, confirmation) do
    unless is_function(execute, 1) and is_atom(confirmation) do
      raise ArgumentError,
            "command receipt callbacks must be execute/1 and a confirmation module"
    end
  end

  # The runner never inspects domain result shapes. Each domain owner supplies
  # the typed, versioned Confirmation codec used by execution and replay.
  defp execute_and_finalize(receipt, execute, confirmation, operation_ref)
       when is_atom(confirmation) do
    case execute.(operation_ref) do
      {:ok, value} ->
        finalize_confirmation(receipt, confirmation, value)

      {:error, reason} ->
        Repo.rollback(reason)

      other ->
        Repo.rollback({:invalid_command_result, other})
    end
  end

  defp finalize_confirmation(receipt, confirmation, value) do
    with {:ok, payload} <- encode_confirmation(confirmation, value, receipt.command),
         {:ok, :pass} <- validate_confirmation_tag(payload, receipt.command),
         {:ok, _finalized_receipt} <- Store.finalize(receipt, %{confirmation: payload}),
         {:ok, decoded} <- decode_confirmation(confirmation, payload, receipt.command),
         {:ok, result} <- execution_result(confirmation, decoded, value) do
      {:executed, result}
    else
      {:error, %Ecto.Changeset{} = changeset} -> Repo.rollback(changeset)
      {:error, reason} -> Repo.rollback({:invalid_command_result, reason})
      other -> Repo.rollback({:invalid_command_result, other})
    end
  end

  defp execution_result(module, decoded, executed) do
    if function_exported?(module, :execution_result, 2) do
      module.execution_result(decoded, executed)
    else
      {:ok, decoded}
    end
  end

  defp resolve_confirmation(receipt, module) when is_atom(module) do
    with payload when is_map(payload) <- receipt.confirmation,
         {:ok, _size} <- confirmation_size(payload),
         {:ok, tag} <- Map.fetch(payload, "operation"),
         true <- tag == receipt.command,
         {:ok, decoded} <- decode_confirmation(module, payload, receipt.command) do
      {:recovered, decoded}
    else
      reason ->
        Logger.error("command confirmation recovery failed",
          reason: inspect(reason),
          receipt_id: receipt.id,
          command: receipt.command,
          confirmation_bytes: confirmation_size_value(receipt.confirmation)
        )

        Repo.rollback(ErrorCat.command_result_unavailable())
    end
  end

  defp encode_confirmation(module, value, operation) do
    with {:ok, operation_atom} <- Command.operation_from_tag(operation),
         true <- match?(%{__struct__: ^module}, value) do
      case module.encode(value, operation_atom) do
        {:ok, payload} when is_map(payload) ->
          with true <- ConfirmationCodec.json_safe?(payload),
               {:ok, bytes} <- confirmation_size(payload),
               {:ok, :pass} <- validate_confirmation_size(bytes, operation) do
            emit_confirmation_telemetry(:encoded, operation, bytes, payload)
            {:ok, payload}
          else
            false ->
              {:error, :invalid_confirmation_encoding}

            {:error, reason} ->
              emit_confirmation_telemetry(:rejected, operation, nil, %{})
              {:error, reason}
          end

        {:error, reason} ->
          {:error, reason}

        _ ->
          {:error, :invalid_confirmation_encoding}
      end
    else
      false -> {:error, :confirmation_struct_mismatch}
      {:error, reason} -> {:error, reason}
    end
  rescue
    _ -> {:error, :invalid_confirmation_encoding}
  end

  defp decode_confirmation(module, payload, operation) do
    with {:ok, operation_atom} <- Command.operation_from_tag(operation) do
      case module.decode(payload, operation_atom) do
        {:ok, %{__struct__: ^module} = value} -> {:ok, value}
        {:error, _reason} -> {:error, :confirmation_decode_failed}
        _ -> {:error, :confirmation_struct_mismatch}
      end
    end
  rescue
    _ -> {:error, :confirmation_decode_failed}
  end

  defp validate_confirmation_tag(%{"operation" => tag}, command) do
    if tag == command do
      {:ok, :pass}
    else
      {:error, :confirmation_operation_mismatch}
    end
  end

  defp validate_confirmation_tag(_payload, _command) do
    {:error, :confirmation_operation_missing}
  end

  defp confirmation_size(payload) when is_map(payload) do
    case Jason.encode(payload) do
      {:ok, encoded} -> {:ok, byte_size(encoded)}
      {:error, _reason} -> {:error, :invalid_confirmation_encoding}
    end
  end

  defp confirmation_size(_payload), do: {:error, :invalid_confirmation_encoding}

  defp confirmation_size_value(payload) do
    case confirmation_size(payload) do
      {:ok, bytes} -> bytes
      {:error, _reason} -> nil
    end
  end

  defp validate_confirmation_size(bytes, _operation) when bytes <= @confirmation_max_bytes do
    {:ok, :pass}
  end

  defp validate_confirmation_size(_bytes, _operation) do
    {:error, :confirmation_payload_too_large}
  end

  defp emit_confirmation_telemetry(status, operation, bytes, payload) do
    :telemetry.execute(
      [:groupher, :cms, :command, :confirmation],
      %{count: 1, bytes: bytes || 0},
      %{
        status: status,
        operation: operation,
        schema_version: Map.get(payload, "schema_version")
      }
    )
  end

  defp execute_receipt_transaction(fun, options) when is_function(fun, 0) do
    case EventHub.transaction(
           fun,
           Keyword.put(options, :timeout, @database_transaction_timeout_ms)
         ) do
      {:ok, result} -> {:ok, result}
      {:error, reason} -> {:error, normalize_transaction_error(reason)}
    end
  rescue
    reason in Postgrex.Error ->
      {:error, normalize_transaction_error(reason)}

    reason in DBConnection.ConnectionError ->
      Logger.error("Command receipt transaction lost its database connection",
        reason: Exception.message(reason)
      )

      {:error, normalize_transaction_error(reason)}
  end

  defp normalize_transaction_error(%Postgrex.Error{postgres: %{code: code}})
       when code in [
              :lock_not_available,
              :query_canceled,
              :deadlock_detected,
              :serialization_failure
            ] do
    ErrorCat.command_resolution_pending()
  end

  defp normalize_transaction_error(%DBConnection.ConnectionError{}) do
    ErrorCat.command_resolution_pending()
  end

  defp normalize_transaction_error(reason), do: reason
end
