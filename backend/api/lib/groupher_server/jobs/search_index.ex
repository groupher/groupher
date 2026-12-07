defmodule GroupherServer.Jobs.SearchIndex do
  @moduledoc """
  Dispatches the closed set of Article search-index maintenance actions to the
  CMS search indexer. Payload values are converted only from existing atoms,
  preventing a persisted job from creating arbitrary runtime atoms.

  Business position:

      Article write / metrics change
        -> Oban
        -> SearchIndex action + thread + article id
        -> CMS.SearchArtiments.Indexer
        -> external search index state
  """

  use Oban.Worker,
    queue: GroupherServer.Jobs.Config.queue(:search_index),
    max_attempts: GroupherServer.Jobs.Config.max_attempts(:search_index),
    unique: GroupherServer.Jobs.Config.unique(:search_index)

  alias GroupherServer.{CMS, Jobs}
  alias Jobs.Workflow

  @doc """
  Runs one closed-vocabulary Article search-index action from an Oban payload.

  ## Examples

      perform(%Oban.Job{args: %{
        "action" => "upsert_article",
        "thread" => "post",
        "ref" => Ecto.UUID.generate()
      }})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"action" => "upsert_article", "thread" => thread, "ref" => article_id}
      }) do
    CMS.search_artiments_indexer_upsert_article(
      String.to_existing_atom(thread),
      article_id
    )
  end

  def perform(%Oban.Job{
        args: %{"action" => "sync_article_metrics", "thread" => "post", "ref" => article_id},
        id: id,
        worker: worker,
        conf: %Oban.Config{prefix: prefix}
      })
      when is_integer(id) do
    case Workflow.older_post_search_metrics_job(id, worker, article_id, prefix) do
      {:ok, true} -> {:snooze, 1}
      {:ok, false} -> CMS.search_artiments_indexer_sync_article_metrics(:post, article_id)
    end
  end

  def perform(%Oban.Job{
        args: %{"action" => "sync_article_metrics", "thread" => thread, "ref" => article_id}
      }) do
    CMS.search_artiments_indexer_sync_article_metrics(
      String.to_existing_atom(thread),
      article_id
    )
  end

  def perform(%Oban.Job{
        args: %{"action" => "delete_article", "thread" => thread, "ref" => article_id}
      }) do
    CMS.search_artiments_indexer_delete_article(
      String.to_existing_atom(thread),
      article_id
    )
  end
end
