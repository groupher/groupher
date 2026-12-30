defmodule GroupherServer.CMS.Import.Export do
  @moduledoc """
  冻结 Docs 导出选择。打包及交付前重新授权，凭据只保存选择与指纹。

      选择集合与范围 -> 冻结指纹 -> 重新授权打包和下载
  """

  alias GroupherServer.CMS
  alias CMS.Import.Export.{Projection, Snapshot}
  alias CMS.Import.NativePackage
  alias GroupherServerWeb.Endpoint

  @salt "docs-export-v2"
  @ttl 600

  def prepare(%{id: community_id} = community, %{id: actor_id} = actor, input)
      when not is_nil(actor_id) do
    with {:ok, input} <- selection(input),
         {:ok, frozen} <- freeze(community, actor, input) do
      expires = System.system_time(:second) + @ttl

      token =
        if frozen.preview.blockers == [] do
          Phoenix.Token.encrypt(Endpoint, @salt, %{
            community_id: community_id,
            actor_id: actor_id,
            input: input,
            fingerprint: frozen.fingerprint,
            expires: expires
          })
        end

      {:ok,
       Map.merge(frozen.preview, %{
         token: token,
         expires_at: expires |> DateTime.from_unix!() |> DateTime.to_iso8601()
       })}
    end
  end

  def prepare(_, _, _), do: {:error, :export_forbidden}

  def package(community, actor, token) do
    with {:ok, frozen} <- verify(community, actor, token),
         {:ok, files} <- Projection.originals(frozen, actor),
         {:ok, _} <- NativePackage.validate(files),
         {:ok, :pass} <- authorize_download(community, actor, token) do
      {:ok, %{format: frozen.preview.format, losses: frozen.preview.losses, files: files}}
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :export_blocked}
    end
  end

  def authorize_download(community, actor, token) do
    case verify(community, actor, token) do
      {:ok, _} -> {:ok, :pass}
      error -> error
    end
  end

  defp selection(%{collection_ids: ids, scope: scope, format: format, exclude_external: exclude})
       when is_list(ids) and length(ids) in 1..300 and scope in ["public", "draft"] and
              format in ["native", "markdown"] and is_boolean(exclude) do
    normalized = Enum.map(ids, &Ecto.UUID.cast/1)

    if :error in normalized or length(Enum.uniq(normalized)) != length(ids) do
      {:error, :import_input_invalid}
    else
      {:ok,
       %{
         collection_ids: Enum.map(normalized, &elem(&1, 1)),
         scope: scope,
         format: format,
         exclude_external: exclude
       }}
    end
  end

  defp selection(_), do: {:error, :import_input_invalid}

  defp verify(%{id: community_id} = community, %{id: actor_id} = actor, token)
       when is_binary(token) and byte_size(token) <= 32_768 and not is_nil(actor_id) do
    with {:ok, %{community_id: ^community_id, actor_id: ^actor_id} = proof} <-
           Phoenix.Token.decrypt(Endpoint, @salt, token, max_age: @ttl),
         {:ok, :pass} <- active(proof),
         {:ok, frozen} <- freeze(community, actor, proof.input),
         true <- frozen.fingerprint == proof.fingerprint and frozen.preview.blockers == [],
         {:ok, :pass} <- active(proof) do
      {:ok, frozen}
    else
      false -> {:error, :export_stale}
      {:error, :expired} -> {:error, :export_expired}
      {:error, :invalid} -> {:error, :export_forbidden}
      {:error, _} = error -> error
      _ -> {:error, :export_forbidden}
    end
  end

  defp verify(_, _, _), do: {:error, :export_forbidden}

  defp active(proof) do
    if System.system_time(:second) < proof.expires do
      {:ok, :pass}
    else
      {:error, :export_expired}
    end
  end

  defp freeze(community, actor, input) do
    with {:ok, snapshot} <- Snapshot.capture(community, actor, input),
         {:ok, projection} <- Projection.build(snapshot, input) do
      digest = :crypto.hash(:sha256, :erlang.term_to_binary({input, snapshot}, [:deterministic]))
      {:ok, Map.put(projection, :fingerprint, digest)}
    end
  end
end
