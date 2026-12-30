defmodule GroupherServer.CMS.Import.Archives do
  @moduledoc """
  把 Worker 已验证的上传绑定到社区、操作者和显式来源。

      Worker 上传证明 -> 归档登记 -> 创建任务时复核社区和操作者
  """

  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Import.{Jobs, Proof, Transaction}
  alias CMS.Import.Model.Archive
  alias CMS.Model.Community

  def register(
        %{
          community_id: community_id,
          actor_id: actor_id,
          source_key: source_key,
          artifact_ref: ref,
          digest: digest,
          expires_at: expiry,
          proof: proof
        } = input
      )
      when map_size(input) == 7 and is_integer(community_id) and community_id > 0 and
             is_integer(actor_id) and actor_id > 0 and is_binary(expiry) and is_binary(digest) do
    with {:ok, _} <- source(source_key, ref),
         true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, digest),
         {:ok, expires_at, 0} <- DateTime.from_iso8601(expiry),
         true <- DateTime.compare(expires_at, DateTime.utc_now()) == :gt,
         {:ok, :pass} <-
           Proof.verify(
             ["archive", community_id, actor_id, source_key, ref, digest, expiry],
             proof
           ) do
      attrs =
        input
        |> Map.delete(:proof)
        |> Map.put(:expires_at, DateTime.truncate(expires_at, :second))

      persist(attrs)
    else
      {:error, reason} when reason in [:import_proof_invalid, :import_dispatch_unavailable] ->
        {:error, reason}

      _ ->
        {:error, :import_input_invalid}
    end
  end

  def register(_), do: {:error, :import_input_invalid}

  def source(key, ref) when is_binary(key) and is_binary(ref) do
    if Regex.match?(~r/\A[A-Za-z0-9_.-]{1,128}\z/, key) and
         Regex.match?(
           ~r/\Aimport\/uploads\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.zip\z/,
           ref
         ) do
      {:ok, %{platform: "archive", source_key: key, artifact_ref: ref}}
    else
      {:error, :import_input_invalid}
    end
  end

  def source(_, _), do: {:error, :import_input_invalid}

  defp persist(attrs) do
    Transaction.run(fn ->
      with %Accounts.Model.User{} = actor <- Repo.get(Accounts.Model.User, attrs.actor_id),
           {:ok, _} <- Jobs.admit(%Community{id: attrs.community_id}, actor),
           {:ok, archive} <- store(attrs) do
        %{artifact_ref: archive.artifact_ref, expires_at: archive.expires_at}
      else
        nil -> Repo.rollback(:import_job_not_found)
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp store(attrs) do
    case Repo.get_by(Archive, artifact_ref: attrs.artifact_ref) do
      nil ->
        Repo.insert(struct!(Archive, attrs))

      archive ->
        if Map.take(archive, Map.keys(attrs)) == attrs do
          {:ok, archive}
        else
          {:error, :import_intent_conflict}
        end
    end
  end

  def authorize(community, actor, source) do
    case Repo.get_by(Archive,
           community_id: community.id,
           actor_id: actor.id,
           source_key: source.source_key,
           artifact_ref: source.artifact_ref
         ) do
      %Archive{} = upload ->
        if DateTime.compare(upload.expires_at, DateTime.utc_now()) == :gt do
          {:ok, Map.put(source, :digest, upload.digest)}
        else
          {:error, :import_forbidden}
        end

      nil ->
        {:error, :import_forbidden}
    end
  end
end
