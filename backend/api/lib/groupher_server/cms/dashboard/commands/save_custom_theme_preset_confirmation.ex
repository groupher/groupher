defmodule GroupherServer.CMS.Dashboard.Commands.SaveCustomThemePresetConfirmation do
  @moduledoc """
  Confirms one custom theme preset save with its base preset and configuration digest.

      dashboard custom theme save
        -> SaveCustomThemePresetConfirmation
        -> Receipt persistence / recovery
  """

  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :dashboard_save_custom_theme_preset,
    data_keys: ["preset", "config_digest"],
    field_types: %{
      "preset" => :string,
      "config_digest" => :string
    }
end
