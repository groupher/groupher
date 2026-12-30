defmodule GroupherServer.CMS.DocTree.Workflows.Import.Commit do
  @moduledoc """
  在单元事务内复核锁定事实并写入草稿、映射和回执。已提交的尝试直接恢复原回执。

      已校验执行键 -> 锁定任务与单元 -> 校验暂存和目标 -> 写入草稿与回执
  """

  require Logger

  alias GroupherServer.{CMS, Repo}
  alias CMS.DocTree.Workflows.Import.{Locks, Materialize, ReferenceScope, UnitWriter}
  alias CMS.Import.{Jobs, Mappings, Staging}

  def run(principal, key) do
    Repo.transact_result(fn ->
      case Jobs.lock_unit(principal, key) do
        {:ok, {:replay, receipt}} -> {:ok, receipt}
        {:ok, locked} -> commit(locked)
        {:error, _} = error -> error
      end
    end)
  end

  defp commit(locked) do
    %{job: job, attempt: attempt, actor: actor} = locked

    with {:ok, rows, operations} <- checked(:operations, operations(locked)),
         {:ok, bodies} <- checked(:staging, Staging.lock_ready(job, attempt)),
         {:ok, scope} <- checked(:references, ReferenceScope.prepare(locked, operations)),
         {:ok, targets, trees} <- checked(:targets, Locks.targets(locked, scope.targets)),
         {:ok, states} <-
           checked(:articles, Locks.articles(locked, operations, scope.rows, trees)),
         {:ok, bindings} <- checked(:mappings, Mappings.lock_unit(job, targets, operations)),
         {:ok, unit} <-
           checked(
             :materialize,
             Materialize.build(locked.dataset, rows, trees, states, bindings, bodies, scope.rows)
           ),
         {:ok, result} <-
           checked(:writer, UnitWriter.run(job, actor, operation_ref(locked), unit)) do
      checked(
        :finish,
        Jobs.finish_unit(%{locked | targets: targets}, receipt(locked, targets, result))
      )
    end
  end

  defp checked(stage, {:error, reason} = error) do
    code =
      case reason do
        value when is_atom(value) -> value
        %Ecto.Changeset{} -> :changeset
        %{__struct__: CMS.Gate.Decision} -> :gate_denied
        _ -> :domain_error
      end

    Logger.warning("docs_import_commit stage=#{stage} outcome=denied reason=#{code}")
    error
  end

  defp checked(_, result), do: result

  defp operations(%{plan: plan, unit: unit, targets: targets}) do
    keys = MapSet.new(unit["targetKeys"])
    selected = MapSet.new(targets, & &1.target_key)

    if keys == selected and MapSet.size(keys) == length(targets) and
         MapSet.size(keys) > 0 and plan["conflicts"] == [] do
      rows = Enum.filter(plan["operations"], &MapSet.member?(keys, &1["targetKey"]))
      rows = Enum.reject(rows, &(&1["operation"] == "removalCandidate"))
      {:ok, rows, Enum.reject(rows, &(&1["decision"] == "skip"))}
    else
      {:error, :import_intent_conflict}
    end
  end

  # 一个确认命令可能派发多个单元，历史事件和失效意图分别使用单元身份。
  defp operation_ref(%{job: job, attempt: attempt}) do
    identity = [job.hash_id, attempt.plan_revision, attempt.unit_id, attempt.command_id]

    <<first::48, _::4, middle::12, _::2, last::62, _::binary>> =
      :crypto.hash(:sha256, Jason.encode!(identity))

    Ecto.UUID.load!(<<first::48, 8::4, middle::12, 2::2, last::62>>)
  end

  defp receipt(locked, targets, result) do
    collections =
      Map.new(targets, fn target ->
        revision = Map.fetch!(result.collections, target.collection_id)
        {target.target_key, %{"collectionId" => target.collection_id, "treeRevision" => revision}}
      end)

    articles =
      Map.new(result.articles, fn {id, work} ->
        {id, %{"workingCopyId" => work.id, "revision" => work.revision}}
      end)

    %{
      "jobId" => locked.job.hash_id,
      "planRevision" => locked.attempt.plan_revision,
      "unitId" => locked.attempt.unit_id,
      "attempt" => locked.attempt.attempt,
      "commandId" => locked.attempt.command_id,
      "collections" => collections,
      "articles" => articles
    }
  end
end
