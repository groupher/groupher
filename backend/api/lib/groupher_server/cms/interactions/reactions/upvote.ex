defmodule GroupherServer.CMS.Interactions.Reactions.Upvote do
  @moduledoc """
  Owns the complete idempotent Article and Comment upvote flow.

      CMS.Interactions
        -> Gate canonical Artiment
        -> authoritative upvote row changed/unchanged
        -> Projection in the same transaction
        -> post-commit events and search metrics
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  import Ecto.Query

  alias GroupherServer.{Accounts, Analysis, CMS, Repo}

  alias Accounts.Model.User
  alias CMS.Artiment.Matcher
  alias CMS.{Gate, Interactions}
  alias Interactions.{Config, Effects, ErrorCat, Persist, Projection}
  alias CMS.Interactions.Reactions.UpvoteConfirmation, as: Confirmation
  alias CMS.Model.{Article, ArticleUpvote, Comment, CommentUpvote, Community}

  alias Helper.T

  @article_threads Config.article_threads()

  @type change :: :changed | :unchanged

  @doc """
  Adds an upvote as an idempotent set-state command.

  ## Examples

      Reactions.Upvote.add(canonical_input, actor)

  """
  @spec add(struct(), User.t(), Ecto.UUID.t()) :: T.domain_res(struct())
  def add(artiment, %User{} = actor, command_id) do
    execute_add(artiment, :add, actor, command_id)
  end

  @doc """
  Removes an upvote as an idempotent set-state command.

  ## Examples

      Reactions.Upvote.remove(canonical_input, actor)

  """
  @spec remove(struct(), User.t(), Ecto.UUID.t()) :: T.domain_res(struct())
  def remove(artiment, %User{} = actor, command_id) do
    execute_remove(artiment, :remove, actor, command_id)
  end

  @pipeline operation: :upvote_add,
            confirmation: Confirmation,
            target: :input,
            params: [:operation]

  receipt_pipeline execute_add(input, operation, actor, command_id) do
    prepare(fn -> Matcher.match_interaction(input) end)
    gate(fn info -> gate_upvote(input, info, actor) end)

    change(fn {canonical, info}, operation_ref ->
      change_upvote(canonical, info, actor, operation, operation_ref)
    end)

    confirm(fn {canonical, change} -> confirmation(canonical, operation, change) end)
    present(fn confirmation -> present_reaction(confirmation, input, command_id) end)
  end

  @pipeline operation: :upvote_remove,
            confirmation: Confirmation,
            target: :input,
            params: [:operation]

  receipt_pipeline execute_remove(input, operation, actor, command_id) do
    prepare(fn -> Matcher.match_interaction(input) end)
    gate(fn info -> gate_upvote(input, info, actor) end)

    change(fn {canonical, info}, operation_ref ->
      change_upvote(canonical, info, actor, operation, operation_ref)
    end)

    confirm(fn {canonical, change} -> confirmation(canonical, operation, change) end)
    present(fn confirmation -> present_reaction(confirmation, input, command_id) end)
  end

  defp gate_upvote(input, %{artiment: :post}, actor) do
    with {:ok, eligible} <- Gate.post_upvote_query(actor, input) do
      article = %Article{
        id: input.id,
        thread: :post,
        community: %Community{id: input.community.id}
      }

      {:ok, {article, eligible}}
    end
  end

  defp gate_upvote(input, info, actor), do: gate_target(input, info, actor)

  defp gate_target(input, info, actor) do
    with {:ok, canonical} <- Gate.check_interaction_in_transaction(actor, :upvote, input) do
      {:ok, {canonical, info}}
    end
  end

  defp change_upvote(post, %Ecto.Query{} = eligible, actor, operation, operation_ref) do
    case change_fact(post, eligible, actor, operation) do
      {:ok, nil} -> {:ok, {post, :unchanged}}
      {:ok, fact_id} -> record_post_upvote(post, actor, operation, fact_id, operation_ref)
      {:error, _reason} = error -> error
    end
  end

  defp change_upvote(canonical, info, actor, operation, operation_ref) do
    with {:ok, fact_id} <- change_fact(canonical, info, actor, operation),
         change = if(is_nil(fact_id), do: :unchanged, else: :changed),
         {:ok, projection} <- sync_state(canonical, actor, operation, change),
         {:ok, _} <-
           record_metric(canonical, operation, projection, operation_ref,
             user_id: actor.id,
             fact_id: fact_id
           ),
         {:ok, _} <- maybe_achieve(canonical, actor, operation, change),
         {:ok, _} <- enqueue_effect(canonical, operation, actor, operation_ref, change) do
      {:ok, {canonical, change}}
    end
  end

  defp record_post_upvote(post, actor, operation, fact_id, operation_ref) do
    with {:ok, context} <-
           Analysis.metric_event_prepare_post_action(
             post.id,
             post.community.id,
             actor.id,
             :upvote
           ),
         {:ok, projection} <- project_post_upvote(post, actor, operation),
         {:ok, _} <-
           Analysis.metric_event_append_post_upvote(
             context,
             operation,
             operation_ref,
             fact_id,
             projection
           ),
         {:ok, _} <-
           Effects.post_upvote_changed(
             post,
             actor,
             context.author_user_id,
             operation,
             operation_ref
           ) do
      {:ok, {post, :changed}}
    end
  end

  defp project_post_upvote(post, actor, :add), do: Projection.add_post_upvote(post.id, actor.id)

  defp project_post_upvote(post, actor, :remove) do
    Projection.remove_post_upvote(post.id, actor.id)
  end

  defp confirmation(canonical, operation, change) do
    {:ok,
     %Confirmation{
       data: %{
         "target_id" => to_string(canonical.id),
         "target_type" => interaction_resource_type(canonical),
         "operation" => Atom.to_string(operation),
         "outcome" => Atom.to_string(change)
       }
     }}
  end

  defp sync_state(_canonical, _actor, _operation, :unchanged), do: {:ok, :pass}

  defp sync_state(canonical, actor, :add, :changed), do: Projection.add_upvote(canonical, actor)

  defp sync_state(canonical, actor, :remove, :changed) do
    Projection.remove_upvote(canonical, actor)
  end

  defp record_metric(%Comment{}, _, _, _, _), do: {:ok, :pass}
  defp record_metric(_, _, :pass, _, _), do: {:ok, :pass}

  defp record_metric(article, operation, projection, operation_ref, fact) do
    metric = if operation == :add, do: :upvote_added, else: :upvote_removed

    snapshot = [
      total_after: projection.upvotes_count,
      interaction_revision: projection.interaction_revision,
      occurred_at: projection.interaction_snapshot_at
    ]

    GroupherServer.Analysis.metric_event_append_article_action(
      article,
      operation_ref,
      metric,
      fact ++ snapshot
    )
  end

  defp maybe_achieve(%Comment{}, _actor, _operation, _change), do: {:ok, :pass}
  defp maybe_achieve(_article, _actor, _operation, :unchanged), do: {:ok, :pass}
  defp maybe_achieve(_article, _actor, :remove, :changed), do: {:ok, :pass}

  defp maybe_achieve(article, _actor, :add, :changed) do
    case Accounts.achievements_achieve(author_user(article), :inc, :upvote) do
      {:ok, _achievement} -> {:ok, :pass}
      {:error, _reason} = error -> error
    end
  end

  defp enqueue_effect(_canonical, _operation, _actor, _operation_ref, :unchanged) do
    {:ok, :pass}
  end

  defp enqueue_effect(canonical, operation, actor, operation_ref, :changed) do
    Effects.upvote_changed(canonical, actor, operation, operation_ref)
  end

  defp interaction_resource_type(%Comment{}), do: "comment"
  defp interaction_resource_type(_article), do: "article"

  defp author_user(%{author: %{user_id: user_id}}), do: %User{id: user_id}

  defp author_user(%Article{id: article_id}) do
    user_id =
      Repo.one!(
        from(article in Article,
          join: author in assoc(article, :author),
          where: article.id == ^article_id,
          select: author.user_id
        )
      )

    %User{id: user_id}
  end

  defp present_reaction(%Confirmation{data: data}, input, command_id) do
    outcome = if data["outcome"] == "unchanged", do: :unchanged, else: :changed
    {:ok, put_reaction_metadata(input, command_id, outcome)}
  end

  defp present_reaction(data, input, command_id) when is_map(data) do
    present_reaction(%Confirmation{data: data}, input, command_id)
  end

  defp put_reaction_metadata(canonical, command_id, outcome) do
    canonical
    |> Map.put(:command_id, command_id)
    |> Map.put(:reaction_outcome, outcome)
  end

  @doc """
  Returns paged users for an already-scoped Article upvote set.

  ## Examples

      Reactions.Upvote.users(article, %{page: 1, size: 20})

  """
  @spec users(struct(), GroupherServer.Pagi.Params.t() | nil) :: {:ok, term()} | {:error, term()}
  def users(article, pagi) do
    case Matcher.match_interaction(article) do
      {:ok, %{artiment: artiment}} when artiment in @article_threads ->
        Interactions.ReactionUsers.load(ArticleUpvote, article, pagi)

      _ ->
        {:error, ErrorCat.unsupported_artiment("upvoted_users only supports Article")}
    end
  end

  defp change_fact(%Comment{} = comment, _info, actor, :add) do
    Persist.insert_fact_id(
      CommentUpvote,
      %{comment_id: comment.id, user_id: actor.id},
      [:user_id, :comment_id],
      "upvote"
    )
  end

  defp change_fact(%Comment{} = comment, _info, actor, :remove) do
    Persist.delete_fact_id(
      from(upvote in CommentUpvote,
        where: upvote.comment_id == ^comment.id and upvote.user_id == ^actor.id
      ),
      "upvote"
    )
  end

  defp change_fact(%Article{} = post, %Ecto.Query{} = eligible, actor, :add) do
    now = DateTime.utc_now(:second)

    source =
      from(article in eligible,
        select: %{
          article_id: article.id,
          thread: article.thread,
          user_id: type(^actor.id, :id),
          inserted_at: type(^now, :utc_datetime),
          updated_at: type(^now, :utc_datetime)
        }
      )

    case Persist.insert_fact_id(
           ArticleUpvote,
           source,
           article_conflict_target(:article_id),
           "upvote"
         ) do
      {:ok, nil} -> confirm_vote_state(eligible, post, actor, :add)
      result -> result
    end
  end

  defp change_fact(%Article{} = post, %Ecto.Query{} = eligible, actor, :remove) do
    admitted = select(eligible, [a], a.id)

    votes =
      from(v in ArticleUpvote,
        where: v.article_id == ^post.id and v.user_id == ^actor.id,
        where: v.article_id in subquery(admitted)
      )

    case Persist.delete_fact_id(votes, "upvote") do
      {:ok, nil} -> confirm_vote_state(eligible, post, actor, :remove)
      result -> result
    end
  end

  defp change_fact(article, info, actor, :add) do
    attrs =
      %{user_id: actor.id, thread: info.artiment}
      |> Map.put(info.foreign_key, article.id)

    Persist.insert_fact_id(
      ArticleUpvote,
      attrs,
      article_conflict_target(info.foreign_key),
      "upvote"
    )
  end

  defp change_fact(article, info, actor, :remove) do
    foreign_key = info.foreign_key

    Persist.delete_fact_id(
      from(upvote in ArticleUpvote,
        where: field(upvote, ^foreign_key) == ^article.id and upvote.user_id == ^actor.id
      ),
      "upvote"
    )
  end

  # A duplicate and an ineligible source each affect zero rows.
  defp confirm_vote_state(eligible, post, actor, operation) do
    absent? = operation == :remove

    expected =
      from(article in exclude(eligible, :lock),
        left_join: vote in ArticleUpvote,
        on: vote.article_id == article.id and vote.user_id == ^actor.id,
        where: is_nil(vote.id) == ^absent?
      )

    if Repo.exists?(expected) do
      {:ok, nil}
    else
      with {:ok, :pass} <- Gate.post_upvote_denial(actor, post) do
        {:error, Gate.ErrorCat.community_admission_changed()}
      end
    end
  end

  defp article_conflict_target(:article_id) do
    {:unsafe_fragment, "(user_id, article_id) WHERE article_id IS NOT NULL"}
  end

  defp article_conflict_target(foreign_key), do: [:user_id, foreign_key]
end
