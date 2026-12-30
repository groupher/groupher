defmodule GroupherServer.CMS.Import.Model.Job.Target do
  @moduledoc """
  计划版本内的明确目标。新建集合在首次提交前仅保留规格。

      选择来源集合 -> 绑定已有集合或新建规格 -> 提交后登记集合 ID
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias GroupherServer.CMS
  alias CMS.Import.Model.Job
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_job_targets" do
    belongs_to(:job, Job)
    field(:community_id, :integer)
    field(:plan_revision, :integer)
    field(:target_key, :string)
    field(:source_collection_keys, {:array, :string})
    field(:collection_id, Ecto.UUID)
    field(:new_collection_spec, :map)
    field(:target_revision, :string)
    field(:target_tree, :map)
    field(:preview_ref, :string)
    field(:counts, :map)
    field(:bad_smells, {:array, :map})
    timestamps()
  end

  def changeset(target, attrs) do
    target
    |> cast(
      attrs,
      ~w(job_id community_id plan_revision target_key collection_id new_collection_spec)a
    )
    |> validate_required(~w(job_id community_id plan_revision target_key)a)
    |> validate_length(:target_key, max: 128)
    |> validate_number(:plan_revision, greater_than: 0)
    |> check_constraint(:collection_id, name: :import_job_targets_binding)
    |> foreign_key_constraint(:collection_id, name: :import_job_targets_collection_fk)
    |> unique_constraint([:job_id, :plan_revision, :target_key])
    |> unique_constraint([:job_id, :plan_revision, :collection_id])
  end
end
