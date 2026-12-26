defmodule GroupherServer.CMS.Press.Invalidation do
  @moduledoc """
  Delivers Press cache invalidation for a committed CMS Outbox event.

  Business position:

      CMS.Press.Effects
        -> Press.Invalidation
        -> authenticated Press HTTP endpoint
  """

  require Logger

  alias GroupherServer.{CMS, ErrorCat, Repo}

  alias CMS.Model.Community

  @doc "Notifies Press that one Community projection changed."
  @spec invalidate(Community.t() | String.t() | integer()) ::
          {:ok, :pass} | {:error, term()}
  def invalidate(%Community{slug: slug}), do: invalidate(slug)

  def invalidate(community_id) when is_integer(community_id) do
    case Repo.get(Community, community_id) do
      %Community{slug: slug} -> invalidate(slug)
      _ -> {:ok, :pass}
    end
  end

  def invalidate(slug) when is_binary(slug) do
    endpoint = System.get_env("PRESS_INTERNAL_URL")

    if is_binary(endpoint) and endpoint != "" do
      with {:ok, token} <- press_token(),
           {:ok, response} <- post_invalidation(endpoint, slug, token) do
        accept_response(response)
      else
        {:error, %ErrorCat.Error{} = reason} ->
          Logger.warning(
            "Press invalidation could not obtain a service token: #{inspect(reason)}"
          )

          {:error, :press_invalidation_auth_failed}

        {:error, reason} ->
          Logger.warning("Press invalidation failed: #{inspect(reason)}")
          {:error, :press_invalidation_request_failed}
      end
    else
      # Local environments may intentionally run without the Press service.
      {:ok, :pass}
    end
  end

  @doc false
  def target do
    case System.get_env("PRESS_INTERNAL_URL") do
      endpoint when is_binary(endpoint) and byte_size(endpoint) in 1..1024 ->
        {:ok, digest(endpoint)}

      _ ->
        {:error, :press_target_unavailable}
    end
  end

  @doc false
  def deliver_frozen(_, "disabled"), do: {:ok, :pass}

  def deliver_frozen(slug, target) do
    endpoint = System.get_env("PRESS_INTERNAL_URL")

    with true <- is_binary(endpoint) and endpoint != "" and digest(endpoint) == target,
         {:ok, token} <- press_token(),
         {:ok, response} <- post_invalidation(endpoint, slug, token),
         {:ok, :pass} <- accept_response(response) do
      {:ok, :pass}
    else
      false ->
        {:error, :press_target_changed}

      {:error, %ErrorCat.Error{}} ->
        {:error, :press_invalidation_auth_failed}

      {:error, {:press_invalidation_http_status, status}} when status in [401, 403] ->
        {:error, :press_invalidation_auth_failed}

      {:error, _} ->
        {:error, :press_outcome_unknown}
    end
  end

  defp digest(endpoint) do
    :crypto.hash(:sha256, Jason.encode!([endpoint, resource()])) |> Base.encode16(case: :lower)
  end

  defp resource do
    System.get_env("PRESS_INTERNAL_RESOURCE") || "https://press.groupher.com/internal"
  end

  defp press_token do
    GroupherServer.ServiceAuth.client_token(
      resource(),
      ["press:cache:invalidate"]
    )
  end

  defp post_invalidation(endpoint, slug, token) do
    Req.post("#{String.trim_trailing(endpoint, "/")}/internal/invalidate",
      json: %{community: slug},
      headers: [{"authorization", "Bearer #{token}"}],
      receive_timeout: 5_000,
      retry: false
    )
  end

  defp accept_response(%{status: status}) when status in 200..299, do: {:ok, :pass}

  defp accept_response(%{status: status}) do
    Logger.warning("Press invalidation returned HTTP #{status}")
    {:error, {:press_invalidation_http_status, status}}
  end
end
