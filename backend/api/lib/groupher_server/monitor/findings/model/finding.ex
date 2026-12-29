defmodule GroupherServer.Monitor.Findings.Model.Finding do
  @moduledoc """
  一组重复问题及其最近一次成功检测的证据引用。

      Detector candidate -> Finding -> authorized evidence
  """

  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.monitor()
  @primary_key {:finding_id, Ecto.UUID, autogenerate: true}

  @type t :: %__MODULE__{}

  schema "findings" do
    field(:environment, :string)
    field(:scope_key, :string)
    field(:community_id, :integer)
    field(:source, :string)
    field(:component, :string)
    field(:detector, :string)
    field(:detector_version, :integer)
    field(:reason, :string)
    field(:title, :string)
    field(:evaluation_status, :string)
    field(:sample_count, :integer)
    field(:last_confirmed_at, :utc_datetime)
    field(:active, :boolean, default: true)
    field(:status, :string, default: "open")
    field(:status_version, :integer, default: 0)
    field(:disposition_at, :utc_datetime)
    field(:disposition_release, :string)
    field(:recurrence_at, :utc_datetime)
    field(:recurrence_release, :string)
    field(:recurrence_from, :utc_datetime)
    field(:recurrence_until, :utc_datetime)
    field(:recurrence_ingested_before, :utc_datetime)
    field(:recurrence_snapshot, :map)
    field(:history_until, :utc_datetime)
    field(:history_ingested_before, :utc_datetime)
    field(:occurrences, :integer)
    field(:ratio_ppm, :integer, default: 0)
    field(:metrics, :map)
    field(:evidence_refs, {:array, Ecto.UUID})
    field(:evidence_metadata, :map, default: %{})
    field(:created_at, :utc_datetime)
    field(:first_seen_at, :utc_datetime)
    field(:last_seen_at, :utc_datetime)
    field(:computed_at, :utc_datetime)
    field(:window_from, :utc_datetime)
    field(:window_until, :utc_datetime)
    field(:ingested_before, :utc_datetime)
  end
end
