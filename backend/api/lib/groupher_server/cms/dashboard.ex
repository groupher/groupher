defmodule GroupherServer.CMS.Dashboard do
  @moduledoc """
  Public CMS boundary for persisted community dashboard settings and theme presets.

  Business position:

      GraphQL resolver / job
        -> CMS facade
        -> Dashboard
        -> Repo / external boundary
  """

  alias GroupherServer.CMS

  alias CMS.Dashboard.ThemePreset
  alias CMS.Dashboard.Commands.{SaveCustomThemePreset, SelectThemePreset, UpdateSection}
  alias CMS.Communities.ErrorCat
  alias CMS.Model.{Community, CommunityDashboard}
  alias Helper.T

  @doc "Returns the saved custom theme's base, if present."
  def custom_theme_base(custom) when is_map(custom), do: ThemePreset.custom_base_preset(custom)
  def custom_theme_base(_), do: nil

  @doc "Rejects a dashboard update without a valid section."
  def update(%Community{}, args, _actor) when is_map(args) do
    {:error, ErrorCat.invalid_dsb_section()}
  end

  @doc "Updates one dashboard section with the caller-provided command identity."
  @spec update(Community.t(), map(), term(), Ecto.UUID.t()) ::
          T.domain_res(CommunityDashboard.t())
  def update(%Community{} = community, %{dsb_section: _key} = args, actor, command_id) do
    UpdateSection.execute(community, Map.get(args, :dsb_section), args, actor, command_id)
  end

  def update(%Community{}, args, _actor, _command_id) when is_map(args) do
    {:error, ErrorCat.invalid_dsb_section()}
  end

  @doc "Updates one dashboard section inside the supplied command receipt identity."
  @spec update(Community.t(), atom(), map() | list() | boolean(), term(), Ecto.UUID.t()) ::
          T.domain_res(CommunityDashboard.t())
  def update(%Community{} = community, key, args, actor, command_id) do
    UpdateSection.execute(community, key, args, actor, command_id)
  end

  @doc "Updates a dashboard section from a trusted internal operation."
  @spec update_for_operations(Community.t(), atom(), map() | list() | boolean(), Ecto.UUID.t()) ::
          T.domain_res(CommunityDashboard.t())
  def update_for_operations(%Community{} = community, key, args, operation_ref) do
    UpdateSection.execute_for_operations(community, key, args, operation_ref)
  end

  @doc "Saves a custom theme preset with the caller-provided command identity."
  @spec save_custom_theme_preset(Community.t(), map(), term(), Ecto.UUID.t()) ::
          T.domain_res(CommunityDashboard.t())
  def save_custom_theme_preset(%Community{} = community, args, actor, command_id) do
    SaveCustomThemePreset.execute(community, args, actor, command_id)
  end

  @doc "Selects a theme preset with the caller-provided command identity."
  @spec select_theme_preset(Community.t(), map(), term(), Ecto.UUID.t()) ::
          T.domain_res(CommunityDashboard.t())
  def select_theme_preset(%Community{} = community, args, actor, command_id) do
    SelectThemePreset.execute(community, args, actor, command_id)
  end
end
