defmodule GroupherServer.Monitor.Logs.Model.Event do
  @moduledoc """
  社区日志事件。稳定 event_id 用于投递去重，用户与异步处理分别保留可查询的身份。

      HTTP / Receipt / worker -> 日志写入 -> Event
  """
  use Ecto.Schema
  use Flop.Schema
  import Ecto.Changeset

  @flop_options [
    filterable: [],
    sortable: [:occurred_at, :event_id],
    pagination_types: [:first]
  ]

  @primary_key {:event_id, Ecto.UUID, autogenerate: true}
  @schema_prefix Helper.Constant.DBPrefix.monitor()
  schema "log_events" do
    field(:environment, :string)
    field(:community_id, :integer)
    field(:occurred_at, :utc_datetime)
    field(:component, :string)
    field(:event, :string)
    field(:level, :string)
    field(:outcome, :string)
    field(:request_id, :string)
    field(:initiator_type, :string)
    field(:initiator_key, :string)
    field(:command_id, Ecto.UUID)
    field(:operation_ref, Ecto.UUID)
    field(:job_id, :integer)
    field(:attempt, :integer)
    field(:phase, :string)
    field(:duration_ms, :integer)
    field(:error_code, :string)
    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(event, attrs) do
    event
    |> cast(attrs, __schema__(:fields) -- [:environment, :inserted_at, :updated_at])
    |> validate_required([:community_id, :occurred_at, :component, :event, :level, :outcome])
    |> validate_inclusion(:component, ["command", "ticket_projection"])
    |> validate_inclusion(:level, ["info", "warning", "error"])
    |> validate_number(:duration_ms, greater_than_or_equal_to: 0)
    |> validate_number(:attempt, greater_than: 0)
    |> foreign_key_constraint(:community_id, name: :log_events_community_id_fkey)
    |> unique_constraint(:event_id, name: :log_events_pkey)
  end
end
