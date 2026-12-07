defmodule GroupherServer.AlertWall.ReportReview do
  @moduledoc """
  在举报提交时登记审核任务。任务在独立事务中基于当前处理项和版本决定是否限制内容。

      Report -> committed review job -> current item and version -> CMS restriction
  """

  import Ecto.Query

  alias GroupherServer.{AlertWall, CMS, Jobs, Repo}
  alias AlertWall.Model.{Item, UserReport}

  @doc "与举报一起提交审核任务，避免提交成功后丢失审核意图。"
  def enqueue(%UserReport{owner: :cms, id: id}) do
    Jobs.report_threshold(id)
  end

  def enqueue(%UserReport{}), do: {:ok, :not_applicable}

  @doc "检查已提交举报对应的处理项和当前内容版本。"
  def evaluate(report_id) when is_integer(report_id) do
    case Repo.get(UserReport, report_id) do
      %UserReport{owner: :cms} = report ->
        case Repo.get(Item, report.item_id) do
          %Item{status: :open} = item -> evaluate(report, item)
          _ -> {:ok, :skipped}
        end

      _ ->
        {:ok, :skipped}
    end
  end

  defp evaluate(report, item) do
    threshold = CMS.report_threshold()

    if AlertWall.Persist.active_reporter_count(item.id, report.observed_version) < threshold do
      {:ok, :below_threshold}
    else
      Repo.transaction(fn ->
        case apply_current_threshold(report, item, threshold) do
          {:ok, result} -> result
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  defp apply_current_threshold(report, item, threshold) do
    facts = %{
      owner: :cms,
      item_id: item.id,
      target_type: report.target_type,
      target_id: report.target_id,
      community_id: item.community_id,
      observed_version: report.observed_version,
      operation_ref: report.operation_ref
    }

    with {:ok, target} <- CMS.validate_report_target_in_transaction(facts),
         %Item{status: :open, version: version} when version == item.version <-
           Repo.one(from(current in Item, where: current.id == ^item.id, lock: "FOR UPDATE")),
         count <- AlertWall.Persist.active_reporter_count(item.id, report.observed_version),
         true <- count >= threshold do
      CMS.apply_report_threshold_in_transaction(
        Map.put(facts, :active_reporter_count, count),
        target
      )
    else
      {:error, %{reason: reason}}
      when reason in [
             :review_content_changed,
             :lifecycle_not_found,
             :article_not_found,
             :invalid_review_block
           ] ->
        {:ok, :skipped}

      {:error, :article_not_found} ->
        {:ok, :skipped}

      {:error, _reason} = error ->
        error

      _ ->
        {:ok, :skipped}
    end
  end
end
