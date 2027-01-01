# 只在明确标记的隔离诊断进程开启，不给业务代码新增环境开关。
if System.get_env("GROUPHER_MIXED_DIAG") != "1",
  do: raise("Explicit mixed diagnostic opt-in required")

Application.put_env(:groupher_server, :mixed_interaction_diagnostics, true, persistent: true)
IO.puts("MIXED_DIAG_VM " <> JSON.encode!(%{system_pid: System.pid()}))
