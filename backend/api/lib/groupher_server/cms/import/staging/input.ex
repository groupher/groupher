defmodule GroupherServer.CMS.Import.Staging.Input do
  @moduledoc """
  复核单元身份、批次容量、正文及不可变的结果摘要。

      单元执行键 -> 批次限额与正文检查 -> 规范化暂存输入
  """

  alias GroupherServer.CMS
  alias CMS.Artiment.BodyBag
  alias CMS.Command.IntentCodec
  alias CMS.Import.Dispatch

  @identity ~w(job_id phase attempt plan_revision unit_id)a
  @fields @identity ++ [:instance_id, :dataset_digest, :plan_digest]
  @body_keys ~w(json markdown html toc plainText digest bodyHash schemaVersion thumbnail)
  @max_body 5 * 1_024 * 1_024
  @max_request 6 * 1_024 * 1_024

  def resume(input) when is_map(input) and map_size(input) == length(@fields) do
    with true <- Map.has_key?(input, :instance_id),
         true <- Dispatch.valid_payload?(Map.take(input, @identity)),
         true <- input.phase == "apply",
         true <- digest?(input[:dataset_digest]) and digest?(input[:plan_digest]),
         true <- input.instance_id == instance(input) do
      {:ok, input}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def resume(_), do: {:error, :import_input_invalid}

  def stage(%{items: items, request_bytes: size} = input)
      when is_list(items) and length(items) in 1..4 and is_integer(size) and
             size in 1..@max_request do
    with {:ok, key} <- resume(Map.drop(input, [:items, :request_bytes])),
         {:ok, rows} <- collect(items),
         {:ok, encoded} <- Jason.encode(wire(key, items)),
         true <- byte_size(encoded) <= @max_request do
      {:ok, key, rows}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def stage(_), do: {:error, :import_input_invalid}

  defp wire(key, items) do
    %{
      jobId: key.job_id,
      phase: key.phase,
      attempt: key.attempt,
      planRevision: key.plan_revision,
      unitId: key.unit_id,
      instanceId: key.instance_id,
      datasetDigest: key.dataset_digest,
      planDigest: key.plan_digest,
      items: Enum.map(items, &wire_item/1)
    }
  end

  defp wire_item(item) do
    identity = %{contentKey: item.content_key, sourceDigest: item.source_digest}

    case item do
      %{body_bag: bag} -> Map.put(identity, :bodyBag, bag)
      %{skipped: skipped} -> Map.put(identity, :skipped, skipped)
      %{failed: failed} -> Map.put(identity, :failed, failed)
    end
  end

  defp instance(input) do
    "import-#{input.job_id}-apply-#{input.attempt}-#{input.plan_revision}-#{input.unit_id}"
  end

  defp digest?(value) when is_binary(value), do: Regex.match?(~r/\A[0-9a-f]{64}\z/, value)
  defp digest?(_), do: false

  defp collect(items) do
    Enum.reduce_while(items, {:ok, {MapSet.new(), []}}, fn item, {:ok, {keys, rows}} ->
      with %{content_key: key, source_digest: source} <- item,
           true <- map_size(item) == 3 and text?(key, 1_024) and digest?(source),
           false <- MapSet.member?(keys, key),
           {:ok, outcome} <- outcome(item),
           {:ok, digest} <- IntentCodec.digest_value(outcome) do
        row = %{key: key, source_digest: source, result_digest: digest, outcome: outcome}
        {:cont, {:ok, {MapSet.put(keys, key), [row | rows]}}}
      else
        _ -> {:halt, {:error, :import_input_invalid}}
      end
    end)
    |> case do
      {:ok, {_, rows}} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  @doc "校验并保留 Publisher 原始 JSON 形状，供提交事务复核。"
  def body(attrs) when is_map(attrs) do
    with true <- Enum.sort(Map.keys(attrs)) == Enum.sort(@body_keys),
         {:ok, bytes} <- Jason.encode(attrs),
         true <- byte_size(bytes) <= @max_body,
         {:ok, bag} <- BodyBag.cast(attrs, thread: :doc) do
      {:ok, %{status: :ready, body: attrs, body_hash: bag.body_hash, size: byte_size(bytes)}}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def body(_), do: {:error, :import_input_invalid}

  defp outcome(%{body_bag: attrs}), do: body(attrs)

  defp outcome(%{skipped: %{code: "content_too_large"} = skip}) when map_size(skip) == 1 do
    {:ok, %{status: :skipped, skip_code: skip.code}}
  end

  defp outcome(%{failed: %{code: code, message: message, stage: stage} = failure})
       when map_size(failure) == 3 and stage in ["source", "conversion", "validation"] do
    if text?(code, 120) and text?(message, 2_000) do
      {:ok, %{status: :failed, error_code: code, error_message: message, error_stage: stage}}
    else
      {:error, :import_input_invalid}
    end
  end

  defp outcome(_), do: {:error, :import_input_invalid}

  defp text?(value, max) when is_binary(value) do
    String.valid?(value) and not String.contains?(value, <<0>>) and String.length(value) in 1..max
  end

  defp text?(_, _), do: false
end
