defmodule GroupherServer.Repo.Migrations.MonitorMcpSchedulerCursor do
  use Ecto.Migration
  import Ecto.Query

  def up do
    alter table(:detector_states, prefix: "monitor") do
      add_if_not_exists(:scheduler_until, :timestamptz)
    end

    flush()

    repo().stream(
      from(s in "detector_states",
        prefix: "monitor",
        where:
          s.detector in ["mcp_parameter_error", "mcp_authorization_rate"] and
            is_nil(s.scheduler_until),
        select: %{
          id: s.id,
          completed: type(s.completed_until, :utc_datetime_usec),
          completed_cutoff: type(s.completed_ingested_before, :utc_datetime_usec),
          attempt: type(s.attempt_until, :utc_datetime_usec),
          attempt_cutoff: type(s.attempt_ingested_before, :utc_datetime_usec)
        }
      )
    )
    |> Enum.each(fn state ->
      bounds =
        for {until, cutoff} <- [
              {state.completed, state.completed_cutoff},
              {state.attempt, state.attempt_cutoff}
            ],
            not is_nil(until),
            do: bound(until, cutoff)

      if bounds != [] do
        cursor = Enum.max_by(bounds, &DateTime.to_unix/1)

        # 保留旧计算事实，只初始化单独的canonical调度游标；不覆盖并发初始化。
        repo().update_all(
          from(s in "detector_states",
            prefix: "monitor",
            where: s.id == ^state.id and is_nil(s.scheduler_until)
          ),
          set: [scheduler_until: cursor]
        )
      end
    end)
  end

  # 每项事实独立判断cutoff是否可比，再取最大边界，不跳过更晚的已知重试窗。
  defp bound(until, cutoff) do
    micros = DateTime.to_unix(until, :microsecond)
    remainder = Integer.mod(micros, 900_000_000)

    boundary =
      cond do
        remainder != 0 -> micros + 900_000_000 - remainder
        is_nil(cutoff) -> micros + 900_000_000
        true -> micros
      end

    DateTime.from_unix!(div(boundary, 1_000_000))
  end

  def down do
    alter table(:detector_states, prefix: "monitor") do
      remove(:scheduler_until)
    end
  end
end
