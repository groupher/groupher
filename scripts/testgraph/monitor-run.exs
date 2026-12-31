# 仅在已经决定全量执行的实际批次加载。与 Resolver 共用一个追踪会话。
Code.require_file("../resolver-precision/trace/trace.exs", __DIR__)

defmodule TestGraph.MonitorRun do
  def attach do
    path = System.fetch_env!("TESTGRAPH_MONITOR_REPORT")
    binding = System.fetch_env!("TESTGRAPH_MONITOR_BINDING")
    resolver_dir = System.get_env("RESOLVER_TRACE_DIR")
    targets =
      if System.get_env("TESTGRAPH_DOMAIN_AUDIT") == "1" do
        [
          GroupherServer.Monitor.Findings.ApiQuery,
          GroupherServer.Messaging.DeliveryWindow,
          GroupherServer.Messaging.DeliverySchedule,
          GroupherServer.Messaging.DeliveryAttempt,
          GroupherServer.CMS.Interactions.Projection.Query,
          GroupherServer.CMS.Interactions.Projection.AsyncRead,
          GroupherServer.CMS.Interactions.DefaultViewerState
        ]
      else
        [GroupherServer.Monitor.Findings.ApiQuery]
      end

    modules =
      if resolver_dir do
        targets ++
          [
            GroupherServerWeb.Resolvers.Widgets,
            GroupherServerWeb.Resolvers.AlertWall,
            GroupherServerWeb.Resolvers.Credentials
          ]
      else
        targets
      end

    start = System.monotonic_time(:microsecond)
    stop = ResolverPrecision.Trace.start(modules)
    setup = System.monotonic_time(:microsecond) - start

    ExUnit.after_suite(fn result ->
      try do
        finish = System.monotonic_time(:microsecond)
        report = Map.put(stop.(), :result, result)

        if resolver_dir do
          File.mkdir_p!(resolver_dir)
          File.write!(Path.join(resolver_dir, "runtime.json"), JSON.encode!(report), [:exclusive])

          File.write!(
            Path.join(resolver_dir, "trace.jsonl"),
            ResolverPrecision.Trace.jsonl(report),
            [:exclusive]
          )
        end

        File.write!(
          path,
          JSON.encode!(%{
            binding: binding,
            report: report,
            setupUs: setup,
            finalizeUs: System.monotonic_time(:microsecond) - finish
          }),
          [:exclusive]
        )
      rescue
        error -> IO.warn("Monitor 追踪未完成 #{Exception.message(error)}")
      end
    end)
  rescue
    error -> IO.warn("Monitor 追踪未启动 #{Exception.message(error)}")
  end
end

ExUnit.start(autorun: false)
TestGraph.MonitorRun.attach()
Mix.Task.run("test", System.argv())
