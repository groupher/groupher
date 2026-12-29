defmodule GroupherServer.CMS.Interactions.Reactions.CollectChange do
  @moduledoc """
  Applies the collect fact and its reliable event inside a caller-owned transaction.

  The top-level Collect Command and the Accounts collect-folder Command both call this step
  only after their pipeline gate has returned the canonical Article.

      Collect pipeline change stage
        -> CollectChange
        -> collect fact / InteractionEvent
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Artiment.Matcher
  alias CMS.Interactions.{ErrorCat, Events, Persist}
  alias CMS.Model.ArticleCollect

  @doc "Applies one idempotent collect set-state change in the existing transaction."
  @spec apply(struct(), User.t(), :add | :remove, Ecto.UUID.t()) ::
          {:ok, {struct(), :changed | :unchanged}} | {:error, term()}
  def apply(canonical, %User{} = actor, operation, operation_ref)
      when operation in [:add, :remove] do
    with true <- Repo.in_transaction?(),
         {:ok, %{collection?: true} = info} <- Matcher.match_interaction(canonical),
         {:ok, :admitted} <- Events.admit_write(),
         {:ok, fact_id} <- change_fact(canonical, info, actor, operation),
         {:ok, change} <-
           Events.record_change(
             canonical,
             actor,
             :collect,
             "fixed",
             operation,
             fact_id,
             operation_ref
           ) do
      {:ok, {canonical, change}}
    else
      false -> {:error, :pipeline_transaction_required}
      {:ok, %{collection?: false}} -> {:error, ErrorCat.unsupported_artiment("Comment")}
      {:error, _reason} = error -> error
    end
  end

  @doc "Attaches a folder to the current collect fact."
  def attach_folder(article, user, folder) do
    with {:ok, collect} <- Persist.find_collect(article, user),
         {:ok, attached} <- Persist.attach_collect_folder(collect, folder) do
      {:ok, attached}
    end
  end

  defp change_fact(article, info, actor, :add) do
    now = DateTime.utc_now(:second)

    attrs =
      %{
        user_id: actor.id,
        thread: info.artiment,
        collect_folders: [],
        inserted_at: now,
        updated_at: now
      }
      |> Map.put(info.foreign_key, article.id)

    Persist.insert_fact_id(
      ArticleCollect,
      attrs,
      collect_conflict_target(info.foreign_key),
      "collect"
    )
  end

  defp change_fact(article, info, actor, :remove) do
    foreign_key = info.foreign_key

    query =
      from(collect in ArticleCollect,
        where: field(collect, ^foreign_key) == ^article.id and collect.user_id == ^actor.id
      )

    Persist.delete_fact_id(query, "collect")
  end

  defp collect_conflict_target(:article_id) do
    {:unsafe_fragment, "(user_id, article_id) WHERE article_id IS NOT NULL"}
  end

  defp collect_conflict_target(foreign_key), do: [:user_id, foreign_key]
end
