defmodule GroupherServer.Monitor.Findings.CommandPending do
  @moduledoc """
  按完整命令身份去重，对超过观察期的未知结果批量核对权威回执。

      Unknown command events -> Receipt outcomes -> unresolved finding
  """

  @behaviour GroupherServer.Monitor.Findings.Detector

  alias GroupherServer.Monitor
  alias Monitor.Findings.{DiagnosticQuery, Snapshot, Window}

  @observation_seconds 300

  @impl true
  def key, do: "command_pending"

  @impl true
  def version, do: 1

  @impl true
  def detect(window, options) do
    case evaluate(window, options) do
      {:ok, result} -> {:ok, Monitor.Logs.Health.qualify(result, window, options)}
      {:error, _} = error -> error
    end
  end

  defp evaluate(%Window{} = window, %{receipt_outcomes: outcomes})
       when is_function(outcomes, 2) do
    observed_before = DateTime.add(window.until, -@observation_seconds, :second)

    with {:ok, sample_count} <- DiagnosticQuery.sample_count(window, "command"),
         {:ok, {events, known, saved}} <- DiagnosticQuery.command_unknown(window, observed_before) do
      missing = known -- Enum.map(events, & &1.event_id)

      sample_count =
        sample_count + Enum.count(events, &DateTime.before?(&1.occurred_at, window.from))

      grouped = events |> Enum.filter(&complete_identity?/1) |> Enum.group_by(&identity/1)
      keys = Map.keys(grouped)

      with {:ok, receipts} <- lookup(keys, window.ingested_before, outcomes) do
        unresolved =
          Enum.reject(events, fn event ->
            receipt = if complete_identity?(event), do: receipts[identity(event)]
            receipt && receipt.state == :confirmed && matches_receipt?(event, receipt)
          end)

        candidates = findings(events, grouped, receipts)

        candidates =
          Enum.map(candidates, fn candidate ->
            prior_metadata =
              Map.new(saved, fn {ref, value} -> {ref, value["detected"] || %{}} end)

            candidate = %{
              candidate
              | evidence_metadata: Map.merge(prior_metadata, candidate.evidence_metadata)
            }

            unresolved =
              Enum.filter(
                unresolved,
                &(&1.event_id in known or &1.event_id in candidate.evidence_refs)
              )

            %{
              candidate
              | evidence_refs:
                  Enum.uniq(candidate.evidence_refs ++ Enum.map(unresolved, & &1.event_id)),
                evidence_metadata:
                  Map.put(
                    candidate.evidence_metadata,
                    "outstanding",
                    Monitor.Findings.LogOutstanding.encode(
                      unresolved,
                      candidate.evidence_metadata
                    )
                  )
            }
          end)

        candidates =
          Enum.map(candidates, &Monitor.Findings.LogOutstanding.retain_unknown(&1, missing))

        outcome =
          cond do
            candidates != [] ->
              :hit

            missing != [] ->
              :insufficient

            confirmed_baseline?(known, events, receipts) ->
              :recovered

            known == [] and events == [] and sample_count > 0 ->
              :recovered

            true ->
              :insufficient
          end

        group = %{
          source: "logs",
          component: "command",
          reason: "command_resolution_pending",
          outcome: outcome,
          sample_count: sample_count,
          candidate: List.first(candidates)
        }

        {:ok,
         %{
           authoritative: candidates != [] or confirmed_baseline?(known, events, receipts),
           groups: [group],
           validity: if(sample_count > 0, do: :valid, else: :insufficient),
           sample_count: sample_count,
           policy: %{
             step_seconds: 300,
             trigger_windows: 1,
             recovery_windows: 1,
             cooldown_seconds: 0
           }
         }}
      end
    end
  end

  defp evaluate(_, _), do: {:error, :invalid_command_detector_context}

  defp confirmed_baseline?([], _, _), do: false

  defp confirmed_baseline?(refs, events, receipts) do
    by_id = Map.new(events, &{&1.event_id, &1})

    Enum.all?(refs, fn ref ->
      case by_id[ref] do
        nil ->
          false

        event ->
          receipt = if complete_identity?(event), do: receipts[identity(event)]
          not is_nil(receipt) and receipt.state == :confirmed and matches_receipt?(event, receipt)
      end
    end)
  end

  defp lookup([], _as_of, _outcomes), do: {:ok, %{}}
  defp lookup(keys, as_of, outcomes), do: outcomes.(keys, as_of)

  defp findings(events, grouped, receipts) do
    {verified, unverifiable, result_expired} =
      Enum.reduce(grouped, {[], 0, 0}, fn {key, related}, {pending, missing, expired} ->
        receipt = Map.get(receipts, key)
        matched = Enum.filter(related, &matches_receipt?(&1, receipt))

        case receipt_state(matched, receipt) do
          :unconfirmed -> {[{matched, receipt.operation_ref} | pending], missing, expired}
          :result_expired -> {pending, missing, expired + 1}
          :confirmed -> {pending, missing, expired}
          _ -> {pending, missing + 1, expired}
        end
      end)

    case verified do
      [] ->
        []

      operations ->
        matched = Enum.flat_map(operations, &elem(&1, 0))

        metadata =
          Map.new(
            for {related, ref} <- operations, event <- related do
              {event.event_id,
               %{
                 "detected_status" => "unconfirmed",
                 "operation_ref" => event.operation_ref || ref
               }}
            end
          )

        [
          Snapshot.candidate(
            "command",
            "command_resolution_pending",
            "命令结果长时间未确认",
            matched,
            %{
              "commands" => length(operations),
              "unknown_attempts" => length(matched),
              "unverifiable_commands" => unverifiable,
              "missing_identity_attempts" => Enum.count(events, &(not complete_identity?(&1))),
              "result_expired_commands" => result_expired
            }
          )
          |> Map.put(
            :evidence_metadata,
            Map.put(
              metadata,
              "outstanding",
              Monitor.Findings.LogOutstanding.encode(matched, metadata)
            )
          )
        ]
    end
  end

  defp receipt_state([], _receipt), do: :unverifiable
  defp receipt_state(_events, receipt), do: receipt.state

  defp matches_receipt?(_event, nil), do: false

  defp matches_receipt?(%{operation_ref: reference}, receipt) when is_binary(reference) do
    reference == receipt.operation_ref
  end

  defp matches_receipt?(event, receipt) do
    # Without an operation reference, a receipt created later cannot establish the old event's outcome.
    age = DateTime.diff(event.occurred_at, receipt.inserted_at, :microsecond)
    age >= 0 and age < 30 * 86_400_000_000
  end

  defp complete_identity?(event) do
    is_binary(event.initiator_type) and is_binary(event.initiator_key) and
      is_binary(event.command_id)
  end

  defp identity(event), do: {event.initiator_type, event.initiator_key, event.command_id}

  @impl true
  def evidence(scope, finding, options) do
    case options[:receipt_outcomes] do
      read when is_function(read, 2) ->
        with {:ok, page} <- Snapshot.logs(scope, finding, options, true) do
          recheck(page, read)
        end

      _ ->
        Snapshot.logs(scope, finding, options)
    end
  end

  defp recheck(page, read) do
    now = DateTime.utc_now(:second)
    keyed = Enum.map(page.entries, &{&1, evidence_key(&1.receipt_identity)})
    keys = keyed |> Enum.map(&elem(&1, 1)) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    with {:ok, receipts} <- lookup(keys, DateTime.add(now, 1, :second), read) do
      entries =
        Enum.map(keyed, fn {event, key} ->
          receipt = Map.get(receipts, key)
          state = if matches_receipt?(event, receipt), do: receipt.state, else: :unverifiable

          event
          |> Map.delete(:receipt_identity)
          |> Map.merge(%{current_status: Atom.to_string(state), rechecked_at: now})
        end)

      {:ok, %{page | entries: entries}}
    end
  end

  defp evidence_key({type, key, uuid})
       when is_binary(type) and is_binary(key) and is_binary(uuid) do
    {type, key, uuid}
  end

  defp evidence_key(_), do: nil
end
