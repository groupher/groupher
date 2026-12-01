defmodule GroupherServer.CMS.Dashboard.Commands.UpdateSectionConfirmation do
  @moduledoc """
  Confirms one Dashboard section update with the submitted section identity and value digest.

      dashboard section update
        -> UpdateSectionConfirmation
        -> Receipt persistence / recovery
  """

  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :dashboard_update_section,
    data_keys: [
      "section",
      "value",
      "value_digest",
      "pagi_mode",
      "pagi_mobile_mode",
      "pagi_revision"
    ],
    field_types: %{
      "section" => :string,
      "value" => {:nullable, :json},
      "value_digest" => :string,
      "pagi_mode" => {:nullable, :string},
      "pagi_mobile_mode" => {:nullable, :string},
      "pagi_revision" => {:nullable, :integer}
    }
end
