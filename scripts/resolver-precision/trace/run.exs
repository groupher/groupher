Code.require_file("trace.exs", __DIR__)

output =
  System.get_env("RESOLVER_TRACE_DIR") ||
    Path.expand("../../../.playwright/resolver-precision/trace", __DIR__)

File.mkdir_p!(output)

for file <- ["trace.jsonl", "runtime.json"] do
  if File.exists?(Path.join(output, file)), do: raise("existing trace output: #{file}")
end

ExUnit.start(autorun: false)

stop =
  ResolverPrecision.Trace.start([
    GroupherServerWeb.Resolvers.Widgets,
    GroupherServerWeb.Resolvers.AlertWall,
    GroupherServerWeb.Resolvers.Credentials
  ])

ExUnit.after_suite(fn result ->
  report = stop.() |> Map.put(:result, result)
  File.write!(Path.join(output, "runtime.json"), JSON.encode!(report), [:exclusive])

  File.write!(Path.join(output, "trace.jsonl"), ResolverPrecision.Trace.jsonl(report), [
    :exclusive
  ])
end)

Mix.Task.run("test", System.argv())
