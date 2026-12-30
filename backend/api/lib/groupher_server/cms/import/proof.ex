defmodule GroupherServer.CMS.Import.Proof do
  @moduledoc """
  验证 Worker 签发的来源和完成凭据。

      有序凭据字段 -> 按服务密钥计算摘要 -> 比对 Worker 签名
  """

  def verify(fields, proof) when is_binary(proof) do
    case System.get_env("IMPORT_COMPLETION_SECRET") do
      secret when is_binary(secret) and byte_size(secret) > 0 ->
        expected =
          :crypto.mac(:hmac, :sha256, secret, Jason.encode!(fields))
          |> Base.encode16(case: :lower)

        if Plug.Crypto.secure_compare(expected, proof) do
          {:ok, :pass}
        else
          {:error, :import_proof_invalid}
        end

      _ ->
        {:error, :import_dispatch_unavailable}
    end
  end

  def verify(_, _), do: {:error, :import_proof_invalid}
end
