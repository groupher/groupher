defmodule GroupherServer.Accounts.Fans.Recovery do
  @moduledoc """
  关注恢复的受控准入。仅接受通过真实浏览器登录签发的管理主体。

      管理主体 -> EventHub 恢复准入 -> 关注原事件与当前关系
  """
  alias GroupherServer.{Accounts, EventHub, Repo}
  alias Accounts.Fans.{Delivery, Fact}
  alias EventHub.Model

  @doc """
  平台核验用户与会话后，限于关注来源。

  ## Examples

      Recovery.recovery_scope()
      # => :accounts_follow_retry
  """
  def recovery_scope, do: :accounts_follow_retry

  @doc """
  关注恢复不开放通用管理准入。

  ## Examples

      Recovery.admit(action, scope, identity)
      # => {:error, :unauthorized}
  """
  def admit(_, _, _), do: {:error, :unauthorized}

  @doc """
  保留原关注事件与工作项供恢复核对。

  ## Examples

      Recovery.retention(policy)
      # => {:ok, :retain}
  """
  def retention(_), do: {:ok, :retain}

  @doc """
  关注恢复不开放依赖变更。

  ## Examples

      Recovery.dependency(action, work, identity)
      # => {:error, :unauthorized}
  """
  def dependency(_, _, _), do: {:error, :unauthorized}

  @doc """
  仅允许重试来自关注来源的事件或工作项。

  ## Examples

      Recovery.authorize(:retry, %{work_type: :work_item}, item, identity)
  """
  def authorize(:retry, %{work_type: type}, row, _identity) when type in [:event, :work_item] do
    with {:ok, registry} <- EventHub.live_registry(:follow),
         {:ok, :authorized} <- check_source(row, registry) do
      {:ok, :authorized}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def authorize(_, _, _, _), do: {:error, :unauthorized}

  defp check_source(nil, _), do: {:ok, :authorized}

  defp check_source(row, registry) do
    with {:ok, event} <- source(row),
         %Model.Event{} = record <- Repo.get(Model.Event, event.id),
         {:ok, ^event} <- EventHub.verify_source(registry, record) do
      {:ok, :authorized}
    else
      _ -> {:error, :unauthorized}
    end
  end

  @doc """
  重试前重新核对原来源和当前关系资格。

  ## Examples

      Recovery.recoverable(scope, item)
  """
  def recoverable(_, row) do
    with {:ok, event} <- source(row),
         {:ok, _} <- Delivery.authorize(event.type, event.payload) do
      {:ok, :current}
    end
  end

  defp source(%Model.Event{handoff: nil} = source), do: Fact.verify(source)

  defp source(%Model.WorkItem{listener_key: "follow_notice"} = work) do
    with %Model.Event{
           dispatch_status: :dispatched,
           handoff: %{"listeners" => %{"follow_notice" => %{"items" => [key]}}}
         } = source <- Repo.get(Model.Event, work.event_id),
         {:ok, event} <- Fact.verify(source),
         true <- key == work.item_key,
         true <- key == Delivery.target_key(event.payload.recipient) do
      {:ok, event}
    else
      _ -> {:error, :invalid_source}
    end
  end

  defp source(_), do: {:error, :invalid_source}
end
