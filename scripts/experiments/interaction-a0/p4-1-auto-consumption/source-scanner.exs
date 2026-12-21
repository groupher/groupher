defmodule InteractionA0.P41.SourceScanner do
  @moduledoc """
  P4.1 隔离来源扫描器。固定文章映射，真实交接事务，独立有界退避。
  Stats 派发状态不参与 Analysis 确认；观察接口只读取进程统计。
  """
  use GenServer
  alias InteractionA0.AnalysisRepo
  alias InteractionA0.AnalysisSource

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  def metrics(pid), do: GenServer.call(pid, :metrics)

  @impl true
  def init(opts) do
    Process.send_after(self(), :scan, 50)

    {:ok,
     %{
       article: opts[:article],
       target: opts[:target],
       fault: opts[:fault],
       scans: 0,
       idle: 0,
       transferred: 0,
       failures: 0,
       consecutive: 0,
       attempts: []
     }}
  end

  @impl true
  def handle_call(:metrics, _, state) do
    {:reply, Map.drop(state, [:fault]), state}
  end

  @impl true
  def handle_info(:scan, state) do
    now = System.monotonic_time(:millisecond)
    pending = AnalysisSource.pending(state.article, state.target)
    state = %{state | scans: state.scans + 1}

    {state, delay} =
      if pending == 0 do
        {%{state | idle: state.idle + 1, consecutive: 0}, 50}
      else
        result =
          AnalysisSource.dispatch(state.article, state.target, 500,
            before_commit: fn ->
              if :atomics.get(state.fault, 1) == 1,
                do: AnalysisRepo.rollback(:handoff_rollback)
            end
          )

        finished = System.monotonic_time(:millisecond)

        case result do
          {:ok, n} ->
            attempt = %{
              started_ms: now,
              finished_ms: finished,
              observed_pending: pending,
              result: "committed",
              transferred: n,
              next_delay_ms: 50
            }

            {%{
               state
               | transferred: state.transferred + n,
                 consecutive: 0,
                 attempts: [attempt | state.attempts]
             }, 50}

          {:error, reason} ->
            consecutive = state.consecutive + 1
            delay = min(200, 20 * Integer.pow(2, min(consecutive - 1, 4)))

            attempt = %{
              started_ms: now,
              finished_ms: finished,
              observed_pending: pending,
              result: inspect(reason),
              transferred: 0,
              next_delay_ms: delay
            }

            {%{
               state
               | failures: state.failures + 1,
                 consecutive: consecutive,
                 attempts: [attempt | state.attempts]
             }, delay}
        end
      end

    Process.send_after(self(), :scan, delay)
    {:noreply, state}
  end
end
