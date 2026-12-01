defmodule GroupherServer.CMS.Passport.TokenCredentials do
  @moduledoc """
  Issues revocable community credentials and authenticates their bounded requests.

      Community Lord -> issued credential -> scoped authentication
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.ApiToken

  @doc "Authenticates an active token by digest and loads its bound user."
  def authenticate("grp_" <> encoded = secret) when byte_size(encoded) == 43 do
    digest = :crypto.hash(:sha256, secret)

    query =
      from(t in ApiToken,
        where:
          t.token_digest == ^digest and is_nil(t.revoked_at) and t.expires_at > fragment("now()"),
        preload: [:user]
      )

    case Repo.one(query, log: false) do
      %ApiToken{} = token ->
        if Plug.Crypto.secure_compare(token.token_digest, digest) do
          {:ok, token}
        else
          {:error, :invalid_token}
        end

      nil ->
        {:error, :invalid_token}
    end
  end

  def authenticate(_), do: {:error, :invalid_token}

  @doc "Consumes from a database-backed, per-token fixed-minute window shared by every Phoenix instance."
  def consume(token, limit) do
    result =
      Repo.query!(
        """
        UPDATE cms.api_tokens SET request_window = floor(extract(epoch from now()) / 60),
          request_count = CASE WHEN request_window = floor(extract(epoch from now()) / 60)
            THEN request_count + 1 ELSE 1 END
        WHERE id = $1 AND revoked_at IS NULL AND expires_at > now()
          AND (request_window IS DISTINCT FROM floor(extract(epoch from now()) / 60) OR request_count < $2)
        """,
        [token.id, limit]
      )

    if result.num_rows == 1, do: {:ok, :pass}, else: {:error, :limit}
  end
end
