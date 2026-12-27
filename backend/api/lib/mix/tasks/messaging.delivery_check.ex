defmodule Mix.Tasks.Messaging.DeliveryCheck do
  use Mix.Task

  @shortdoc "离线核对邮件配置及准入状态"
  @moduledoc "默认检查关闭状态。传入 --require-enabled 时关闭也视为失败。命令参数 -> 离线预检 -> 退出状态"

  alias GroupherServer.Messaging
  alias Messaging.DeliveryAdmission

  @impl true
  def run(args) do
    unless args in [[], ["--require-enabled"]], do: Mix.raise("invalid arguments")
    Mix.Task.run("loadpaths")
    Application.load(:groupher_server)

    case DeliveryAdmission.check() do
      {:ok, :disabled} when args == [] -> Mix.shell().info("email_delivery: disabled")
      {:ok, :disabled} -> Mix.raise("email_delivery: disabled")
      {:error, reason} -> Mix.raise("email_delivery: #{reason}")
    end
  end
end
