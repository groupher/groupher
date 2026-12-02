defmodule GroupherServer.CMS.Passport.Workflows.ApiTokens do
  @moduledoc """
  Lists, issues and revokes credentials under the current community Lord membership lock.

      Community Lord -> management operation -> community API token
  """
  require Logger
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.ApiToken
  alias CMS.Model.CommunityAdmin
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
      audit(operation, community.id, user.id, args, result)
    end

    result
  end

  defp execute(:options, _, _, _, options), do: {:ok, options}

  defp execute(:page, community, _, args, _) do
    Accounts.page_api_tokens(community, args)
  end

  defp execute(:create, community, user, args, options) do
    expires_at = DateTime.truncate(args.expires_at, :second)

    with {:ok, permissions} <- Catalog.validate_permissions(:community, args.permissions),
         true <-
           map_size(permissions) > 0 and Enum.all?(Map.keys(args.permissions), &(&1 in options)),
         :gt <- DateTime.compare(expires_at, DateTime.utc_now()) do
      Accounts.issue_api_token(community, user, args.name, permissions, expires_at)
    else
      {:error, reason} -> {:error, ErrorCat.invalid_passport_shape("Invalid grant: #{reason}")}
      _ -> {:error, ErrorCat.invalid_passport_shape("Invalid API token permissions or expiry")}
    end
  end

  defp execute(:revoke, community, _, %{id: id}, _) do
    with {:ok, value} <- token_id(id),
         {:ok, token} <- Accounts.revoke_api_token(community, value) do
      {:ok, token}
    else
      {:error, reason} when reason in [:invalid_id, :not_found] ->
        {:error, ErrorCat.permission_denied()}

      error ->
        error
    end
  end

  defp token_id(id) do
    case Ecto.Type.cast(:id, id) do
      {:ok, value} when is_integer(value) and value in 1..9_223_372_036_854_775_807 ->
        {:ok, value}

      _ ->
        {:error, :invalid_id}
    end
  end

  defp audit(operation, community_id, user_id, args, result) do
    {issuer, target} =
      case result do
        {:ok, %{api_token: token}} ->
          {token.user_id, token.id}

        {:ok, %ApiToken{} = token} ->
          {token.user_id, token.id}

        {:error, _} when operation == :create ->
          {user_id, nil}

        {:error, _} ->
          case token_id(args[:id]) do
            {:ok, id} -> {nil, id}
            {:error, _} -> {nil, nil}
          end
      end

    identifiers =
      for {key, value} <- [issuer: issuer, token: target],
          value != nil,
          into: "",
          do: " #{key}=#{value}"

    Logger.info(
      "api_token_management operation=#{operation} community=#{community_id} actor=#{user_id}#{identifiers} result=#{elem(result, 0)}"
    )
  end
end
