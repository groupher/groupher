defmodule GroupherServer.CMS.Review.Threshold do
  @moduledoc """
  Applies the report-count visibility restriction from a locked current target.

      SubmitReport transaction
        -> Review.Threshold
          -> Review.Restrictions
  """

  alias GroupherServer.{CMS, Repo}

  @doc "Applies a report threshold hold atomically with the report that crosses it."
  def apply_report_in_transaction(
        %{owner: :cms, active_reporter_count: count} = report,
        %{type: type, reported_target_id: target_id} = locked_target
      )
      when is_integer(report.item_id) and is_integer(report.observed_version) and
             is_integer(count) and count >= 0 and type == report.target_type and
             target_id == report.target_id do
    scope_key =
      if is_nil(report.community_id), do: "platform", else: "community:#{report.community_id}"

    with true <- Repo.in_transaction?(),
         {:ok, context} <- threshold_context(report, scope_key, locked_target),
         {:ok, :pass} <- maybe_apply(context, report, count) do
      {:ok, :pass}
    else
      false -> {:error, CMS.ErrorCat.review_transition_requires_transaction()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.ErrorCat.invalid_review_block()}
    end
  end

  def apply_report_in_transaction(_report, _locked_target) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp threshold_context(
         %{target_type: :comment},
         _report_community_scope,
         %{target: %{thread: thread}} = locked_target
       )
       when thread in [:post, :blog, :changelog, :doc] do
    {:ok, %{locked_target | scope_key: "platform"}}
  end

  defp threshold_context(%{target_type: :comment}, _scope_key, _locked_target) do
    {:error, CMS.ErrorCat.invalid_review_block()}
  end

  defp threshold_context(_report, scope_key, %{scope_key: scope_key} = locked_target) do
    {:ok, locked_target}
  end

  defp threshold_context(report, scope_key, _locked_target) do
    CMS.Review.load_for_update("#{report.target_type}:#{report.target_id}", scope_key)
  end

  defp maybe_apply(context, report, count) do
    threshold = CMS.Review.Config.report_threshold()

    if count < threshold do
      {:ok, :pass}
    else
      apply_hold(context, report)
    end
  end

  defp apply_hold(context, report) do
    CMS.Review.Restrictions.apply(context.lifecycle, %{
      scope_key: context.scope_key,
      type: :report_threshold_hold,
      source: :domain,
      source_ref: "report_threshold:item:#{report.item_id}",
      operation_ref: report.operation_ref,
      applied_at: DateTime.utc_now(:second)
    })
    |> case do
      {:ok, _restriction} -> {:ok, :pass}
      {:error, _reason} = error -> error
    end
  end
end
