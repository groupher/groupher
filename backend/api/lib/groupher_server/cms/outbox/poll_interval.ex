defmodule GroupherServer.CMS.Outbox.PollInterval do
  @moduledoc """
  两个派发器的空闲轮询间隔。连续空批逐次翻倍，最多等待 4 秒。

      Dispatcher / InteractionDispatcher -> PollInterval -> 下一次空批等待
  """

  @max_idle_ms 4_000

  @doc "计算下一次空批等待时间，单位为毫秒。"
  def next_empty(interval_ms), do: min(interval_ms * 2, @max_idle_ms)
end
