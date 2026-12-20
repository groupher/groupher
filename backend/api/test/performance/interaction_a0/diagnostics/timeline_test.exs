Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/paths.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/capture.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/test-support.exs",
  __DIR__
)

defmodule InteractionA0.Diagnostics.TimelineTest do
  use ExUnit.Case, async: false
  alias InteractionA0.Diagnostics.TestSupport, as: Support
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 240_000
  @group if(System.get_env("D12_GROUP") == "g0-sql", do: :g0, else: :g1)
  @variants if(@group == :g0, do: [:original], else: [:original, :fact_fused])

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  for variant <- @variants, outer <- [true, false] do
    @tag variant: variant, outer: outer
    test "#{variant} outer_checkout=#{outer} serial and c24 detailed timeline" do
      variant = unquote(variant)
      outer = unquote(outer)
      f = Support.fixture()
      # 串行阶段使用同一用户，首次活动和后续调用分开标记。
      serial = for _ <- 1..12, op <- [:add, :remove], do: {f, op}
      run_batch("#{variant}/outer_#{outer}/serial", serial, variant, outer, 1)
      actors = for _ <- 1..48, do: Support.user()
      hotspot = Enum.map(actors, &{%{f | actor: &1}, :add})
      run_batch("#{variant}/outer_#{outer}/hotspot_c24", hotspot, variant, outer, 24)
    end
  end

  test "客户端预构造连接的独立诊断，不省略服务端认证" do
    f = Support.fixture() |> Support.prebuild()
    variants = if @group == :g0, do: [:original], else: [:fact_fused]

    for variant <- variants do
      serial = for _ <- 1..12, op <- [:add, :remove], do: {f, op}
      run_batch("#{variant}/prebuilt_client_connection", serial, variant, false, 1)
    end
  end

  defp run_batch(label, fixtures, variant, outer, concurrency) do
    {results, sample} =
      InteractionA0.Diagnostics.Capture.capture(label, fn ->
        fixtures
        |> Task.async_stream(
          fn {f, operation} ->
            result = Support.request(f, variant, operation, outer: outer, group: @group)
            assert Support.ok(result, operation)["reactionOutcome"] == "CHANGED"
            result
          end, max_concurrency: concurrency, timeout: 90_000, ordered: false)
        |> Enum.map(fn {:ok, result} -> result end)
      end)

    rows = Enum.map(results, fn {body, metadata} -> Map.put(metadata, :response, body) end)

    File.write!(
      System.fetch_env!("D12_TIMELINE_REPORT"),
      Jason.encode!(
        Map.merge(
          sample,
          %{
            group: @group,
            variant: variant,
            outer_checkout: outer,
            concurrency: concurrency,
            responses: rows,
            plans_not_in_response_time: true
          }
        )
      ) <> "\n",
      [:append]
    )
  end
end
