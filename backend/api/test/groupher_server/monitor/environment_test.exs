defmodule GroupherServer.Test.Monitor.EnvironmentTest do
  use ExUnit.Case, async: false
  alias GroupherServer.Monitor
  alias Monitor.Findings.Window

  setup do
    keys = [:env, :monitor_environment, :observer_environment]
    saved = Map.new(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      for {key, value} <- saved do
        case value do
          {:ok, original} -> Application.put_env(:groupher_server, key, original)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end
    end)

    Application.delete_env(:groupher_server, :monitor_environment)
    :ok
  end

  test "保留部署环境实际字符串，不将其降为 prod" do
    Application.put_env(:groupher_server, :env, :prod)
    Application.put_env(:groupher_server, :monitor_environment, "production-cn")
    assert Window.environment() == "production-cn"
  end

  test "生产缺失配置失败，旧配置不能作为兜底" do
    Application.put_env(:groupher_server, :env, :prod)
    Application.put_env(:groupher_server, :observer_environment, "production-cn")
    assert_raise ArgumentError, ~r/MONITOR_ENVIRONMENT is required/, &Window.environment/0
  end

  test "空值和错误类型不能形成新的环境身份" do
    for invalid <- ["", "  ", nil, :prod] do
      Application.put_env(:groupher_server, :monitor_environment, invalid)
      assert_raise ArgumentError, &Window.environment/0
    end
  end

  test "未配置的本地环境使用当前 Mix 环境" do
    Application.put_env(:groupher_server, :env, :test)
    assert Window.environment() == "test"
  end
end
