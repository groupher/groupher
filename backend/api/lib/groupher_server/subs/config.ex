defmodule GroupherServer.Subs.Config do
  @moduledoc """
  公开 Post 站内受控装配和本人命令的开关。

      Subs -> Config -> 启动快照或原联合夹具
  """

  @doc "确认启动快照是否拥有公开 Post 订阅站内交付的写权。"
  def live? do
    match?({:ok, _}, GroupherServer.EventHub.live_registry(:post_subscriptions))
  end

  @doc "由受控启动快照或原联合夹具启用 Post 首发接线。"
  def publication_enabled? do
    live?() or
      (test_build?() and Application.get_env(:groupher_server, :post_publication_joint, false))
  end

  @doc "在受控作用域或显式联合夹具中允许公开 Post 的站内资源交付。"
  def resource_enabled? do
    live?() or
      (fixture_enabled?() and publication_enabled?() and
         Application.get_env(:groupher_server, :post_resource_joint, false) and
         Application.get_env(:groupher_server, :post_comment_joint, false))
  end

  @doc "确认本人命令是否拥有社区订阅写权。"
  def enabled? do
    live?() or fixture_enabled?()
  end

  defp fixture_enabled? do
    test_build?() and
      Application.get_env(:groupher_server, :subs_community_commands, false) == true
  end

  @doc "必须额外显式开启的话题隔离入口。"
  def topics_enabled? do
    match?({:ok, %{post_topics: true}}, GroupherServer.EventHub.live_registry(:post_subscriptions)) or
      (fixture_enabled?() and
         Application.get_env(:groupher_server, :isolated_topic_commands, false) == true)
  end

  defp test_build?, do: Application.get_env(:groupher_server, :env) == :test
end
