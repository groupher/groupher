defmodule GroupherServer.Subs.Config do
  @moduledoc """
  新本人命令的隔离开关。现役读写入口仍由 CMS 持有。

      Subs -> Config -> 隔离开关
  """

  @doc "仅在显式联合测试中允许公开 Post 的资源发生和站内匹配。"
  def resource_enabled? do
    enabled?() and Application.get_env(:groupher_server, :post_resource_joint, false) and
      Application.get_env(:groupher_server, :post_publication_joint, false) and
      Application.get_env(:groupher_server, :post_comment_joint, false)
  end

  @doc "仅在显式隔离测试中启用。"
  def enabled? do
    Application.get_env(:groupher_server, :env) == :test and
      Application.get_env(:groupher_server, :subs_community_commands, false) == true
  end

  @doc "必须额外显式开启的话题隔离入口。"
  def topics_enabled? do
    enabled?() and Application.get_env(:groupher_server, :isolated_topic_commands, false) == true
  end
end
