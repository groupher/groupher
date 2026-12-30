defmodule GroupherServer.CMS.Import.Model.Job do
  @moduledoc """
  社区级导入任务。来源和发起命令在分析前固定，目标及执行尝试独立存放。

      社区、操作者与命令 -> 分析任务 -> 计划版本和单元回执
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias GroupherServer.{Accounts, CMS}
  alias CMS.Import.Model.Connection
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]
  @statuses ~w(analyzing reviewing processing applying completed failed cancelled expired)a
  @required ~w(community_id actor_id connection_id command_id source_info expires_at status)a
  @optional ~w(plan_revision dataset_ref dataset_digest source_revision progress result error_code retryable completed_at)a

  @type t :: %__MODULE__{}

  schema "import_jobs" do
    field(:hash_id, Ecto.UUID, autogenerate: true)
    belongs_to(:community, CMS.Model.Community)
    belongs_to(:actor, Accounts.Model.User)
    belongs_to(:connection, Connection)
    field(:command_id, Ecto.UUID)
    field(:thread, Ecto.Enum, values: [:doc], default: :doc)
    field(:status, Ecto.Enum, values: @statuses, default: :analyzing)
    field(:source_info, :map)
    field(:expires_at, :utc_datetime)
    field(:plan_revision, :integer, default: 0)
    field(:dataset_ref, :string)
    field(:dataset_digest, :string)
    field(:source_revision, :string)
    field(:progress, :map, default: %{})
    field(:result, :map, default: %{})
    field(:error_code, :string)
    field(:retryable, :boolean, default: false)
    field(:completed_at, :utc_datetime)
    timestamps()
  end

  def statuses, do: @statuses

  def changeset(job, attrs) do
    job
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
    |> validate_number(:plan_revision, greater_than_or_equal_to: 0)
    |> validate_length(:dataset_ref, max: 255)
    |> validate_format(:dataset_digest, ~r/\A[0-9a-f]{64}\z/)
    |> validate_length(:source_revision, max: 255)
    |> validate_length(:error_code, max: 120)
    |> foreign_key_constraint(:connection_id, name: :import_jobs_connection_fk)
    |> unique_constraint([:community_id, :actor_id, :connection_id, :command_id],
      name: :import_jobs_command_index
    )
    |> unique_constraint(:hash_id)
  end
end
