defmodule TestGraph.Formatter do
  use GenServer

  @impl true
  def init(_) do
    {:ok, {System.fetch_env!("TESTGRAPH_EVENTS"), "--dry-run" in System.argv()}}
  end

  @impl true
  def handle_cast({:module_finished, mod}, {path, true} = state) do
    Enum.each(mod.tests, &record(path, &1))
    {:noreply, state}
  end

  def handle_cast({:test_finished, test}, {path, _} = state) do
    record(path, test)
    {:noreply, state}
  end

  def handle_cast({:suite_finished, times}, {path, _} = state) do
    write(path, %{suite: times})
    {:noreply, state}
  end

  def handle_cast(_, state), do: {:noreply, state}

  defp record(path, test) do
    status =
      case test.state do
        nil -> "passed"
        {:failed, _} -> "failed"
        {:invalid, _} -> "failed"
        {:skipped, _} -> "skipped"
        {:excluded, _} -> "excluded"
        _ -> "unknown"
      end

    write(path, %{
      assertion: assertion(test.state),
      file: Path.relative_to(test.tags.file, System.fetch_env!("TESTGRAPH_API")),
      module: inspect(test.module),
      name: Atom.to_string(test.name),
      durationUs: test.time,
      status: status
    })
  end

  # 只接收明确的布尔等式。其他断言不记录值或表达式。
  defp assertion({:failed, [{:error, %ExUnit.AssertionError{} = error, _}]}) do
    case error do
      %{expr: {:assert, _, [{:==, _, [left, right]}]}, left: a, right: b}
      when is_boolean(a) and is_boolean(b) and a != b ->
        cond do
          is_boolean(right) and not is_boolean(left) -> %{actual: a, expected: b}
          is_boolean(left) and not is_boolean(right) -> %{actual: b, expected: a}
          true -> nil
        end

      _ ->
        nil
    end
  end

  defp assertion(_), do: nil

  defp write(path, row) do
    File.write!(
      path,
      [JSON.encode!(Map.put(row, :atUs, System.system_time(:microsecond))), "\n"],
      [:append]
    )
  end
end
