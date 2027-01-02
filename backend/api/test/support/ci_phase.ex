defmodule GroupherServer.Test.CIPhase do
  @moduledoc false

  def measure(phase, operation) do
    started = System.monotonic_time(:microsecond)
    record(phase, :started, nil)

    try do
      result = operation.()
      record(phase, :completed, System.monotonic_time(:microsecond) - started)
      result
    catch
      type, reason ->
        record(phase, :failed, System.monotonic_time(:microsecond) - started)
        :erlang.raise(type, reason, __STACKTRACE__)
    end
  end

  def track(context, phase) do
    started = System.monotonic_time(:microsecond)
    Process.put(:ci_phase_test, context.test)
    record(phase, :started, nil)
    test = context.test

    ExUnit.Callbacks.on_exit(fn ->
      Process.put(:ci_phase_test, test)
      record(phase, :finished, System.monotonic_time(:microsecond) - started)
    end)

    {:ok, %{}}
  end

  defp record(phase, event, duration) do
    case System.get_env("BACKEND_BUSINESS_EVENTS") do
      nil ->
        :ok

      path ->
        row = %{
          phase: phase,
          event: event,
          test: Process.get(:ci_phase_test),
          atUs: System.system_time(:microsecond),
          durationUs: duration
        }

        File.write!(path, [JSON.encode!(row), "\n"], [:append])
    end
  end
end
