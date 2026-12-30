defmodule GroupherServer.CMS.Import.ServicePrincipal do
  @moduledoc """
  Typed, verified service identity accepted by Import CMS entry points.

      verified service token -> typed principal -> Import authorization

  The Web service middleware verifies the signed service token and exposes its
  claims as a map. This struct is the explicit contract passed from that
  adapter into CMS; a bare map is not trusted as a service identity.
  """

  alias GroupherServer.CMS
  alias CMS.ErrorCat

  @enforce_keys [:audience, :scopes, :subject, :token_id]
  defstruct [:audience, :scopes, :subject, :token_id]

  @type t :: %__MODULE__{
          audience: String.t(),
          scopes: MapSet.t(String.t()),
          subject: String.t(),
          token_id: String.t()
        }

  @import_audience "phoenix:import-api"
  @import_scope "import:write"
  @import_subject "service:import"

  @doc "Builds a principal from verified service-token claims."
  @spec new(map() | t()) :: {:ok, t()} | {:error, ErrorCat.Error.t()}
  def new(%__MODULE__{} = principal), do: validate(principal)

  def new(%{
        audience: audience,
        scopes: %MapSet{} = scopes,
        subject: subject,
        token_id: token_id
      }) do
    new(%__MODULE__{
      audience: audience,
      scopes: scopes,
      subject: subject,
      token_id: token_id
    })
  end

  def new(_claims), do: {:error, ErrorCat.import_service_principal_invalid()}

  @doc "Checks that the principal may execute Import service operations."
  @spec authorize_import(t()) :: {:ok, t()} | {:error, ErrorCat.Error.t()}
  def authorize_import(%__MODULE__{} = principal) do
    with {:ok, principal} <- validate(principal),
         %__MODULE__{
           audience: @import_audience,
           subject: @import_subject,
           scopes: %MapSet{} = scopes
         } <- principal,
         true <- MapSet.member?(scopes, @import_scope) do
      {:ok, principal}
    else
      _ -> {:error, ErrorCat.import_service_principal_invalid()}
    end
  end

  def authorize_import(_principal), do: {:error, ErrorCat.import_service_principal_invalid()}

  defp validate(%__MODULE__{
         audience: audience,
         scopes: %MapSet{} = scopes,
         subject: subject,
         token_id: token_id
       })
       when is_binary(audience) and audience != "" and
              is_binary(subject) and subject != "" and
              is_binary(token_id) and token_id != "" do
    {:ok,
     %__MODULE__{
       audience: audience,
       scopes: scopes,
       subject: subject,
       token_id: token_id
     }}
  end

  defp validate(_principal), do: {:error, ErrorCat.import_service_principal_invalid()}
end
