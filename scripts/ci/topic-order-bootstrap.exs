# 仅外部隔离测试 VM 显式开启；普通 API 测试文件不读取新环境键。
if System.get_env("GROUPHER_TOPIC_ORDER_DIAG") != "1" do
  raise "Topic order diagnostics require explicit isolated-process opt-in"
end

Application.put_env(:groupher_server, :topic_order_diagnostics, true, persistent: true)
