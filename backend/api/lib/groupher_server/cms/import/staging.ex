defmodule GroupherServer.CMS.Import.Staging do
  @moduledoc """
  以冻结计划中的执行单元为边界批量暂存。每次回调重新核对来源、授权及领取实例。

      服务回调 -> 复核执行键和计划 -> 持久化批次或恢复进度
  """

  alias GroupherServer.CMS
  alias CMS.Import.ServicePrincipal
  alias CMS.Import.Staging.{Input, Ready, Workflow}

  @doc "在单元提交事务中锁定并校验完整正文集合。"
  def lock_ready(job, attempt), do: Ready.lock_ready(job, attempt)

  @doc "整批提交。仅首次落库的条目改变计数，同一结果可安全重放。"
  def stage(principal, input) do
    with {:ok, principal} <- ServicePrincipal.authorize_import(principal),
         {:ok, key, rows} <- Input.stage(input) do
      Workflow.stage(principal, key, rows)
    end
  end

  @doc "查询当前单元的缺失正文，供同一实例或获准的新尝试接续。"
  def resume(principal, input) do
    with {:ok, principal} <- ServicePrincipal.authorize_import(principal),
         {:ok, key} <- Input.resume(input) do
      Workflow.resume(principal, key)
    end
  end
end
