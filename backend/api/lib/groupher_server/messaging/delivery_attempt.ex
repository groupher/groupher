defmodule GroupherServer.Messaging.DeliveryAttempt do
  @moduledoc """
  MSG5.a 隔离合同：一次冻结尝试的发送门槛与受理裁决。

  调用方须在同一串行化边界读取当前尝试、复核整包并提交领取，
  然后才可执行请求。模块本身不存储状态，也不调用供应商。
  本批不接受原键重试：尚无核实过的供应商幂等与在途请求保证。
  """

  @enforce_keys [:identity, :items, :owner, :request_ref]
  defstruct @enforce_keys ++ [state: :unknown, started: false, outcome: nil]

  @doc """
  领取唯一首次调用。调用方须证明整包仍归属该尝试、当前渠道允许、
  逐项授权与披露连续，并核对不可变请求（包括目标）。
  """
  def start(
        %__MODULE__{
          state: :unknown,
          started: false,
          outcome: nil,
          owner: owner,
          request_ref: request_ref
        } = attempt,
        %{
          owner: owner,
          request_ref: request_ref,
          items: items,
          channel_enabled: true,
          continuous_eligibility: true,
          first_call_valid: true
        }
      )
      when items != [] and items == attempt.items do
    {:ok, %{attempt | started: true}}
  end

  def start(%__MODULE__{}, _evidence), do: {:error, :reconcile_only}

  @doc """
  应用按渠道、供应商账户、请求键和尝试代次唯一关联的观察。
  查询查无记录也只允许继续对账。只有原键最终且永久封闭的
  未受理证明才能释放；释放后须另行重验项目。
  """
  def observe(%__MODULE__{identity: identity} = attempt, {identity, observation}) do
    {:ok, apply_observation(attempt, observation)}
  end

  def observe(%__MODULE__{}, _event), do: {:error, :attempt_mismatch}

  defp apply_observation(%{state: state} = attempt, _observation)
       when state in [:confirmed, :released],
       do: attempt

  defp apply_observation(attempt, {:accepted, reference})
       when is_binary(reference) and reference != "" do
    %{attempt | state: :confirmed, outcome: {:accepted, reference}}
  end

  defp apply_observation(attempt, {:never_accepted, :key_permanently_closed}) do
    %{attempt | state: :released, outcome: :key_permanently_closed}
  end

  defp apply_observation(attempt, {:rate_limited, retry_after_seconds})
       when is_integer(retry_after_seconds) and retry_after_seconds >= 0 do
    %{attempt | outcome: {:rate_limited, retry_after_seconds}}
  end

  defp apply_observation(attempt, observation)
       when observation in [:permanent_rejection, :credentials_expired, :response_lost] do
    %{attempt | outcome: observation}
  end

  defp apply_observation(attempt, :not_found), do: attempt
  defp apply_observation(attempt, _unrecognized), do: %{attempt | outcome: :unclassified}
end
