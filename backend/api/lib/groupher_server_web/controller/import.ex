defmodule GroupherServerWeb.Controller.Import do
  @moduledoc """
  处理受信 Import 服务的回调。归档授权使用委托用户解析社区公开标识。
  对暂存批次核对请求字节数，图片单独读取二进制请求体。
  CMS 负责验证任务归属、执行实例和重放条件。

      Worker -> Import.claim -> CMS.claim_doc_import -> ImportContract.callback
      Worker -> Import.stage -> CMS.stage_doc_import -> 单元暂存回执
  """

  use GroupherServerWeb, :controller
  require Logger

  alias GroupherServer.{CMS, FrontDesk}
  alias GroupherServerWeb.{Context, ImportContract}

  @identity %{
    "jobId" => :job_id,
    "phase" => :phase,
    "attempt" => :attempt,
    "instanceId" => :instance_id
  }
  @unit %{"planRevision" => :plan_revision, "unitId" => :unit_id}
  @execution Map.merge(@unit, %{"planDigest" => :plan_digest, "datasetDigest" => :dataset_digest})
  @asset_keys %{
    "targetKey" => :target_key,
    "contentKey" => :content_key,
    "assetKey" => :asset_key
  }
  @max_image 10 * 1024 * 1024
  @stage Map.put(@execution, "items", :items)
  @upload %{"communityRef" => :community_ref, "sourceKey" => :source_key}
  @archive %{
    "communityId" => :community_id,
    "actorId" => :actor_id,
    "sourceKey" => :source_key,
    "artifactRef" => :artifact_ref,
    "digest" => :digest,
    "expiresAt" => :expires_at,
    "proof" => :proof
  }
  @plan %{"jobId" => :job_id, "planRevision" => :plan_revision}
  @completion %{
    "manifest" => :manifest,
    "datasetRef" => :dataset_ref,
    "datasetDigest" => :dataset_digest,
    "completionProof" => :completion_proof,
    "sourceRevision" => :source_revision
  }
  @failure %{"errorCode" => :error_code, "retryable" => :retryable}

  def authorize_archive(conn, _) do
    with {:ok, _principal, %{user_actor: actor}} <- principal(conn),
         {:ok, input} <- input(conn, @upload),
         {:ok, :pass} <- validate_upload(input),
         {:ok, community} <- authorize_upload(input.community_ref, actor) do
      json(conn, %{communityId: community.id, actorId: actor.id, sourceKey: input.source_key})
    else
      {:error, reason} -> reject(conn, reason)
      _ -> reject(conn, :import_service_principal_invalid)
    end
  end

  defp validate_upload(%{community_ref: ref, source_key: key})
       when is_binary(ref) and byte_size(ref) == 35 and is_binary(key) and
              byte_size(key) in 1..128 do
    if Regex.match?(~r/\Acm_[0-9a-f]{32}\z/, ref) and
         Regex.match?(~r/\A[A-Za-z0-9_.-]{1,128}\z/, key) do
      {:ok, :pass}
    else
      {:error, :import_input_invalid}
    end
  end

  defp validate_upload(_), do: {:error, :import_input_invalid}

  defp authorize_upload(ref, actor) do
    with {:ok, community} <- FrontDesk.resolve_community({:ref, ref}, actor, []),
         {:ok, canonical} <- CMS.check_resource_access(actor, :import_docs, community) do
      {:ok, canonical}
    else
      _ -> {:error, :import_forbidden}
    end
  end

  def archive(conn, _) do
    handle(conn, @archive, fn principal, input ->
      with {:ok, archive} <- CMS.register_doc_import_archive(principal, input) do
        {:ok, Map.put(archive, :source_key, input.source_key)}
      end
    end)
  end

  def plan(conn, _), do: handle(conn, @plan, &CMS.doc_import_plan/2)
  def claim(conn, _), do: handle(conn, {:attempt, %{}}, &CMS.claim_doc_import/2)
  def complete(conn, _), do: handle(conn, {:attempt, @completion}, &CMS.complete_doc_import/2)
  def fail(conn, _), do: handle(conn, {:attempt, @failure}, &CMS.fail_doc_import/2)

  def resume(conn, _), do: handle(conn, {:execution, @execution}, &CMS.resume_doc_import/2)

  def apply(conn, _) do
    with {:ok, principal, _} <- apply_step(:principal, fn -> principal(conn) end),
         {:ok, input} <- apply_step(:execution, fn -> input(conn, {:execution, @execution}) end),
         {:ok, result} <- apply_step(:commit, fn -> CMS.apply_doc_import(principal, input) end) do
      apply_step(:receipt, fn -> json(conn, ImportContract.callback(result)) end)
    else
      {:error, reason} -> reject(conn, reason)
    end
  end

  # 使用 Endpoint 生成的请求 ID 关联阶段。只记录固定阶段、白名单错误码和耗时。
  defp apply_step(stage, operation) do
    started = System.monotonic_time(:millisecond)
    Logger.info("doc_import_apply stage=#{stage} outcome=start")

    result = operation.()
    elapsed = System.monotonic_time(:millisecond) - started

    case result do
      {:error, reason} ->
        {status, code, _} = ImportContract.error(reason)
        domain = ImportContract.domain_code(reason)

        Logger.warning(
          "doc_import_apply stage=#{stage} outcome=denied status=#{status} code=#{code} domain=#{domain} elapsed_ms=#{elapsed}"
        )

      _ ->
        Logger.info("doc_import_apply stage=#{stage} outcome=complete elapsed_ms=#{elapsed}")
    end

    result
  rescue
    exception ->
      Logger.error("doc_import_apply stage=#{stage} outcome=exception")
      reraise exception, __STACKTRACE__
  end

  def asset(conn, _) do
    with {:ok, principal, nil} <- principal(conn),
         {:ok, asset} <- asset_input(conn),
         {:ok, :pass} <- CMS.authorize_doc_import_asset_upload(principal, asset),
         {:ok, bytes, conn} <- read_body(conn, length: @max_image + 1),
         true <- byte_size(bytes) in 1..@max_image,
         {:ok, row} <- CMS.stage_doc_import_asset(principal, asset, bytes) do
      json(conn, %{
        assetKey: asset.asset_key,
        assetPublicRef: row.public_ref,
        digest: row.digest,
        sizeBytes: row.size_bytes
      })
    else
      {:ok, _, _} -> reject(conn, :import_service_principal_invalid)
      {:error, reason} -> reject(conn, reason)
      _ -> reject(conn, :import_input_invalid)
    end
  end

  defp asset_input(conn) do
    with "" <- conn.query_string,
         ["application/octet-stream"] <- get_req_header(conn, "content-type"),
         [header] <- get_req_header(conn, "x-import-asset"),
         true <- byte_size(header) in 1..4096,
         {:ok, body} when is_map(body) <- CMS.decode_doc_import_json(header, "asset"),
         {:ok, fields} <- keys({:execution, Map.merge(@execution, @asset_keys)}, body),
         {:ok, input} <- decode_fields(body, fields),
         asset = Map.take(input, Map.values(@asset_keys)),
         true <- Enum.all?(Map.values(asset), &(is_binary(&1) and &1 != "")) do
      {:ok, input}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def stage(conn, _) do
    handle(conn, {:execution, @stage}, fn principal, input ->
      with {:ok, bytes} <- Map.fetch(conn.assigns, :import_request_bytes),
           {:ok, items} <- stage_items(input.items) do
        CMS.stage_doc_import(principal, %{input | items: items} |> Map.put(:request_bytes, bytes))
      else
        _ -> {:error, :import_input_invalid}
      end
    end)
  end

  defp stage_items(items) when is_list(items) and length(items) in 1..4 do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, result} ->
      case stage_item(item) do
        {:ok, row} -> {:cont, {:ok, [row | result]}}
        _ -> {:halt, {:error, :import_input_invalid}}
      end
    end)
    |> case do
      {:ok, result} -> {:ok, Enum.reverse(result)}
      error -> error
    end
  end

  defp stage_items(_), do: {:error, :import_input_invalid}

  defp stage_item(%{"contentKey" => key, "sourceDigest" => digest} = item)
       when map_size(item) == 3 do
    identity = %{content_key: key, source_digest: digest}

    case item do
      %{"bodyBag" => bag} ->
        {:ok, Map.put(identity, :body_bag, bag)}

      %{"skipped" => %{"code" => code} = skip} when map_size(skip) == 1 ->
        {:ok, Map.put(identity, :skipped, %{code: code})}

      %{"failed" => %{"code" => code, "message" => message, "stage" => stage} = failure}
      when map_size(failure) == 3 ->
        {:ok, Map.put(identity, :failed, %{code: code, message: message, stage: stage})}

      _ ->
        {:error, :import_input_invalid}
    end
  end

  defp stage_item(_), do: {:error, :import_input_invalid}

  defp handle(conn, fields, operation) do
    with {:ok, principal, _} <- principal(conn),
         {:ok, input} <- input(conn, fields),
         {:ok, result} <- operation.(principal, input) do
      json(conn, ImportContract.callback(result))
    else
      {:error, reason} -> reject(conn, reason)
    end
  end

  defp reject(conn, reason) do
    {status, code, retryable} = ImportContract.error(reason)
    conn |> put_status(status) |> json(%{errorCode: code, retryable: retryable})
  end

  defp principal(conn) do
    with ["Bearer " <> _] <- get_req_header(conn, "authorization"),
         %{service_actor: actor} = context <- Context.build_context(conn),
         false <- Map.has_key?(context, :delegation_auth_failure),
         %{subject: "service:import", audience: "phoenix:import-api", scopes: scopes} <- actor,
         true <- MapSet.member?(scopes, "import:write"),
         {:ok, principal} <- CMS.build_import_service_principal(actor) do
      {:ok, principal, context[:delegated_actor]}
    else
      %{service_auth_failure: code} ->
        if code == GroupherServer.Auth.contract_service_jwks_unavailable() do
          {:error, :import_dispatch_unavailable}
        else
          {:error, :import_service_principal_invalid}
        end

      _ ->
        {:error, :import_service_principal_invalid}
    end
  end

  defp input(%{query_string: "", body_params: body} = conn, fields) when is_map(body) do
    with ["application/json" <> _] <- get_req_header(conn, "content-type"),
         {:ok, keys} <- keys(fields, body),
         true <- valid_size?(body) do
      decode_fields(body, keys)
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  defp input(_, _), do: {:error, :import_input_invalid}

  defp decode_fields(body, keys) do
    if Enum.sort(Map.keys(body)) == Enum.sort(Map.keys(keys)) do
      {:ok, Map.new(keys, fn {external, internal} -> {internal, Map.fetch!(body, external)} end)}
    else
      {:error, :import_input_invalid}
    end
  end

  defp keys({:attempt, fields}, %{"phase" => "analyze"}), do: {:ok, Map.merge(@identity, fields)}

  defp keys({:attempt, fields}, %{"phase" => "apply"}) do
    {:ok, @identity |> Map.merge(@unit) |> Map.merge(fields)}
  end

  defp keys({:execution, fields}, %{"phase" => "apply"}), do: {:ok, Map.merge(@identity, fields)}
  defp keys(fields, _) when is_map(fields), do: {:ok, fields}
  defp keys(_, _), do: {:error, :import_input_invalid}

  defp valid_size?(%{"manifest" => manifest}) do
    is_binary(manifest) and byte_size(manifest) in 1..2_097_152 and String.valid?(manifest)
  end

  defp valid_size?(_), do: true
end
