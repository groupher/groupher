defmodule GroupherServer.CMS.Import.Staging.Workflow do
  @moduledoc """
  在同一事务内校验单元领取状态、保存暂存结果和推进计数。恢复时核对未完成条目。

      已校验输入 -> 锁定单元 -> 保存批次或返回待处理键
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.{Jobs, Model.Job, Units}
  alias CMS.Import.Model.Job.Attempt
  alias CMS.Import.Staging.{Persist, Progress}

  def stage(principal, key, rows) do
    Repo.transact_result(fn ->
      with {:ok, job, attempt} <- admit(principal, key),
           {:ok, counts} <- Progress.current(job.progress, key.unit_id),
           {:ok, changes, replayed} <- Persist.prepare(job, key, rows),
           {:ok, :pass} <- Units.validate_deadline(job, attempt),
           {:ok, counts} <- commit(job, key, attempt, counts, changes) do
        {:ok,
         result(key, counts)
         |> Map.put(:staged, Enum.map(changes, & &1.key))
         |> Map.put(:replayed, replayed)}
      end
    end)
  end

  def resume(principal, key) do
    Repo.transact_result(fn ->
      with {:ok, job, _attempt} <- admit(principal, key),
           {:ok, counts} <- Progress.current(job.progress, key.unit_id) do
        pending =
          Persist.scope(job, key)
          |> where([item], item.content_status == :pending)
          |> order_by([item], item.content_key)
          |> select([item], item.content_key)
          |> Repo.all()

        if length(pending) == counts["pending"] do
          {:ok, Map.put(result(key, counts), :pending_keys, pending)}
        else
          {:error, :import_intent_conflict}
        end
      end
    end)
  end

  defp admit(principal, key) do
    case Jobs.lock_unit(principal, key) do
      {:ok, %{job: job, attempt: attempt}} ->
        {:ok, job, attempt}

      {:ok, {:replay, _receipt}} ->
        # 单元提交已消费暂存，只能恢复已保存的提交回执。
        {:error, :import_job_not_ready}

      {:error, _} = error ->
        error
    end
  end

  defp commit(_job, _key, _attempt, counts, []), do: {:ok, counts}

  defp commit(%Job{status: :processing} = job, key, %Attempt{status: :claimed}, _, changes) do
    with {:ok, progress} <- Progress.advance(job.progress, key.unit_id, changes),
         counts = progress["units"][key.unit_id],
         {:ok, :pass} <- Persist.write(job, key, changes),
         {:ok, :pass} <- check_terminal(job, key, counts),
         {:ok, _} <- Jobs.update(job, %{progress: progress}) do
      {:ok, counts}
    end
  end

  defp commit(_, _, _, _, _), do: {:error, :import_job_not_ready}

  defp check_terminal(_job, _key, %{"pending" => pending}) when pending > 0, do: {:ok, :pass}

  defp check_terminal(job, key, counts) do
    actual =
      Persist.scope(job, key)
      |> group_by([item], item.content_status)
      |> select([item], {item.content_status, count(item.id)})
      |> Repo.all()
      |> Map.new()

    if Enum.all?([:pending, :ready, :failed, :skipped], fn status ->
         Map.get(actual, status, 0) == counts[Atom.to_string(status)]
       end) do
      {:ok, :pass}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp result(key, counts) do
    Map.merge(Map.take(key, [:job_id, :plan_revision, :unit_id, :attempt]), %{counts: counts})
  end
end
