defmodule GroupherServer.CMS.Articles.Response do
  @moduledoc """
  Assembles public Article API presentation fields from Interaction read state.

  Interaction owns public projection reads; current-viewer state is exposed only
  through the dedicated private APIs.

      Articles Query -> Response -> Article API response
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{Accounts, CMS, Repo}

  alias Accounts.Model.User
  alias CMS.Artiment.Matcher
  alias CMS.Articles.Bindings
  alias CMS.Model.{ArticleBinding, Comment, CommentBody, PostSolution}

  @doc """
  Assembles one Article with public Interaction presentation fields.

  ## Examples

      Response.one(article, viewer)

  """
  @spec one(struct(), User.t() | nil, keyword()) :: {:ok, struct()} | {:error, term()}
  def one(article, _viewer, opts \\ []) do
    with state when is_map(state) <- CMS.Interactions.public_state(article, opts) do
      solution_by_post = solution_by_post([article])

      {:ok,
       article
       |> put_public_inner_id()
       |> merge_public_state(state)
       |> merge_solution(solution_by_post)
       |> CMS.ShadowSync.refresh_article()}
    end
  end

  @doc """
  Assembles one page of Articles from a batched Interaction read.

  ## Examples

      Response.list(articles, viewer)

  """
  @spec list([struct()], User.t() | nil, keyword()) :: {:ok, [struct()]} | {:error, term()}
  def list(articles, _viewer, opts \\ []) when is_list(articles) do
    with states when is_map(states) <- CMS.Interactions.public_states(articles, opts) do
      solution_by_post = solution_by_post(articles)
      inner_ids = public_inner_ids(articles)

      articles =
        Enum.map(articles, fn article ->
          {:ok, %{artiment: type}} = Matcher.match_interaction(article)

          article
          |> put_public_inner_id(inner_ids)
          |> merge_public_state(Map.fetch!(states, {type, article.id}))
          |> merge_solution(solution_by_post)
        end)

      {:ok, CMS.ShadowSync.refresh_articles(articles)}
    end
  end

  defp solution_by_post(articles) do
    post_ids = for %{id: id, thread: :post} <- articles, do: id

    fetch_solutions(post_ids)
  end

  defp fetch_solutions([]), do: %{}

  defp fetch_solutions(post_ids) do
    PostSolution
    |> join(:inner, [solution], comment in Comment, on: comment.id == solution.comment_id)
    |> join(:inner, [_solution, comment], body in CommentBody, on: body.comment_id == comment.id)
    |> where([solution], solution.article_id in ^post_ids)
    |> select(
      [solution, comment, body],
      {solution.article_id, comment.inner_id, body.digest}
    )
    |> Repo.all()
    |> Map.new(fn {post_id, comment_ref, digest} ->
      {post_id, %{comment_ref: comment_ref, digest: digest}}
    end)
  end

  defp merge_solution(%{id: post_id, thread: :post} = post, solution_by_post) do
    case Map.get(solution_by_post, post_id) do
      nil ->
        post
        |> Map.put(:is_solved, false)
        |> Map.put(:solution_comment_id, nil)
        |> Map.put(:solution_digest, nil)

      %{comment_ref: comment_ref, digest: digest} ->
        post
        |> Map.put(:is_solved, true)
        |> Map.put(:solution_comment_id, comment_ref)
        |> Map.put(:solution_digest, digest)
    end
  end

  defp merge_solution(article, _solution_by_post), do: article

  defp put_public_inner_id(article) do
    case Bindings.get(article, Map.get(article, :community)) do
      {:ok, %{inner_id: inner_id}} -> Map.put(article, :inner_id, inner_id)
      _ -> article
    end
  end

  defp put_public_inner_id(article, inner_ids) do
    community_id =
      case Map.get(article, :community) do
        %{id: id} -> id
        _ -> nil
      end

    case Map.get(inner_ids, {article.id, community_id}) do
      nil -> article
      inner_id -> Map.put(article, :inner_id, inner_id)
    end
  end

  defp public_inner_ids(articles) do
    pairs =
      for %{id: article_id, community: %{id: community_id}} <- articles,
          do: {article_id, community_id}

    if pairs == [] do
      %{}
    else
      {article_ids, community_ids} = Enum.unzip(pairs)

      ArticleBinding
      |> where(
        [binding],
        binding.article_id in ^article_ids and binding.community_id in ^community_ids
      )
      |> select([binding], {binding.article_id, binding.community_id, binding.inner_id})
      |> Repo.all()
      |> Enum.filter(&({elem(&1, 0), elem(&1, 1)} in pairs))
      |> Map.new(fn {article_id, community_id, inner_id} ->
        {{article_id, community_id}, inner_id}
      end)
    end
  end

  defp merge_public_state(article, state) do
    article
    |> Map.put(:meta, article_meta(article, state))
  end

  @doc "Batches public reaction preview metadata for selected Lite rows."
  def preview_meta(thread, ids) do
    articles = Enum.map(ids, &%CMS.Model.Article{id: &1, thread: thread})

    with states when is_map(states) <- CMS.Interactions.public_states(articles) do
      {:ok,
       Map.new(articles, fn article ->
         {article.id, article_meta(article, Map.fetch!(states, {thread, article.id}))}
       end)}
    end
  end

  defp article_meta(article, state) do
    emotions =
      for %{emotion: type} = entry <- state.emotions,
          entry.count > 0 or entry.preview_pending or entry.preview_revision > 0 do
        entry
        |> Map.take([:count, :latest_users, :preview_revision, :preview_pending])
        |> Map.put(:type, type)
      end

    (Map.get(article, :meta) || %{})
    |> Map.merge(
      Map.take(state, [
        :latest_upvoted_users,
        :latest_collected_users,
        :upvote_preview_revision,
        :upvote_preview_pending,
        :collect_preview_revision,
        :collect_preview_pending
      ])
    )
    |> Map.put(:emotions, emotions)
    |> Map.put(:thread, article.thread)
  end
end
