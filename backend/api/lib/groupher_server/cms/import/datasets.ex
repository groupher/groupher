defmodule GroupherServer.CMS.Import.Datasets do
  @moduledoc """
  核验分析清单与原生包，保存不可变输入。

      分析回执 -> 核验清单摘要与来源 -> 保存原始清单和阻断项
  """

  alias GroupherServer.{CMS, Repo}
  alias CMS.Import.{NativePackage, PackageFiles, Proof}
  alias CMS.Import.Model.{Dataset, Job}
  alias CMS.Import.NativePackage.{JSON, Manifest}

  @max_bytes 2 * 1024 * 1024

  def prepare(input) do
    with true <- is_binary(input.manifest) and byte_size(input.manifest) in 1..@max_bytes,
         true <- input.dataset_ref == "import/previews/#{input.instance_id}/dataset/manifest.json",
         true <- digest(input.manifest) == input.dataset_digest,
         {:ok, :pass} <-
           Proof.verify(
             [input.instance_id, input.dataset_ref, input.dataset_digest, input.source_revision],
             input.completion_proof
           ),
         {:ok, manifest} <- JSON.decode(input.manifest, "manifest.json"),
         %Job{} = job <- Repo.get_by(Job, hash_id: input.job_id),
         {:ok, :pass} <- validate(job, manifest, input.source_revision),
         {:ok, blockers} <- package(job, manifest, input) do
      {:ok, %{manifest: input.manifest, blockers: blockers}}
    else
      nil -> {:error, :import_job_not_found}
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :import_proof_invalid}
    end
  end

  def save(job, dataset) do
    Repo.insert(struct!(Dataset, Map.put(dataset, :job_id, job.id)))
  end

  def read(job) do
    case Repo.get_by(Dataset, job_id: job.id) do
      %Dataset{} = row ->
        with true <- digest(row.manifest) == job.dataset_digest,
             {:ok, manifest} <- JSON.decode(row.manifest, "manifest.json") do
          {:ok, {manifest, row.blockers}}
        else
          _ -> {:error, :import_proof_invalid}
        end

      nil ->
        {:error, :import_job_not_ready}
    end
  end

  def digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  defp validate(
         job,
         %{
           "schemaVersion" => 2,
           "source" => source,
           "parserVersion" => parser,
           "codecVersion" => codec,
           "collections" => collections,
           "contents" => contents,
           "assets" => assets,
           "diagnostics" => diagnostics
         },
         revision
       )
       when is_list(collections) and is_list(contents) and is_list(assets) and
              is_list(diagnostics) do
    with true <- valid_source?(job.source_info, source, revision),
         true <- length(diagnostics) <= 1000 and Enum.all?(diagnostics, &valid_diagnostic?/1),
         true <- label?(parser) and label?(codec),
         true <- length(contents) in 1..300 and length(assets) <= 5000,
         true <- unique?(collections, "sourceCollectionKey"),
         true <- unique?(contents, "contentKey") and unique?(assets, "assetKey"),
         true <- Enum.all?(contents, &valid_content?/1),
         true <- Enum.all?(assets, &valid_asset?/1),
         true <- Enum.all?(contents, &references_valid?(&1, assets, contents)),
         {:ok, _} <- Manifest.validate(navigation_manifest(collections, contents, assets)) do
      {:ok, :pass}
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  defp validate(_, _, _), do: {:error, :import_input_invalid}

  defp valid_source?(%{"platform" => "github"} = source, actual, revision) do
    actual == %{
      "platform" => "github",
      "repo" => source["repo"],
      "branch" => source["branch"],
      "contentRoot" => source["content_root"],
      "revision" => revision
    } and Regex.match?(~r/\A[0-9a-f]{40}\z/, revision)
  end

  defp valid_source?(%{"platform" => "archive"} = source, actual, revision) do
    actual == %{
      "platform" => "archive",
      "sourceKey" => source["source_key"],
      "revision" => revision
    } and
      source["digest"] == revision
  end

  defp valid_source?(_, _, _), do: false

  defp unique?(items, key) do
    keys = Enum.map(items, fn item -> if is_map(item), do: item[key] end)
    Enum.all?(keys, &label?/1) and length(keys) == length(Enum.uniq(keys))
  end

  defp label?(value) do
    is_binary(value) and byte_size(value) in 1..255 and not String.contains?(value, <<0>>)
  end

  defp digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  defp valid_diagnostic?(%{"level" => level, "code" => code} = item) do
    level in ["warning", "error"] and is_binary(code) and byte_size(code) in 1..128 and
      Enum.all?(~w(sourceRef path), fn key ->
        value = item[key]
        is_nil(value) or (is_binary(value) and byte_size(value) <= 1024)
      end)
  end

  defp valid_diagnostic?(_), do: false

  # 正文标题按 Unicode 码点计数，导航标题由 TargetTree 单独校验。
  defp title?(value) do
    is_binary(value) and value != "" and String.valid?(value) and
      not String.contains?(value, <<0>>) and length(String.codepoints(value)) <= 255
  end

  defp valid_content?(content) do
    title?(content["title"]) and Manifest.valid_path?(content["bodyRef"]) and
      digest?(content["sourceDigest"]) and digest?(content["normalizedContentDigest"]) and
      is_list(content["links"]) and is_list(content["assetKeys"]) and
      Enum.all?(content["assetKeys"], &label?/1)
  end

  defp references_valid?(content, assets, contents) do
    asset_keys = MapSet.new(assets, & &1["assetKey"])
    content_keys = MapSet.new(contents, & &1["contentKey"])

    Enum.all?(content["assetKeys"], &MapSet.member?(asset_keys, &1)) and
      Enum.all?(content["links"], fn
        %{"contentKey" => key} = ref when map_size(ref) == 1 ->
          MapSet.member?(content_keys, key)

        %{"sourceCollectionKey" => collection, "nodeKey" => node, "contentKey" => key} = ref
        when map_size(ref) == 3 ->
          label?(collection) and label?(node) and MapSet.member?(content_keys, key)

        _ ->
          false
      end)
  end

  defp valid_asset?(asset) do
    Manifest.valid_path?(asset["path"]) and digest?(asset["digest"])
  end

  defp navigation_manifest(collections, contents, assets) do
    %{
      "version" => 2,
      "sourceKey" => "dataset",
      "scope" => "draft",
      "collections" => collections,
      "assets" => assets,
      "contents" =>
        Enum.map(contents, fn content ->
          %{
            "contentKey" => content["contentKey"],
            "codec" => "plate-v1",
            "path" => content["bodyRef"],
            "digest" => content["sourceDigest"]
          }
        end)
    }
  end

  defp package(%Job{source_info: %{"platform" => "github"}}, _, _), do: {:ok, []}

  defp package(%Job{source_info: %{"platform" => "archive"}} = job, manifest, input) do
    case Repo.get_by(Dataset, job_id: job.id) do
      %Dataset{manifest: bytes, blockers: blockers} when bytes == input.manifest ->
        {:ok, blockers}

      %Dataset{} ->
        {:error, :import_intent_conflict}

      nil ->
        verify_package(manifest, input)
    end
  end

  defp verify_package(manifest, input) do
    with {:ok, files} <- PackageFiles.read(input, manifest["nativeManifestDigest"]),
         {:ok, package} <- NativePackage.validate(files),
         true <- package.manifest["sourceKey"] == manifest["source"]["sourceKey"],
         true <- package.manifest["collections"] == manifest["collections"],
         true <- package.manifest["assets"] == manifest["assets"],
         true <- same_bodies?(package.manifest["contents"], manifest["contents"]) do
      {:ok, identify_blockers(package)}
    else
      {:error, :import_dispatch_unavailable} = error -> error
      _ -> {:error, :import_proof_invalid}
    end
  end

  defp identify_blockers(package) do
    files = package.manifest["contents"]

    Enum.map(package.blockers, fn blocker ->
      case Enum.find(files, &String.starts_with?(blocker.path, &1["path"] <> ".")) do
        nil ->
          %{"path" => blocker.path}

        file ->
          %{
            "path" => blocker.path,
            "sourcePath" => file["path"],
            "contentKey" => file["contentKey"]
          }
      end
    end)
  end

  defp same_bodies?(raw, contents) do
    original = Map.new(raw, &{&1["contentKey"], &1["digest"]})
    normalized = Map.new(contents, &{&1["contentKey"], &1["sourceDigest"]})
    original == normalized
  end
end
