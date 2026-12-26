defmodule GroupherServer.Messaging.DeliveryWindowTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Messaging
  alias Messaging.{DeliverySchedule, DeliveryWindow}

  defmodule ZoneDatabase do
    @behaviour Calendar.TimeZoneDatabase
    @epoch 62_167_219_200

    # 仅为夹具转换仓库现有 Bun/ICU 提供的固定区间，不使用默认时区或当前时间。
    def load do
      script = """
      const start = Temporal.Instant.from("2025-12-01T00:00Z");
      const end = Temporal.Instant.from("2027-01-01T00:00Z");
      for (const zone of ["America/New_York", "Asia/Tokyo"]) {
        let at = start.toZonedDateTimeISO(zone);
        while (at.epochMilliseconds < end.epochMilliseconds) {
          const next = at.getTimeZoneTransition("next");
          const to = Math.min(next?.epochMilliseconds ?? Infinity, end.epochMilliseconds);
          console.log([zone, at.epochMilliseconds / 1000, to / 1000, at.offsetNanoseconds / 1e9].join(","));
          at = Temporal.Instant.fromEpochMilliseconds(to).toZonedDateTimeISO(zone);
        }
      }
      """

      bun = System.find_executable("bun") || raise "时区夹具需要 scenarios/.bun-version 锁定的 Bun"

      output =
        case System.cmd(bun, ["-e", script], stderr_to_stdout: true) do
          {periods, 0} -> periods
          {error, status} -> raise "Bun/ICU 时区夹具失败（#{status}）：#{error}"
        end

      output
      |> String.split("\n", trim: true)
      |> Enum.group_by(
        fn line -> hd(String.split(line, ",")) end,
        fn line ->
          [_zone, first, last, offset] = String.split(line, ",")
          {String.to_integer(first), String.to_integer(last), String.to_integer(offset)}
        end
      )
    end

    @impl true
    def time_zone_period_from_utc_iso_days(iso_days, zone) do
      utc = Calendar.ISO.iso_days_to_unit(iso_days, :second) - @epoch

      case Enum.find(periods(zone), fn {first, last, _offset} -> first <= utc and utc < last end) do
        {_first, _last, offset} -> {:ok, period(offset)}
        nil -> {:error, :time_zone_not_found}
      end
    end

    @impl true
    def time_zone_periods_from_wall_datetime(datetime, zone) do
      wall = NaiveDateTime.diff(datetime, ~N[1970-01-01 00:00:00])
      ranges = periods(zone)

      case Enum.filter(ranges, fn {first, last, offset} ->
             first + offset <= wall and wall < last + offset
           end) do
        [{_, _, only}] -> {:ok, period(only)}
        [{_, _, earlier}, {_, _, later}] -> {:ambiguous, period(earlier), period(later)}
        [] -> gap(ranges, wall)
      end
    end

    defp gap(ranges, wall) do
      ranges
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.find_value({:error, :time_zone_not_found}, fn
        [{_, transition, before}, {transition, _, later}]
        when transition + before <= wall and wall < transition + later ->
          {:gap, {period(before), naive(transition + before)},
           {period(later), naive(transition + later)}}

        _pair ->
          nil
      end)
    end

    defp periods(zone), do: Process.get(__MODULE__, %{}) |> Map.get(zone, [])
    defp period(offset), do: %{utc_offset: offset, std_offset: 0, zone_abbr: "fixture"}
    defp naive(seconds), do: NaiveDateTime.add(~N[1970-01-01 00:00:00], seconds)
  end

  @new_york "America/New_York"
  @route {41, 1, :public}
  @identity {:email, "isolated", "window-request", 1}

  setup_all do
    %{zones: ZoneDatabase.load()}
  end

  setup %{zones: zones} do
    Process.put(ZoneDatabase, zones)
    :ok
  end

  test "DST 跳时顺延到首个有效时刻，相邻窗口用同一个 UTC 边界" do
    policy = policy(~T[02:30:00])
    before = window(:daily, ~U[2026-03-08 06:59:59Z], policy)
    after_gap = window(:daily, ~U[2026-03-08 07:00:00Z], policy)

    assert before.opens_at == utc(~U[2026-03-07 07:30:00Z])
    assert before.due_at == utc(~U[2026-03-08 07:00:00Z])
    assert after_gap.opens_at == before.closes_at
    assert after_gap.due_at == utc(~U[2026-03-09 06:30:00Z])
  end

  test "DST 回拨取第一次，第二次墙钟时间不会回到已结束的窗口" do
    policy = policy(~T[01:30:00])
    before = window(:daily, ~U[2026-11-01 05:29:59Z], policy)
    first = window(:daily, ~U[2026-11-01 05:30:00Z], policy)
    repeated = window(:daily, ~U[2026-11-01 06:15:00Z], policy)

    assert before.closes_at == utc(~U[2026-11-01 05:30:00Z])
    assert first == repeated
    assert repeated.opens_at == before.closes_at
    assert repeated.closes_at == utc(~U[2026-11-02 06:30:00Z])
  end

  test "时区切换重算同一个 Delivery，旧领取拒绝冻结" do
    occurred = ~U[2026-01-15 08:00:00Z]
    policy = policy(~T[18:00:00])
    new_york = window(:daily, occurred, policy)
    tokyo = window(:daily, occurred, %{policy | zone: "Asia/Tokyo"})
    assert new_york.due_at == utc(~U[2026-01-15 23:00:00Z])
    assert tokyo.due_at == utc(~U[2026-01-15 09:00:00Z])

    schedule = plan(%DeliverySchedule{}, 1, 1, %{daily: new_york})

    assert {:ok, {schedule, old}} =
             DeliverySchedule.claim(schedule, [1], "worker", new_york.due_at, true)

    schedule = plan(schedule, 1, 2, %{daily: tokyo})
    assert map_size(schedule.items) == 1
    assert {:error, :stale_claim} = freeze(schedule, old, new_york.due_at)

    assert {:ok, {_schedule, claim}} =
             DeliverySchedule.claim(schedule, [1], "worker", new_york.due_at, true)

    assert claim.revisions == %{1 => 2}
  end

  test "跨午夜静默右端允许发送，复扫仍检查有效期与 DST 静默结束" do
    policy = %{
      zone: @new_york,
      quiet: {~T[22:00:00], ~T[07:00:00]},
      expires_at: utc(~U[2026-01-16 00:00:00Z])
    }

    due = utc(~U[2026-01-15 02:00:00Z])
    allowed = utc(~U[2026-01-15 12:00:00Z])

    assert {:ok, ^due} = DeliveryWindow.eligible_at(due, due, policy, ZoneDatabase)
    assert {:ok, ^allowed} = DeliveryWindow.eligible_at(due, due + 3_600, policy, ZoneDatabase)
    assert {:ok, ^allowed} = DeliveryWindow.eligible_at(due, allowed - 1, policy, ZoneDatabase)
    assert {:ok, ^allowed} = DeliveryWindow.eligible_at(due, allowed, policy, ZoneDatabase)

    assert {:error, :expired} =
             DeliveryWindow.eligible_at(
               due,
               allowed - 1,
               %{policy | expires_at: allowed},
               ZoneDatabase
             )

    gap_end = utc(~U[2026-03-08 07:00:00Z])
    dst_policy = %{policy | quiet: {~T[22:00:00], ~T[02:30:00]}, expires_at: gap_end + 60}

    assert {:ok, ^gap_end} =
             DeliveryWindow.eligible_at(gap_end - 1, gap_end - 1, dst_policy, ZoneDatabase)

    # 当前可用时刻写回即时排期，静默结束前不能领取。
    schedule = plan(%DeliverySchedule{}, 1, 1, %{immediate: allowed})

    assert {:error, :not_claimable} =
             DeliverySchedule.claim(schedule, [1], "worker", allowed - 1, true)

    assert {:ok, {_schedule, _claim}} =
             DeliverySchedule.claim(schedule, [1], "worker", allowed, true)
  end

  test "跨周改频率拒绝旧领取；停机复扫只处理未结且未过期项目" do
    occurred = ~U[2026-01-04 23:00:00Z]
    policy = policy(~T[09:00:00])
    weekly = window(:weekly, occurred, policy)
    assert weekly.closes_at == utc(~U[2026-01-05 14:00:00Z])

    schedule = plan(%DeliverySchedule{}, 1, 1, %{weekly: weekly})

    assert {:ok, {schedule, old_week}} =
             DeliverySchedule.claim(schedule, [1], "worker", weekly.due_at, true)

    assert {:ok, immediate} = DeliveryWindow.slot(:immediate, utc(occurred), policy, ZoneDatabase)
    schedule = plan(schedule, 1, 2, %{immediate: immediate})
    assert {:error, :stale_claim} = freeze(schedule, old_week, weekly.due_at)

    assert {:ok, {schedule, old_immediate}} =
             DeliverySchedule.claim(schedule, [1], "worker", weekly.due_at, true)

    next_week = window(:weekly, occurred, Map.put(policy, :closed_through, weekly.closes_at))
    assert next_week.opens_at == weekly.closes_at
    assert next_week.closes_at == utc(~U[2026-01-12 14:00:00Z])
    schedule = plan(schedule, 1, 3, %{weekly: next_week})
    assert {:error, :stale_claim} = freeze(schedule, old_immediate, next_week.due_at)

    resumed = next_week.due_at + 3 * 86_400
    rules = %{zone: @new_york, quiet: nil, expires_at: resumed + 60}

    assert {:ok, ^resumed} =
             DeliveryWindow.eligible_at(next_week.due_at, resumed, rules, ZoneDatabase)

    assert {:error, :expired} =
             DeliveryWindow.eligible_at(
               next_week.due_at,
               resumed,
               %{rules | expires_at: resumed},
               ZoneDatabase
             )

    assert {:ok, {schedule, claim}} =
             DeliverySchedule.claim(schedule, [1], "sweep", resumed, true)

    assert {:ok, {frozen, %{items: [1], state: :unknown}}} = freeze(schedule, claim, resumed)
    assert {:ok, ^frozen} = DeliverySchedule.observe(frozen, {@identity, :not_found})
    assert {:error, :not_claimable} = DeliverySchedule.claim(frozen, [1], "sweep", resumed, true)
    assert {:error, :frozen} = DeliverySchedule.plan(frozen, 1, 4, @route, %{immediate: resumed})
  end

  test "不同窗口暂停后即使延到同一秒也不混包" do
    policy = policy(~T[09:00:00])
    first = window(:daily, ~U[2026-01-14 20:00:00Z], policy)
    second = window(:daily, ~U[2026-01-15 20:00:00Z], policy)
    same_due = second.due_at + 60

    schedule =
      %DeliverySchedule{}
      |> plan(1, 1, %{daily: %{first | due_at: same_due}})
      |> plan(2, 1, %{daily: %{second | due_at: same_due}})

    assert {:error, :not_claimable} =
             DeliverySchedule.claim(schedule, [1, 2], "sweep", same_due, true)

    assert {:ok, {_schedule, _claim}} =
             DeliverySchedule.claim(schedule, [2], "sweep", same_due, true)
  end

  defp utc(datetime), do: DateTime.to_unix(datetime)
  defp policy(dispatch), do: %{zone: @new_york, dispatch: dispatch, weekday: 1}

  defp window(frequency, occurred, policy) do
    assert {:ok, result} = DeliveryWindow.slot(frequency, utc(occurred), policy, ZoneDatabase)
    result
  end

  defp plan(schedule, id, version, due) do
    assert {:ok, result} = DeliverySchedule.plan(schedule, id, version, @route, due)
    result
  end

  defp freeze(schedule, claim, now) do
    DeliverySchedule.freeze(schedule, claim, @identity, "frozen-request", %{
      channel_enabled: true,
      revisions: claim.revisions,
      now: now
    })
  end
end
