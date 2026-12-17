defmodule GroupherServer.Observer.Mcp.Feedback do
  @moduledoc """
  校验托管 Worker 的反馈归属，按小时限频并对同调用去重。

      Worker 服务身份 -> 调用归属 -> 主体配额事务 -> Feedback
  """
  import Ecto.Query

  alias GroupherServer.{Observer, Repo}
  alias Observer.Mcp.Model.{Call, Feedback, FeedbackQuota}

  @category "missing_capability"
  @limit 10

  @doc "校验可信调用摘要并保存一条反馈，重复发送返回已有结果。"
  def record(%{"call_id" => id, "feedback_subject" => subject, "category" => @category})
      when is_binary(id) and is_binary(subject) and byte_size(subject) == 64 do
    with {:ok, id} <- Ecto.UUID.cast(id),
         true <- Regex.match?(~r/\A[a-f0-9]{64}\z/, subject) do
      now = DateTime.utc_now(:second)
      Repo.transact(fn -> record_in_transaction(id, subject, now) end)
    else
      _ -> {:error, :invalid_feedback}
    end
  end

  def record(_), do: {:error, :invalid_feedback}

  @doc "清理长期没有收到新反馈的主体配额。"
  def prune(cutoff, limit) do
    environment = Observer.Findings.Window.environment()

    pending =
      from(quota in FeedbackQuota,
        where: quota.environment == ^environment and quota.window_start < ^cutoff,
        order_by: quota.window_start,
        limit: ^limit,
        select: quota.subject
      )

    Repo.delete_all(
      from(quota in FeedbackQuota,
        where:
          quota.environment == ^environment and quota.subject in subquery(pending) and
            quota.window_start < ^cutoff
      )
    )

    {:ok, :pass}
  end

  defp record_in_transaction(id, subject, now) do
    cutoff = DateTime.add(now, -24, :hour)

    call =
      Repo.one(
        from(call in Call,
          where:
            call.call_id == ^id and call.environment == ^Observer.Findings.Window.environment(),
          select: {call.feedback_subject, call.occurred_at},
          lock: "FOR KEY SHARE"
        )
      )

    case call do
      nil ->
        {:error, :feedback_pending}

      {^subject, occurred_at} ->
        if DateTime.compare(occurred_at, cutoff) == :gt do
          put_feedback(id, subject, now)
        else
          {:error, :invalid_feedback}
        end

      _ ->
        {:error, :invalid_feedback}
    end
  end

  defp put_feedback(id, subject, now) do
    window = %{now | minute: 0, second: 0}

    with {:ok, quota} <-
           Repo.insert(
             %FeedbackQuota{
               environment: Observer.Findings.Window.environment(),
               subject: subject,
               window_start: window,
               used: 0
             },
             on_conflict: [set: [subject: subject]],
             conflict_target: [:environment, :subject],
             returning: true
           ) do
      now = DateTime.utc_now()
      window = %{now | minute: 0, second: 0, microsecond: {0, 0}}

      effective_window =
        if DateTime.after?(quota.window_start, window), do: quota.window_start, else: window

      write_once(id, quota, effective_window, now)
    end
  end

  defp write_once(id, quota, window, now) do
    used = if quota.window_start == window, do: quota.used, else: 0

    cond do
      Repo.exists?(
        from(feedback in Feedback,
          where: feedback.call_id == ^id and feedback.category == @category
        )
      ) ->
        {:ok, :duplicate}

      used >= @limit ->
        {:error, :feedback_rate_limited}

      true ->
        with {:ok, _} <-
               Repo.insert(%Feedback{call_id: id, category: @category, inserted_at: now}),
             {:ok, _} <-
               Ecto.Changeset.change(quota, window_start: window, used: used + 1) |> Repo.update() do
          {:ok, :accepted}
        end
    end
  end
end
