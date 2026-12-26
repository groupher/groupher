defmodule GroupherServer.Subs.Config do
  @moduledoc """
  新本人命令的隔离开关。现役读写入口仍由 CMS 持有。

      Subs -> Config -> 隔离开关
  """

  @doc "仅在显式隔离测试中启用。"
  def enabled? do
    Application.get_env(:groupher_server, :env) == :test and
      Application.get_env(:groupher_server, :subs_community_commands, false) == true
  end
end
