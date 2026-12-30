defmodule GroupherServer.CMS.Import.Staging.Ready do
  @moduledoc """
  提交事务内按冻结计划核对完整暂存，拒绝遗漏、异常及异文。

      冻结计划 -> 锁定暂存条目 -> 核验完整性后交给写入器
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Command.IntentCodec
  alias CMS.Import.{Datasets, Plans}
  alias CMS.Import.Model.Job
  alias CMS.Import.Model.Job.{Attempt, Body}
  alias CMS.Import.Staging.{Input, Persist, Progress}

  def lock_ready(%Job{} = job, %Attempt{} = attempt) do
    with true <- Repo.in_transaction?(),
         true <- attempt.job_id == job.id and attempt.plan_revision == job.plan_revision,
         true <- attempt.phase == "apply" and attempt.status == :claimed,
         {:ok, {plan, _}} <- Plans.frozen(job),
         {:ok, {dataset, _}} <- Datasets.read(job),
         {:ok, expected} <- expected(plan, dataset, attempt.unit_id),
         {:ok, counts} <- Progress.current(job.progress, attempt.unit_id),
         true <- counts["ready"] == map_size(expected) and counts["total"] == map_size(expected),
         {:ok, items} <- lock_items(job, attempt, expected),
         {:ok, bodies} <- lock_bodies(job, items) do
      verify(items, bodies)
    else
      false -> {:error, :import_job_not_ready}
      {:error, _} = error -> error
    end
  end

  def lock_ready(_, _), do: {:error, :import_input_invalid}

  defp expected(plan, dataset, unit_id) do
    with [%{"targetKeys" => keys}] <- Enum.filter(plan["units"], &(&1["unitId"] == unit_id)),
         true <- plan["conflicts"] == [] do
      targets = MapSet.new(keys)
      sources = Map.new(dataset["contents"], &{&1["contentKey"], &1["sourceDigest"]})

      writes =
        for op <- plan["operations"],
            MapSet.member?(targets, op["targetKey"]),
            op["contentDecision"] in ["create", "update"],
            op["decision"] != "skip",
            into: %{} do
          key = op["contentKey"]
          {key, sources[key]}
        end

      if Enum.all?(writes, fn {key, digest} -> is_binary(key) and is_binary(digest) end) do
        {:ok, writes}
      else
        {:error, :import_intent_conflict}
      end
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp lock_items(job, attempt, expected) do
    items =
      Persist.scope(job, attempt)
      |> order_by([item], item.content_key)
      |> lock("FOR UPDATE")
      |> Repo.all()

    found = Map.new(items, &{&1.content_key, &1.source_digest})

    cond do
      length(items) != map_size(expected) or found != expected ->
        {:error, :import_intent_conflict}

      Enum.any?(items, &(&1.content_status != :ready)) ->
        {:error, :import_job_not_ready}

      true ->
        {:ok, items}
    end
  end

  defp lock_bodies(_job, []), do: {:ok, %{}}

  defp lock_bodies(job, items) do
    ids = Enum.map(items, & &1.id)

    bodies =
      Repo.all(
        from(body in Body,
          where: body.job_id == ^job.id and body.job_item_id in ^ids,
          order_by: body.job_item_id,
          lock: "FOR UPDATE"
        )
      )

    if length(bodies) == length(ids) do
      {:ok, Map.new(bodies, &{&1.job_item_id, &1})}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp verify(items, bodies) do
    Enum.reduce_while(items, {:ok, %{}}, fn item, {:ok, result} ->
      with %Body{} = body <- bodies[item.id],
           {:ok, outcome} <- Input.body(body.body_bag),
           true <- outcome.size == body.body_size_bytes,
           true <- outcome.body_hash == item.body_hash and item.body_hash == body.body_hash,
           {:ok, digest} <- IntentCodec.digest_value(outcome),
           true <- digest == item.result_digest do
        {:cont, {:ok, Map.put(result, item.content_key, body.body_bag)}}
      else
        _ -> {:halt, {:error, :import_intent_conflict}}
      end
    end)
  end
end
