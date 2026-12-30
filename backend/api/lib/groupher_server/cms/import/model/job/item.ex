defmodule GroupherServer.CMS.Import.Model.Job.Item do
  @moduledoc """
  One selected source document and its bounded staging status.

  See `docs/import/article-publish-import-refactor.md` for terminal item outcomes.

  Business position:

      Dashboard
        -> Content Import service
        -> CMS.Import
        -> Item
        -> Repo
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias GroupherServer.CMS

  alias CMS.Import.Model.Job
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  @content_statuses ~w(pending ready skipped failed)a
  @required_fields ~w(job_id plan_revision unit_id content_key source_digest content_status)a
  @optional_fields ~w(skip_code error_code error_message error_stage body_hash result_digest)a

  @type t :: %__MODULE__{}

  schema "import_job_items" do
    belongs_to(:job, Job)

    field(:plan_revision, :integer)
    field(:unit_id, Ecto.UUID)
    field(:content_key, :string)
    field(:source_digest, :string)
    field(:result_digest, :string)
    field(:content_status, Ecto.Enum, values: @content_statuses, default: :pending)
    field(:skip_code, :string)
    field(:error_code, :string)
    field(:error_message, :string)
    field(:error_stage, :string)
    field(:body_hash, :string)

    timestamps(type: :utc_datetime)
  end

  @doc "Builds one selected source document and bounded staging-outcome changeset."
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(%__MODULE__{} = item, attrs) do
    item
    |> cast(attrs, @required_fields ++ @optional_fields)
    |> validate_required(@required_fields)
    |> validate_inclusion(:content_status, @content_statuses)
    |> validate_number(:plan_revision, greater_than: 0)
    |> validate_length(:content_key, min: 1, max: 1024)
    |> validate_format(:source_digest, ~r/\A[0-9a-f]{64}\z/)
    |> validate_format(:result_digest, ~r/\A[0-9a-f]{64}\z/)
    |> validate_format(:body_hash, ~r/\A[0-9a-f]{64}\z/)
    |> validate_inclusion(:skip_code, ["content_too_large"])
    |> validate_length(:error_code, min: 1, max: 120)
    |> validate_length(:error_message, min: 1, max: 2_000)
    |> validate_inclusion(:error_stage, ["source", "conversion", "validation"])
    |> foreign_key_constraint(:job_id)
    |> unique_constraint([:job_id, :plan_revision, :unit_id, :content_key],
      name: :import_job_items_unit_content_index
    )
  end
end
