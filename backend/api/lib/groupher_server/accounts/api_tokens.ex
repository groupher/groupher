defmodule GroupherServer.Accounts.ApiTokens do
  @moduledoc """
  Issues, verifies and revokes community API credentials.

      Bearer credential -> active token row -> bound user
  """
  import Ecto.Query
  import Ecto.Changeset
  alias GroupherServer.{Accounts, Repo}
  alias Accounts.Model.ApiToken

  @doc "Authenticates an active token by digest and loads its bound user."
  def verify("grp_" <> encoded = raw_token) when byte_size(encoded) == 43 do
    digest = :crypto.hash(:sha256, raw_token)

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

  def verify(_), do: {:error, :invalid_token}

  @doc "Pages tokens in a community in descending ID order."
  def page(community, args) do
    query = from(t in ApiToken, where: t.community_id == ^community.id)
    input = %{offset: args[:pagi] || %{}}

    Helper.ORM.pagi(query, input,
      for: ApiToken,
      order: %Helper.ORM.Pagi.Order{fields: [:id], directions: [:desc], cursor_fields: [:id]},
      surface: "account.api_tokens"
    )
  end

  @doc "Creates a credential with the permissions already approved by the caller."
  def issue(community, user, name, permissions, expires_at) do
    secret = "grp_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    changeset =
      %ApiToken{}
      |> change(%{
        community_id: community.id,
        user_id: user.id,
        name: String.trim(name),
        permissions: permissions,
        token_digest: :crypto.hash(:sha256, secret),
        prefix: String.slice(secret, 0, 10),
        expires_at: expires_at
      })
      |> validate_required([:name])
      |> validate_length(:name, max: 100)

    with {:ok, token} <- Repo.insert(changeset, log: false) do
      {:ok, %{api_token: token, token: secret}}
    end
  end

  @doc "Locks and revokes the credential in the caller's transaction."
  def revoke(community, id) do
    token =
      Repo.one(
        from(t in ApiToken,
          where: t.community_id == ^community.id and t.id == ^id,
          lock: "FOR UPDATE"
        )
      )

    case token do
      nil ->
        {:error, :not_found}

      %ApiToken{revoked_at: nil} = token ->
        Repo.update(change(token, revoked_at: DateTime.truncate(DateTime.utc_now(), :second)))

      token ->
        {:ok, token}
    end
  end
end
