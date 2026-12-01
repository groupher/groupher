defmodule GroupherServer.CMS.Dashboard.Commands.SelectThemePreset do
  @moduledoc """
  Selects a dashboard theme preset inside the command receipt identity.

      Dashboard facade
        -> SelectThemePreset.execute
        -> Receipt claim / recovery
        -> CMS.Gate community transaction
        -> ThemePresets + Dashboard.Persist
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.CMS
  alias CMS.Dashboard.{Effects, Persist, Presenter, ThemePresets}
  alias CMS.Dashboard.Commands.SelectThemePresetConfirmation
  alias CMS.Model.{Community, CommunityDashboard}
  alias Helper.T

  @doc """
  Selects a built-in or previously saved custom theme preset.

  ## Examples

      execute(...)
      #=> {:ok, value}
  """
  @spec execute(Community.t(), map(), term(), Ecto.UUID.t()) ::
          T.domain_res(CommunityDashboard.t())
  def execute(%Community{} = community, args, actor, command_id) do
    run_select(community, command_params(args), actor, command_id)
  end

  @pipeline operation: :dashboard_select_theme_preset,
            confirmation: SelectThemePresetConfirmation,
            target: :community,
            params: :params
  receipt_pipeline run_select(community, params, actor, command_id) do
    gate(fn candidate ->
      CMS.Gate.check_in_transaction(actor, :dashboard_theme_update, candidate)
    end)

    change(fn canonical, operation_ref ->
      with {:ok, dashboard} <- Persist.get_or_insert_dashboard(canonical),
           {:ok, updated} <- ThemePresets.select(dashboard, params),
           {:ok, _event} <- Effects.enqueue_presentation_changed(canonical, operation_ref) do
        {:ok, updated}
      end
    end)

    confirm(fn _updated -> confirmation(params) end)

    present(fn _confirmation -> Presenter.dashboard(actor, community) end)
  end

  defp command_params(args) do
    %{theme_preset: Map.get(args, :theme_preset)}
  end

  defp confirmation(params) do
    data = %{"preset" => to_string(params.theme_preset)}
    {:ok, %SelectThemePresetConfirmation{data: data}}
  end
end
