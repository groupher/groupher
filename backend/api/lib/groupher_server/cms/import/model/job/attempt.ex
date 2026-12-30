defmodule GroupherServer.CMS.Import.Model.Job.Attempt do
  @moduledoc """
  由 Phoenix 授权的 Workflow 尝试。领取绑定服务主体和确定性实例。

      登记分析或应用尝试 -> 绑定服务及实例 -> 完成或失败
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias GroupherServer.CMS
  alias CMS.Import.Model.Job
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_job_attempts" do
    belongs_to(:job, Job)
    field(:phase, :string)
    field(:attempt, :integer)
    field(:plan_revision, :integer, default: 0)
    field(:unit_id, Ecto.UUID)
    field(:command_id, Ecto.UUID)
    field(:instance_id, :string)
    field(:subject, :string)

    field(:status, Ecto.Enum,
      values: [:pending, :claimed, :completed, :failed],
      default: :pending
    )

    timestamps()
  end

  @doc "从不可变登记时间起算。配置仅在排空在途任务后调整。"
  def seconds(phase) when phase in ["analyze", "apply"] do
    key = if phase == "analyze", do: :analyze_seconds, else: :apply_seconds

    value =
      Application.fetch_env!(:groupher_server, :docs_import_execution) |> Keyword.fetch!(key)

    true = is_integer(value) and value > 0
    value
  end

  def deadline(%__MODULE__{} = attempt, job) do
    expires = DateTime.add(attempt.inserted_at, seconds(attempt.phase))
    if DateTime.compare(expires, job.expires_at) == :lt, do: expires, else: job.expires_at
  end

  def due?(%__MODULE__{} = attempt) do
    attempt.status in [:pending, :claimed] and
      DateTime.compare(
        DateTime.add(attempt.inserted_at, seconds(attempt.phase)),
        DateTime.utc_now()
      ) != :gt
  end

  def changeset(attempt, attrs) do
    attempt
    |> cast(
      attrs,
      ~w(job_id phase attempt plan_revision unit_id command_id instance_id subject status)a
    )
    |> validate_required(~w(job_id phase attempt plan_revision command_id instance_id status)a)
    |> validate_number(:attempt, greater_than: 0)
    |> validate_length(:subject, max: 255)
    |> check_constraint(:phase, name: :import_job_attempts_scope)
    |> unique_constraint(:instance_id)
    |> unique_constraint([:job_id, :command_id])
    |> unique_constraint([:job_id, :plan_revision, :unit_id, :command_id])
  end
end
