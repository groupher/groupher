defmodule GroupherServer.CMS.Dashboard.Commands.SelectThemePresetConfirmation do
  @moduledoc """
  Confirms one theme preset selection with the selected preset identity.

      dashboard theme selection
        -> SelectThemePresetConfirmation
        -> Receipt persistence / recovery
  """

  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :dashboard_select_theme_preset,
    data_keys: ["preset"],
    field_types: %{"preset" => :string}
end
