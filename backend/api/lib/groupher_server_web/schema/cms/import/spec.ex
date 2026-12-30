defmodule GroupherServerWeb.Schema.CMS.Import.Spec do
  @moduledoc """
  定义 Docs 导入任务、来源、目标选择和三方差异的 GraphQL 类型。
  任务计划提供比较摘要，详情按需返回上次同步、来源和本地三侧的状态、截断标记和内容。

      Import resolver -> ImportJob -> 计划摘要
      Import.difference -> DocImportDifference -> DocImportComparison -> DocImportDifferenceSide
  """

  use Helper.GqlSchemaSuite

  input_object :import_source_input do
    field(:platform, non_null(:string))
    field(:repo, :string)
    field(:branch, :string)
    field(:content_root, :string)
    field(:source_key, :string)
    field(:artifact_ref, :string)
  end

  input_object :import_new_collection_input do
    field(:name, non_null(:string))
    field(:slug, non_null(:string))
    field(:request_key, non_null(:id))
  end

  input_object :import_target_input do
    field(:target_key, non_null(:string))
    field(:source_collection_keys, non_null(list_of(non_null(:string))))
    field(:existing_collection_id, :id)
    field(:new_collection_spec, :import_new_collection_input)
  end

  input_object :import_decision_input do
    field(:target_key, non_null(:string))
    field(:content_key, :string)
    field(:source_collection_key, :string)
    field(:node_key, :string)
    field(:action, non_null(:string))
  end

  object :doc_import_difference do
    field(:article_title, non_null(:doc_import_comparison))
    field(:body, non_null(:doc_import_comparison))
    field(:navigation, non_null(:doc_import_comparison))
    field(:assets, non_null(:doc_import_comparison))
  end

  object :doc_import_comparison do
    field(:base, non_null(:doc_import_difference_side))
    field(:source, non_null(:doc_import_difference_side))
    field(:local, non_null(:doc_import_difference_side))
  end

  object :doc_import_difference_side do
    field(:status, non_null(:string))
    field(:truncated, non_null(:boolean))
    field(:value, :json)
  end

  object :doc_import_source do
    field(:connection_id, non_null(:id))
    field(:platform, non_null(:string))
    field(:repo, :string)
    field(:branch, :string)
    field(:content_root, :string)
    field(:source_key, :string)
    field(:status, non_null(:string))
    field(:version, non_null(:string))
    field(:actions, non_null(list_of(non_null(:string))))
    field(:mappings, non_null(list_of(non_null(:doc_import_source_mapping))))
  end

  object :doc_import_source_mapping do
    field(:source_collection_key, non_null(:string))
    field(:collection_id, non_null(:id))
    field(:collection_slug, non_null(:string))
    field(:source_revision, :string)
    field(:synced_at, :string)
  end

  object :import_job do
    field(:job_id, non_null(:id))
    field(:status, non_null(:string))
    field(:plan_revision, non_null(:integer))
    field(:expires_at, non_null(:string))
    field(:progress, non_null(:json))
    field(:source_collections, non_null(list_of(non_null(:json))))
    field(:plan, :json)
    field(:targets, non_null(list_of(non_null(:json))))
    field(:error_code, :string)
    field(:retry_generation, :string)
    field(:retryable, non_null(:boolean))
    field(:actions, non_null(list_of(non_null(:string))))
  end
end
