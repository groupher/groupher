defmodule GroupherServer.CMS.Seeds.HomeObservation do
  @moduledoc """
  记录显式观察区间内真实Home公共入口的调用和结果。

  业务位置：

      CI producer / consumer
        -> Home.Prepare / LiteHome.seed
        -> Observation call / result
        -> raw ledger -> monitor -> independent summary

  控制器在恢复前独占开启会话，在清理后关闭；活动证据缺失或损坏时，
  在Seed写入前拒绝执行。未开启观察的正常调用维持既有业务行为。
  """
  alias GroupherServer.Repo
  @source_hash :crypto.hash(:sha256, File.read!(__ENV__.file)) |> Base.encode16(case: :lower)

  def around(entry, callback) when is_function(callback, 0) do
    case context() do
      nil -> callback.()
      context -> observed(context, entry, callback)
    end
  end

  def checkpoint do
    case context() do
      nil ->
        {:error, :home_observation_session_required}

      context ->
        event = event(context, "runtime.checkpoint", %{sourceHash: @source_hash})
        append!(context, event)
        {:ok, event}
    end
  end

  defp observed(context, entry, callback) do
    call_id = Ecto.UUID.generate()
    previous = Process.get(:home_observation_call)

    append!(
      context,
      event(context, "home.call", %{entry: entry, callId: call_id, parentId: previous})
    )

    Process.put(:home_observation_call, call_id)

    try do
      result = callback.()

      outcome =
        case result do
          {:ok, _} -> "ok"
          {:error, _} -> "error"
          _ -> "invalid-result"
        end

      append!(
        context,
        event(context, "home.result", %{entry: entry, callId: call_id, outcome: outcome})
      )

      result
    rescue
      error ->
        append!(
          context,
          event(context, "home.result", %{entry: entry, callId: call_id, outcome: "exception"})
        )

        reraise error, __STACKTRACE__
    catch
      type, value ->
        append!(
          context,
          event(context, "home.result", %{
            entry: entry,
            callId: call_id,
            outcome: Atom.to_string(type)
          })
        )

        :erlang.raise(type, value, __STACKTRACE__)
    after
      if previous do
        Process.put(:home_observation_call, previous)
      else
        Process.delete(:home_observation_call)
      end
    end
  end

  defp context do
    marker =
      System.get_env("GROUPHER_HOME_OBSERVATION") ||
        Path.expand("_build/dev/.ci-home-observation.json")

    if File.exists?(marker) do
      context = marker |> File.read!() |> Jason.decode!()
      true = context["version"] == 1
      true = context["database"] == Repo.config()[:database]
      true = is_binary(context["run"]) and byte_size(context["run"]) > 0
      true = is_integer(context["attempt"]) and context["attempt"] > 0
      true = is_binary(context["shard"]) and byte_size(context["shard"]) > 0
      true = is_binary(context["ledger"]) and Path.type(context["ledger"]) == :absolute

      first =
        context["ledger"] |> File.stream!() |> Enum.take(1) |> List.first() |> Jason.decode!()

      true = first["event"] == "session.begin" and first["sessionId"] == context["sessionId"]
      :persistent_term.put({__MODULE__, :active_session}, context["sessionId"])
      context
    else
      if System.get_env("GROUPHER_HOME_OBSERVATION_REQUIRED") == "1" or
           not is_nil(:persistent_term.get({__MODULE__, :active_session}, nil)) do
        raise "Home observation marker is missing"
      end

      nil
    end
  end

  defp event(context, name, details) do
    context
    |> Map.drop(["ledger", "version"])
    |> Map.merge(%{event: name, at: DateTime.to_iso8601(DateTime.utc_now()), osPid: System.pid()})
    |> Map.merge(details)
  end

  defp append!(context, event) do
    # Never recreate a missing recorder: the controller owns its first record.
    {:ok, stat} = File.stat(context["ledger"])
    true = stat.size > 0
    {:ok, file} = File.open(context["ledger"], [:append, :binary])

    try do
      :ok = IO.binwrite(file, Jason.encode!(event) <> "\n")
      :ok = :file.sync(file)
    after
      :ok = File.close(file)
    end
  end
end
