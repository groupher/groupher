defmodule GroupherServer.EventHub.Listener do
  @moduledoc """
  单项与批量回调。批量结果以领取身份关联，执行层负责验证覆盖。

      工作身份 -> handle / handle_batch -> 分项结果
  """
  alias GroupherServer.EventHub
  alias EventHub.{Event, Meta}

  @type target :: {atom(), [pos_integer() | String.t()]}
  @type claim :: %{identity: String.t(), generation: pos_integer()}
  @type progress :: %{identity: String.t(), generation: pos_integer(), requested: pos_integer()}
  @type input ::
          %{event: Event.t(), meta: Meta.t(), claim: claim()}
          | %{target: target(), claim: progress()}
  @type failure :: {:retry | :failed, atom()}
  @type success :: :completed | {:covered, pos_integer()}
  @type result :: {:ok, success()} | {:error, failure()}
  @type report :: %{claim: claim(), result: result()}

  @callback handle(Event.t(), Meta.t()) :: result()
  @callback handle(target(), progress()) :: result()
  @callback handle_source_batch([Event.t()]) :: {:ok, map()} | {:error, term()}
  @callback handle_batch([input()]) :: {:ok, [report()]} | {:error, failure()}
  @callback merge_key(Event.t()) :: target()
  @callback verify_handoff(Event.t(), Meta.t()) :: {:ok, :registered} | {:error, term()}
  @callback work_keys(Event.t()) :: [{:target | :scope, target()}]
  @optional_callbacks handle: 2,
                      handle_batch: 1,
                      handle_source_batch: 1,
                      merge_key: 1,
                      work_keys: 1,
                      verify_handoff: 2

  @doc "逐项关联完整领取身份。重复、缺失、外来或错误代次均拒绝整批。"
  def correlate(inputs, reports)
      when is_list(inputs) and is_list(reports) and length(inputs) == length(reports) do
    claims = for %{claim: claim} <- inputs, do: claim
    by_claim = for %{claim: claim, result: result} <- reports, into: %{}, do: {claim, result}

    if map_size(by_claim) == length(inputs) and length(claims) == length(inputs) and
         MapSet.new(claims) == MapSet.new(Map.keys(by_claim)) do
      {:ok, Enum.map(inputs, &{&1, Map.fetch!(by_claim, &1.claim)})}
    else
      {:error, :invalid_report}
    end
  end

  def correlate(_, _), do: {:error, :invalid_report}

  @doc "确认必须推进已捕获代次，不能以稍后的请求代替本批真实覆盖。"
  def coverage(applied, captured, current, covered)
      when is_integer(applied) and is_integer(captured) and is_integer(current) and
             is_integer(covered) and applied >= 0 and applied < covered and covered <= captured and
             captured <= current do
    {:ok, :valid}
  end

  def coverage(_, _, _, _), do: {:error, :invalid_coverage}

  @doc "目标由稳定类型及有序维度组成，限制键大小。"
  def target({type, parts} = target)
      when is_atom(type) and type not in [nil, true, false] and is_list(parts) and
             length(parts) in 1..8 do
    if Enum.all?(parts, &dimension?/1), do: {:ok, target}, else: {:error, :invalid_target}
  end

  def target(_), do: {:error, :invalid_target}

  defp dimension?(n) when is_integer(n), do: n in 1..9_223_372_036_854_775_807

  defp dimension?(s) when is_binary(s) do
    byte_size(s) in 1..128 and String.valid?(s) and String.trim(s) != ""
  end

  defp dimension?(_), do: false
end
