defmodule GroupherServerWeb.Schema.Monitor.Presentation do
  @moduledoc """
  共享 Findings 展示字段、自然日边界及组计数。

      发现及发生时间 -> 共享字段与组计数 -> Dash
  """
  use Absinthe.Schema.Notation

  enum :finding_status do
    value(:open)
    value(:resolved)
    value(:ignored)
  end

  enum :finding_sort do
    value(:recent)
    value(:occurrences)
    value(:ratio)
  end

  enum :finding_evaluation_status do
    value(:hit, as: "hit")
    value(:recovered, as: "recovered")
    value(:hold, as: "hold")
    value(:insufficient, as: "insufficient")
    value(:unavailable, as: "unavailable")
  end

  enum :finding_category do
    value(:ticket_sync)
    value(:command_confirmation)
    value(:mcp_input)
    value(:mcp_authorization)
    value(:api_server)
    value(:api_execution)
    value(:api_authorization)
    value(:api_performance)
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
    value(:requests)
    value(:decisions)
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

  object :monitor_finding_groups do
    field(:total, non_null(:integer))
    field(:groups, non_null(list_of(non_null(:monitor_period_count))))
  end
end
