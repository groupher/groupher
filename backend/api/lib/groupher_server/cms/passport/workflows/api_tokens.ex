defmodule GroupherServer.CMS.Passport.Workflows.ApiTokens do
  @moduledoc """
  Lists, issues and revokes credentials under the current community Lord membership lock.

      Community Lord -> management operation -> community API token
  """
  require Logger
  import Ecto.Query
  import Ecto.Changeset

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ApiToken, CommunityAdmin}
  alias CMS.Passport.{Catalog, ErrorCat}

  @doc "Executes a browser management operation under the current community Lord membership lock."
  def options(community, user, options), do: manage(community, user, :options, %{}, options)
  def page(community, user, args), do: manage(community, user, :page, args, [])
  def create(community, user, args, options), do: manage(community, user, :create, args, options)
  def revoke(community, user, id), do: manage(community, user, :revoke, %{id: id}, [])

  defp manage(community, user, operation, args, options) do
    result =
      Repo.transaction(fn ->
        membership =
          Repo.one(
            from(m in CommunityAdmin,
              where: m.community_id == ^community.id and m.user_id == ^user.id and m.is_lord,
              lock: "FOR SHARE"
            )
          )

        if is_nil(membership), do: Repo.rollback(ErrorCat.permission_denied())

        case execute(operation, community, user, args, options) do
          {:ok, value} -> value
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    if operation in [:create, :revoke] do
      audit(operation, community.id, user.id, result)
    end

    result
  end

  defp execute(:options, _, _, _, options), do: {:ok, options}

  defp execute(:page, community, _, args, _) do
    page = get_in(args, [:pagi, :offset, :page]) || 1
    size = get_in(args, [:pagi, :offset, :size]) || 20

    if page > 0 and size in 1..100 and is_nil(get_in(args, [:pagi, :cursor])) do
      query = from(t in ApiToken, where: t.community_id == ^community.id)

      entries =
        Repo.all(
          from(t in query, order_by: [desc: t.id], offset: ^((page - 1) * size), limit: ^size)
        )

      {:ok, %{entries: entries, total_count: Repo.aggregate(query, :count)}}
    else
      {:error, ErrorCat.invalid_passport_shape("Invalid token page")}
    end
  end

  defp execute(:create, community, user, args, options) do
    expires_at = DateTime.truncate(args.expires_at, :second)

    with {:ok, permissions} <- Catalog.validate_permissions(:community, args.permissions),
         true <-
           map_size(permissions) > 0 and Enum.all?(Map.keys(args.permissions), &(&1 in options)),
         :gt <- DateTime.compare(expires_at, DateTime.utc_now()) do
      secret = "grp_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      changeset =
        %ApiToken{}
        |> change(%{
          community_id: community.id,
          user_id: user.id,
          name: String.trim(args.name),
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
    else
      {:error, reason} -> {:error, ErrorCat.invalid_passport_shape("Invalid grant: #{reason}")}
      _ -> {:error, ErrorCat.invalid_passport_shape("Invalid API token permissions or expiry")}
    end
  end

  defp execute(:revoke, community, _, %{id: id}, _) do
    token =
      with {:ok, value} when is_integer(value) and value in 1..9_223_372_036_854_775_807 <-
             Ecto.Type.cast(:id, id) do
        Repo.one(
          from(t in ApiToken,
            where: t.community_id == ^community.id and t.id == ^value,
            lock: "FOR UPDATE"
          )
        )
      else
        _ -> nil
      end

    case token do
      nil ->
        {:error, ErrorCat.permission_denied()}

      %ApiToken{revoked_at: nil} = token ->
        Repo.update(change(token, revoked_at: DateTime.truncate(DateTime.utc_now(), :second)))

      token ->
        {:ok, token}
    end
  end

  defp audit(operation, community_id, user_id, result) do
    token =
      case result do
        {:ok, %{api_token: token}} -> token
        {:ok, %ApiToken{} = token} -> token
        _ -> nil
      end

    Logger.info(
      "api_token_management operation=#{operation} community=#{community_id} actor=#{user_id} issuer=#{token && token.user_id} token=#{token && token.id} result=#{elem(result, 0)}"
    )
  end
end
