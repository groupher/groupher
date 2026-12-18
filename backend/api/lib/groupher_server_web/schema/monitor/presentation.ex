defmodule GroupherServerWeb.Schema.Monitor.Presentation do
  @moduledoc """
  共享 Findings 展示字段、自然日边界及组计数。

      发现及发生时间 -> 共享字段与组计数 -> Dash
  """
  use Absinthe.Schema.Notation

  enum :finding_category do
    value(:ticket_sync)
    value(:command_confirmation)
    value(:mcp_input)
    value(:mcp_authorization)
    value(:other)
  end

  enum :finding_severity do
    value(:warning)
    value(:high)
  end

  enum :finding_impact_unit do
    value(:tickets)
    value(:commands)
    value(:calls)
    value(:occurrences)
  end

  object :finding_impact do
    field(:count, :integer)
    field(:unit, non_null(:finding_impact_unit))
    field(:unknown, non_null(:boolean))
  end

  input_object :monitor_periods do
    field(:tomorrow, non_null(:datetime))
    field(:today, non_null(:datetime))
    field(:yesterday, non_null(:datetime))
    field(:week, non_null(:datetime))
    field(:month, non_null(:datetime))
  end

  enum :monitor_period do
    value(:today)
    value(:yesterday)
    value(:past_week)
    value(:past_month)
    value(:earlier)
    value(:unknown)
  end

  object :monitor_period_count do
    field(:period, non_null(:monitor_period))
    field(:count, non_null(:integer))
  end
end
