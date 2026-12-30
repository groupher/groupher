defmodule GroupherServer.CMS.DocTree.Workflows.Import do
  @moduledoc """
  Docs 导入的单元提交入口。只接收服务身份和已领取的执行键。

      服务身份与执行键 -> 锁定单元或重放回执 -> 复核暂存及目标 -> 写入草稿与映射 -> 登记进度
  """

  alias GroupherServer.CMS
  alias CMS.DocTree.Workflows.Import.Commit
  alias CMS.Import.{ServicePrincipal, Staging}

  @doc "按冻结计划提交一个单元，重放返回保存的原始结果。"
  def apply(principal, input) do
    with {:ok, principal} <- ServicePrincipal.authorize_import(principal),
         {:ok, key} <- Staging.Input.resume(input) do
      Commit.run(principal, key)
    end
  end
end
