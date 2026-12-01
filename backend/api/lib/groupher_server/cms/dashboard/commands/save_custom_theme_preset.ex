defmodule GroupherServer.CMS.Dashboard.Commands.SaveCustomThemePreset do
  @moduledoc """
  Saves a composed custom theme inside the command receipt identity.

      Dashboard facade
        -> SaveCustomThemePreset.execute
        -> Receipt claim / recovery
        -> CMS.Gate community transaction
        -> ThemePresets + Dashboard.Persist
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.CMS
  alias CMS.Command.IntentCodec
  alias CMS.Dashboard.{Effects, Persist, Presenter, ThemePreset, ThemePresets}
  alias CMS.Dashboard.Commands.SaveCustomThemePresetConfirmation
  alias CMS.Model.{Community, CommunityDashboard}
  alias Helper.T

  @doc """
  Saves a custom theme preset as one authenticated dashboard command.

  ## Examples

      execute(...)
      #=> {:ok, value}
  """
  @spec execute(Community.t(), map(), term(), Ecto.UUID.t()) ::
          T.domain_res(CommunityDashboard.t())
  def execute(%Community{} = community, args, actor, command_id) do
    run_save(community, command_params(args), actor, command_id)
  end

  @pipeline operation: :dashboard_save_custom_theme_preset,
            confirmation: SaveCustomThemePresetConfirmation,
            target: :community,
            params: :params
  receipt_pipeline run_save(community, params, actor, command_id) do
    gate(fn candidate ->
      CMS.Gate.check_in_transaction(actor, :dashboard_theme_update, candidate)
    end)

    change(fn canonical, operation_ref ->
      with {:ok, dashboard} <- Persist.get_or_insert_dashboard(canonical),
           {:ok, updated} <- ThemePresets.save_custom(dashboard, theme_args(params)),
           {:ok, _event} <- Effects.enqueue_presentation_changed(canonical, operation_ref) do
        {:ok, updated}
      end
    end)

    confirm(fn updated -> confirmation(params, updated) end)

    present(fn _confirmation -> Presenter.dashboard(actor, community) end)
  end

  defp command_params(args) do
    %{
      theme_preset: Map.get(args, :theme_preset),
      theme_preset_base: Map.get(args, :theme_preset_base, :use_current_base),
      # `nil` and `%{}` mean the same thing to the business merge, so the claim
      # identity must see the same value too (an omitted overwrite must not make
      # a retry with an explicit empty object look like a different intent).
      theme_overwrite: Map.get(args, :theme_overwrite) || %{}
    }
  end

  defp theme_args(%{theme_preset_base: :use_current_base} = params) do
    Map.delete(params, :theme_preset_base)
  end

  defp theme_args(params), do: params

  defp confirmation(params, updated) do
    base = ThemePreset.custom_base_preset(updated.layout.custom_theme_preset)

    with {:ok, digest} <- IntentCodec.digest_value(params.theme_overwrite || %{}) do
      data = %{
        "preset" => to_string(base),
        "config_digest" => digest
      }

      {:ok, %SaveCustomThemePresetConfirmation{data: data}}
    end
  end
end
