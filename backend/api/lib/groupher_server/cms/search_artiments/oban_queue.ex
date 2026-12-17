defmodule GroupherServer.CMS.SearchArtiments.ObanQueue do
  @moduledoc """
  Oban-backed persistent queue for Search Artiments indexing jobs.

  Business position:

      Resolver / Oban
        -> CMS.SearchArtiments
        -> Oban
        -> search platform
  """

  require Logger
  alias GroupherServer.{CMS, Jobs}

  @behaviour CMS.SearchArtiments.QueueAdapter

  @impl true
  @doc """
  Enqueues one search indexing job through the Oban queue.

  In seed environments enqueueing is skipped. Enqueue failures are logged and
  reported via telemetry. Post metrics insert contention with no durable
  pending job is returned to the Outbox so it can retry delivery.

  ## Examples

      Oban.enqueue({:upsert_article, :post, article_id})

  """
  def enqueue(job) do
    if Application.get_env(:groupher_server, :env) == :seed_prod do
      {:ok, :pass}
    else
      enqueue_safely(job)
    end
  end

  defp enqueue_safely({action, thread, ref} = job) do
    case Jobs.search_index(action, thread, ref) do
      {:ok, _job} ->
        {:ok, :pass}

      {:error, :search_metrics_enqueue_in_progress} = error ->
        error

      {:error, reason} ->
        report_failure(job, reason)
        {:ok, :pass}
    end
  rescue
    error ->
      report_failure(job, Exception.format(:error, error, __STACKTRACE__))
      {:ok, :pass}
  catch
    error_type, reason ->
      report_failure(job, Exception.format(error_type, reason, __STACKTRACE__))
      {:ok, :pass}
  end

  defp report_failure({action, thread, ref}, reason) do
    metadata = %{
      queue: :search,
      action: action,
      thread: thread,
      ref: ref,
      reason: inspect(reason)
    }

    Logger.error("Search indexing job enqueue failed", Map.to_list(metadata))

    :telemetry.execute(
      [:groupher, :search_artiments, :queue, :enqueue],
      %{failures: 1},
      Map.put(metadata, :status, :error)
    )
  end
end
