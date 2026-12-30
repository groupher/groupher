defmodule GroupherServerWeb.ImportContract do
  @moduledoc """
  将 CMS 导入结果转换为用户任务视图或受信服务回执。
  用户视图只展示公开计划，引用问题仅保留来源稳定键。
  服务领取和计划回调按操作返回执行资料，错误统一映射为外部代码和重试标记。

      Import resolver -> ImportContract.projection -> ImportJob
      Import controller -> ImportContract.callback -> Worker
  """

  @errors %{
    import_input_invalid: 400,
    import_service_principal_invalid: 401,
    import_forbidden: 403,
    import_job_not_found: 404,
    import_attempt_unknown: 409,
    import_attempt_stale: 409,
    import_intent_conflict: 409,
    import_job_not_ready: 409,
    import_proof_invalid: 409,
    import_quota_exceeded: 429,
    import_dispatch_unavailable: 503
  }

  # 锁内复核、目录校验及正文写入拒绝均需重新规划。基础设施故障仍允许重试。
  @writer_conflicts ~w(
    invalid_import_unit invalid_doc_identity invalid_doc_lifecycle invalid_doc_workspace
    invalid_docs_collection invalid_docs_site invalid_docs_tree_staging docs_tree_changed
    duplicate_tree_identity invalid_tree_input invalid_public_node invalid_tree_parent
    invalid_queue_versions queue_version_conflict queue_version_exhausted queue_not_found
    invalid_operation_ref binding_scope_mismatch binding_instance_conflict
    binding_instance_closed binding_instance_unverified article_not_found public_conflict
    scope_occupied revision_conflict working_copy_not_found working_copy_body_not_found
    working_copy_thread_fields_not_found invalid_working_copy invalid_content invalid_tag
    invalid_cover_edit invalid_asset_refs invalid_body_document invalid_body invalid_ast
    too_large history_identity_mismatch invalid_history_event doc_image_unavailable
    invalid_changeset
  )a
  @domain_errors Map.merge(Map.new(@writer_conflicts, &{&1, :import_intent_conflict}), %{
                   transaction_required: :import_dispatch_unavailable,
                   event_hub_disabled: :import_dispatch_unavailable,
                   queue_initialization_failed: :import_dispatch_unavailable,
                   permission_denied: :import_forbidden,
                   import_actor_not_found: :import_job_not_found,
                   import_community_invalid: :import_input_invalid
                 })

  def projection(job) do
    %{
      job_id: job.job_id,
      status: to_string(job.status),
      plan_revision: job.plan_revision,
      expires_at: timestamp(job.expires_at),
      progress: external(job.progress),
      source_collections: job.source_collections,
      plan: public_plan(job.plan),
      targets: external(job.targets),
      error_code: job.error_code && to_string(job.error_code),
      retry_generation: job.retry_generation,
      retryable: job.retryable,
      actions: Enum.map(job.actions, &camel/1)
    }
  end

  defp public_plan(%{"conflicts" => conflicts} = plan) do
    issues =
      Enum.map(conflicts, fn
        %{"reference" => reference} = issue when is_map(reference) ->
          Map.put(
            issue,
            "reference",
            Map.take(reference, ~w(sourceCollectionKey nodeKey contentKey))
          )

        issue ->
          issue
      end)

    %{plan | "conflicts" => issues}
  end

  defp public_plan(plan), do: plan

  def callback(%{claimed: claimed, source: source, expires_at: expires_at}) do
    %{claimed: claimed, source: external(source), expiresAt: timestamp(expires_at)}
  end

  def callback(%{claimed: true, references: references} = unit) do
    %{
      claimed: true,
      expiresAt: timestamp(unit.expires_at),
      planDigest: unit.plan_digest,
      datasetDigest: unit.dataset_digest,
      datasetRef: unit.dataset_ref,
      references: references
    }
  end

  def callback(%{plan: plan, payload: payload, plan_digest: digest, dataset_ref: ref})
      when is_binary(payload) do
    %{plan: plan, payload: payload, planDigest: digest, datasetRef: ref}
  end

  def callback(%{"jobId" => _, "unitId" => _} = receipt), do: receipt
  def callback(%{job_id: _, unit_id: _, counts: _} = unit), do: external(unit)
  def callback(%{job_id: _} = job), do: job |> projection() |> external()

  def callback(%{artifact_ref: ref, source_key: key, expires_at: expires_at}) do
    %{artifactRef: ref, sourceKey: key, expiresAt: timestamp(expires_at)}
  end

  def error(reason) do
    domain = domain_code(reason)
    code = Map.get(@domain_errors, domain, domain)
    {Map.fetch!(@errors, code), Atom.to_string(code), code == :import_dispatch_unavailable}
  end

  @doc "仅返回已登记的领域错误，禁止将任意异常或附加数据写入日志。"
  def domain_code(%Ecto.Changeset{valid?: false}), do: :invalid_changeset
  def domain_code(%{reason: reason}), do: domain_code(reason)
  def domain_code({:queue_version_conflict, _, _}), do: :queue_version_conflict
  def domain_code({reason, _}), do: domain_code(reason)

  def domain_code(reason)
      when is_map_key(@domain_errors, reason) or is_map_key(@errors, reason) do
    reason
  end

  def domain_code(_), do: :import_dispatch_unavailable

  defp timestamp(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp timestamp(value) when is_binary(value), do: value

  defp external(%DateTime{} = value), do: timestamp(value)
  defp external(value) when is_list(value), do: Enum.map(value, &external/1)

  defp external(value) when is_map(value) do
    Map.new(value, fn
      {:plan, plan} -> {"plan", plan}
      {:source_collections, collections} -> {"sourceCollections", collections}
      {key, item} -> {camel(key), external(item)}
    end)
  end

  defp external(value), do: value

  defp camel(key) do
    case String.split(to_string(key), "_") do
      [first | rest] -> first <> Enum.map_join(rest, &String.capitalize/1)
    end
  end
end
