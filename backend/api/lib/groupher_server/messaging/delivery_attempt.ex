defmodule GroupherServer.Messaging.DeliveryAttempt do
  @moduledoc """
  MSG5.a 隔离合同：一次冻结尝试的发送门槛与受理裁决。

      frozen attempt -> first-call claim -> provider observation -> reconciliation

  调用方须在同一串行化边界读取当前尝试、复核整包并提交领取，
  然后才可执行请求。模块本身不存储状态，也不调用供应商。
  本批不接受原键重试：尚无核实过的供应商幂等与在途请求保证。
  """

  @enforce_keys [:identity, :items, :owner, :request_ref]
  defstruct @enforce_keys ++
              [state: :unknown, started: false, outcome: nil, message: nil, continuity: %{}]

  @doc """
  从已选定的整包构造不可变尝试。归属需由调用方同时提交。
  """
  def freeze(identity, items, owner, request_ref) do
    if valid_request?(identity, items, owner, request_ref) do
      {:ok, %__MODULE__{identity: identity, items: items, owner: owner, request_ref: request_ref}}
    else
      {:error, :invalid_attempt}
    end
  end

  @doc """
  领取唯一首次调用。调用方须证明整包仍归属该尝试、当前渠道允许、
  逐项授权与披露连续，并核对不可变请求（包括目标）。
  """
  def start(
        %__MODULE__{
          state: :unknown,
          started: false,
          outcome: nil,
          identity: identity,
          owner: owner,
          request_ref: request_ref
        } = attempt,
        %{
          identity: identity,
          owner: owner,
          request_ref: request_ref,
          items: items,
          channel_enabled: true,
          continuous_eligibility: true,
          first_call_valid: true
        }
      )
      when items == attempt.items do
    if valid_request?(identity, items, owner, request_ref) do
      {:ok, %{attempt | started: true}}
    else
      {:error, :reconcile_only}
    end
  end

  def start(%__MODULE__{}, _evidence), do: {:error, :reconcile_only}

  @doc """
  应用按渠道、供应商账户、请求键和尝试代次唯一关联的观察。
  查询查无记录也只允许继续对账。只有原键最终且永久封闭的
  未受理证明才能释放；释放后须另行重验项目。恢复后的本地记录
  可能没有首次领取标记，所以独立证实的终局仍可对账。
  受理时只保留状态，查询仍以原身份关联，不保留供应商原始回执。
  """
  def observe(%__MODULE__{identity: identity} = attempt, {identity, observation}) do
    if valid_identity?(identity) do
      {:ok, apply_observation(attempt, observation)}
    else
      {:error, :attempt_mismatch}
    end
  end

  def observe(%__MODULE__{}, _event), do: {:error, :attempt_mismatch}

  defp apply_observation(%{state: state} = attempt, _observation)
       when state in [:confirmed, :released] do
    attempt
  end

  defp apply_observation(attempt, {:accepted, reference}) do
    if valid_token?(reference) do
      %{attempt | state: :confirmed, outcome: :accepted}
    else
      %{attempt | outcome: :unclassified}
    end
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

  defp valid_request?(identity, items, owner, request_ref) do
    valid_identity?(identity) and valid_items?(items) and valid_token?(owner) and
      valid_token?(request_ref)
  end

  defp valid_identity?({:email, account, key, generation})
       when is_integer(generation) and generation > 0 do
    valid_token?(account) and valid_token?(key)
  end

  defp valid_identity?(_identity), do: false

  defp valid_token?(value) when is_binary(value) and byte_size(value) in 1..128 do
    Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/, value)
  end

  defp valid_token?(_value), do: false

  defp valid_items?([_ | _] = items) when is_list(items) do
    proper_positive_ids?(items) and MapSet.size(MapSet.new(items)) == length(items)
  end

  defp valid_items?(_items), do: false

  defp proper_positive_ids?([]), do: true

  defp proper_positive_ids?([id | rest]) when is_integer(id) and id > 0 do
    proper_positive_ids?(rest)
  end

  defp proper_positive_ids?(_items), do: false
end
