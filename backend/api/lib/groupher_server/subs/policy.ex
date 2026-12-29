defmodule GroupherServer.Subs.Policy do
  @moduledoc """
  只判断规则生效边界。来源授权、原绑定和私有关系由各自权威方另行核验。

      原发生 -> 当前起点 -> 规则资格
  """

  @doc "任一开关关闭、域代次不同或起点晚于发生时拒绝资格。"
  def eligible?(
        %{module_start: m, condition_start: c, channel_start: ch} = current,
        %{
          community_ref: ref,
          rule_boundary: boundary,
          post_generation: generation,
          post_enabled_from_boundary: start
        }
      )
      when is_integer(m) and is_integer(c) and is_integer(ch) and is_integer(boundary) do
    current.community_ref == ref and current.post_generation == generation and m == start and
      Enum.max([m, c, ch]) <= boundary and boundary <= current.boundary
  end

  def eligible?(_, _), do: false
end
