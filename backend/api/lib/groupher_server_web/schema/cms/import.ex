defmodule GroupherServerWeb.Schema.CMS.Import do
  @moduledoc """
  定义登录用户的社区导入查询和变更。集合选择属于目标计划。
  检查来源更新会创建任务，断开连接要求提供来源版本和命令标识。
  Worker 通过独立的内部 HTTP 回调推进尝试。

      GraphQL -> Authorize -> FrontDesk -> Import resolver -> CMS
  """

  use Helper.GqlSchemaSuite

  object :cms_import_queries do
    field :doc_import_difference, non_null(:doc_import_difference) do
      arg(:community, non_null(:string))
      arg(:job_id, non_null(:id))
      arg(:plan_revision, non_null(:integer))
      arg(:target_key, non_null(:string))
      arg(:source_collection_key, non_null(:string))
      arg(:node_key, non_null(:string))
      arg(:content_key, :string)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.difference/3)
    end

    field :doc_import_sources, non_null(list_of(non_null(:doc_import_source))) do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.sources/3)
    end

    field :import_job, non_null(:import_job) do
      arg(:community, non_null(:string))
      arg(:job_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.job/3)
    end
  end

  object :cms_import_mutations do
    field :check_doc_import_source, non_null(:import_job) do
      arg(:community, non_null(:string))
      arg(:connection_id, non_null(:id))
      arg(:version, non_null(:string))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.check_source/3)
    end

    field :disconnect_doc_import_source, non_null(:doc_import_source) do
      arg(:community, non_null(:string))
      arg(:connection_id, non_null(:id))
      arg(:version, non_null(:string))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.disconnect_source/3)
    end

    field :start_doc_import, non_null(:import_job) do
      arg(:community, non_null(:string))
      arg(:command_id, non_null(:id))
      arg(:source, non_null(:import_source_input))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.start/3)
    end

    field :cancel_doc_import, non_null(:import_job) do
      arg(:community, non_null(:string))
      arg(:job_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.cancel/3)
    end

    field :retry_doc_import, non_null(:import_job) do
      arg(:retry_generation, non_null(:string))
      arg(:community, non_null(:string))
      arg(:job_id, non_null(:id))
      arg(:command_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.retry/3)
    end

    field :confirm_doc_import, non_null(:import_job) do
      arg(:community, non_null(:string))
      arg(:job_id, non_null(:id))
      arg(:plan_revision, non_null(:integer))
      arg(:command_id, non_null(:id))
      arg(:decisions, non_null(list_of(non_null(:import_decision_input))))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.confirm/3)
    end

    field :select_doc_import_targets, non_null(:import_job) do
      arg(:community, non_null(:string))
      arg(:job_id, non_null(:id))
      arg(:plan_revision, non_null(:integer))
      arg(:targets, non_null(list_of(non_null(:import_target_input))))
      arg(:decisions, non_null(list_of(non_null(:import_decision_input))))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.Import.select/3)
    end
  end
end
