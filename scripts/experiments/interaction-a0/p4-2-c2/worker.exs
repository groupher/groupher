defmodule InteractionA0.P42C2.Worker do
  use Oban.Worker,
    queue: :p42pub_scoped_stats,
    max_attempts: 3,
    unique: [
      period: 60,
      fields: [:worker, :args],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  alias InteractionA0.P42Publication.Coverage
  alias InteractionA0.P42C2.Stats
  @impl true
  def perform(%Oban.Job{
        id: job,
        args: %{"articles" => articles, "role" => "stats", "scope" => scope}
      }) do
    Stats.job(Enum.map(articles, &Ecto.UUID.dump!/1),
      job: job,
      scope: scope,
      job_started: Coverage.now()
    )

    :ok
  end
end

defmodule InteractionA0.P42C2.BackgroundScanner do
  use GenServer
  alias InteractionA0.P42Publication.ScopedBackground, as: Scoped
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  @impl true
  def init(opts) do
    Process.send_after(self(), :scan, 50)
    {:ok, opts}
  end

  @impl true
  def handle_info(:scan, opts) do
    ids = Enum.map(opts[:articles], &Ecto.UUID.dump!/1)

    for role <- ["dispatch", "stats", "preview"] do
      allowed =
        role != "stats" or is_nil(opts[:hold_stats]) or :atomics.get(opts[:hold_stats], 1) == 0

      if allowed and Scoped.due?(ids, role) do
        worker =
          if role == "stats",
            do: InteractionA0.P42C2.Worker,
            else: InteractionA0.P42Publication.Worker

        worker.new(
          %{articles: opts[:articles], scope: opts[:scope], role: role},
          queue: Scoped.role_queue(opts[:scope], role)
        )
        |> then(&Oban.insert(:a0_boundary_oban, &1))
      end
    end

    Process.send_after(self(), :scan, 50)
    {:noreply, opts}
  end
end
