defmodule GroupherCI.CoverageFormatter do
  @moduledoc false
  use GenServer

  @impl true
  def init(_) do
    {:ok, %{path: System.fetch_env!("BACKEND_DECLARED_EVENTS"), seen: MapSet.new()}}
  end

  @impl true
  def handle_cast({:module_finished, mod}, state) do
    {:noreply, Enum.reduce(mod.tests, state, &record/2)}
  end

  # ExUnit 的 module_finished 只保留执行集合；跳过与排除项由单独回调报告。
  def handle_cast({:test_finished, %{state: {status, _}} = test}, state)
      when status in [:excluded, :skipped] do
    {:noreply, record(test, state)}
  end

  def handle_cast({:suite_finished, _}, state) do
    File.write!(state.path, [JSON.encode!(%{suite: true}), "\n"], [:append])
    {:noreply, state}
  end

  def handle_cast(_, state), do: {:noreply, state}

  defp record(test, state) do
    row = %{
      file: Path.relative_to(test.tags.file, System.fetch_env!("TESTGRAPH_API")),
      module: inspect(test.module),
      name: Atom.to_string(test.name)
    }

    identity = {row.file, row.module, row.name}

    if MapSet.member?(state.seen, identity) do
      state
    else
      File.write!(state.path, [JSON.encode!(row), "\n"], [:append])
      %{state | seen: MapSet.put(state.seen, identity)}
    end
  end
end
