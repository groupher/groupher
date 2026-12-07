defmodule GroupherServer.AlertWall.Commands.SubmitReport do
  @moduledoc """
  Persists a user report through AlertWall and the shared CommandPipeline Receipt.

  Business position:

      GraphQL report command
        -> SubmitReport CommandPipeline + Receipt
          -> target owner validates canonical subject
            -> AlertWall persists report and item
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, AlertWall, CMS, Repo}
  alias AlertWall.Model.UserReport
  alias CMS.Command.ConfirmationDefinition

  defmodule Target do
    @moduledoc """
    Canonical AlertWall report target resolved by its owning context.

        CMS/Accounts resolver -> typed Target -> SubmitReport CommandPipeline
    """
    defstruct [
      :owner,
      :target_type,
      :target_id,
      :parent_article_id,
      :community_id,
      :reported_in_community_id,
      :observed_version
    ]
  end

  @report_types [:spam, :harassment, :illegal_content, :impersonation, :other]

  @pipeline operation: :alert_wall_submit_report,
            access: :user,
            target: :target,
            params: [:report_type, :details],
            confirmation: __MODULE__.Confirmation

  defmodule Confirmation do
    @moduledoc """
    Receipt confirmation containing the canonical report result.

    Business position:

        SubmitReport CommandPipeline -> Receipt -> canonical AlertWall report
    """

    use ConfirmationDefinition,
      operation: :alert_wall_submit_report,
      data_keys: ["report_id"],
      field_types: %{"report_id" => :integer},
      transient_fields: [:report]
  end

  @doc "Submits a report for a target already resolved and authorized by CMS."
  def execute(target, report_type, details, actor, command_id)
      when is_map(target) and report_type in @report_types and is_binary(details) do
    execute_pipeline(struct(Target, target), report_type, details, actor, command_id)
  end

  def execute(_target, _report_type, _details, _actor, _command_id) do
    {:error, AlertWall.ErrorCat.invalid_report()}
  end

  receipt_pipeline execute_pipeline(target, report_type, details, actor, command_id) do
    prepare(fn -> prepare(target, report_type, details) end)
    gate(fn prepared -> authorize(prepared, actor) end)
    change(fn prepared, operation_ref -> submit(prepared, actor, operation_ref) end)
    confirm(fn confirmation -> {:ok, confirmation} end)
    present(&present_report/1)
  end

  defp prepare(%Target{} = target, report_type, details) do
    with true <- valid_target?(target),
         true <- String.length(details) <= 8_000 do
      attrs =
        target
        |> Map.put(:report_type, report_type |> Atom.to_string() |> String.upcase())
        |> Map.put(:details, details)

      {:ok, attrs,
       target: {attrs.target_type, attrs.target_id},
       params: %{
         report_type: report_type,
         details: details,
         community_id: attrs.community_id,
         reported_in_community_id: attrs.reported_in_community_id,
         observed_version: attrs.observed_version
       }}
    else
      _ -> {:error, AlertWall.ErrorCat.invalid_report()}
    end
  end

  defp authorize(prepared, %{id: id}) when is_integer(id), do: {:ok, prepared}
  defp authorize(_prepared, _actor), do: {:error, CMS.permission_denied_error()}

  defp submit(prepared, %{id: reporter_id}, operation_ref) do
    attrs = Map.put(prepared, :reporter_id, reporter_id)

    with {:ok, locked_target} <- validate_current_target(attrs),
         {:ok, %UserReport{} = report, item_status} <-
           AlertWall.Persist.submit_new_receipt_report_in_transaction(attrs, operation_ref),
         {:ok, :pass} <- apply_threshold(report, locked_target, item_status) do
      {:ok, %Confirmation{data: %{"report_id" => report.id}, report: report}}
    end
  end

  defp apply_threshold(%UserReport{owner: :cms} = report, locked_target, item_status) do
    facts =
      report
      |> Map.take([
        :owner,
        :item_id,
        :target_type,
        :target_id,
        :community_id,
        :observed_version,
        :operation_ref
      ])
      |> Map.put(
        :active_reporter_count,
        active_reporter_count(report, item_status)
      )

    CMS.apply_report_threshold_in_transaction(facts, locked_target)
  end

  defp apply_threshold(_report, :pass, _item_status), do: {:ok, :pass}

  defp active_reporter_count(_report, :created), do: 1

  defp active_reporter_count(report, :existing) do
    AlertWall.Persist.active_reporter_count(report.item_id, report.observed_version)
  end

  defp validate_current_target(%{owner: :cms} = attrs) do
    CMS.validate_report_target_in_transaction(attrs)
  end

  defp validate_current_target(%{
         owner: :accounts,
         target_id: target_id,
         reporter_id: reporter_id
       }) do
    case Accounts.profiles_validate_report_target(target_id, reporter_id) do
      {:ok, :pass} -> {:ok, :pass}
      {:error, _reason} -> {:error, AlertWall.ErrorCat.invalid_report()}
    end
  end

  defp present_report(%Confirmation{
         data: %{"report_id" => id},
         report: %UserReport{id: id} = report
       }) do
    {:ok, report}
  end

  defp present_report(%Confirmation{data: %{"report_id" => report_id}}) do
    case Repo.get(UserReport, report_id) do
      %UserReport{} = report -> {:ok, report}
      nil -> {:error, AlertWall.ErrorCat.invalid_report()}
    end
  end

  defp present_report(_confirmation), do: {:error, AlertWall.ErrorCat.invalid_report()}

  defp valid_target?(
         %{
           owner: owner,
           target_type: target_type,
           target_id: target_id
         } = target
       ) do
    owner in [:cms, :accounts] and
      ((owner == :cms and target_type in [:article, :comment]) or
         (owner == :accounts and target_type == :user)) and
      is_binary(target_id) and target_id != "" and
      (owner != :cms or
         (is_integer(Map.get(target, :observed_version)) and target.observed_version > 0))
  end
end
