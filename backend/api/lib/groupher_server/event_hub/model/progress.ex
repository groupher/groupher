defmodule GroupherServer.EventHub.Model.Progress do
  @moduledoc """
  目标请求代次、领取快照和应用进度。

      requested -> captured_requested -> applied
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.default()
  @primary_key {:id, Ecto.UUID, autogenerate: false}

  schema "event_hub_progress" do
    field(:target_key, :string)
    field(:requested, :integer)
    field(:applied, :integer, default: 0)
    field(:captured_requested, :integer)
    field(:oldest_pending_at, :utc_datetime)
    field(:last_applied_at, :utc_datetime)
    field(:listener_key, :string)
    field(:status, Ecto.Enum, values: [:pending, :claimed, :failed], default: :pending)
    field(:available_at, :utc_datetime)
    field(:lease_until, :utc_datetime)
    field(:claim_generation, :integer, default: 0)
    field(:attempts, :integer, default: 0)
    field(:failure_generation, :integer, default: 0)
    field(:last_error_code, :string)
    timestamps(type: :utc_datetime)
  end
end
